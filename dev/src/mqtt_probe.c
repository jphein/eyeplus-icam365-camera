/* mqtt_probe — feasibility gate for the MQTT control plane on .230.
 *
 * Answers, from the CAMERA itself, the two questions nothing on the device can:
 *   1. is HA's broker reachable on the camera's own VLAN leg (TCP 1883)?
 *   2. does auth succeed, and can we PUBLISH?
 *
 * 🔴 WHY THIS EXISTS AT ALL: this camera has NO usable TCP client. Not one.
 *    `curl`, `wget`, `nc`, `mosquitto_pub` are all absent, and the only network
 *    tool is `httpclt`, which speaks HTTP and nothing else. So "can the camera
 *    reach the broker" is not answerable with anything already on the device —
 *    the probe has to be compiled and pushed, which is why the gate needed a
 *    build rather than a one-liner.
 *
 * ⚠️ AND `which` LIES HERE. `which nc` prints /usr/bin/nc, but that is a SYMLINK
 *    to busybox and `nc` is not a compiled-in applet, so it fails at runtime with
 *    "applet not found". Dozens of /usr/bin entries are dangling the same way
 *    (basename, bc, cmp, crontab, cut, diff, dirname, dos2unix, ...). The correct
 *    test for a tool on this device is `busybox --list`, NEVER `which` — a
 *    dangling symlink is indistinguishable from a working binary to `which`, and
 *    that is how a whole evening of "missing applet" surprises arrived one at a
 *    time instead of all at once.
 *
 * The MQTT 3.1.1 framing below is hand-rolled on purpose: CONNECT / CONNACK /
 * PUBLISH is a small, stable binary protocol, and pulling in a library would add
 * a build dependency and size to a binary that has to live in a ~29 MB tmpfs
 * beside the vendor's own software. This code is also the seed of the agent — the
 * agent is this plus SUBSCRIBE, a keepalive, and a GPIO poll.
 *
 * BUILD (uClibc, per dev/Makefile — a glibc toolchain produces binaries this
 * camera cannot load, failing at exec in a way that reads like a missing file):
 *   $TOOLCHAIN/bin/arm-linux-gcc -O2 -march=armv7-a -mfpu=vfpv4 \
 *       -mfloat-abi=hard -no-pie -static -Wall -Wextra -o mqtt_probe mqtt_probe.c
 *
 * RUN (no credentials on disk — passed as argv from the admin session):
 *   mqtt_probe <host> <port> <user> <pass>
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <sys/time.h>

static int put_str(unsigned char *b, int off, const char *s)
{
    int n = (int)strlen(s);
    b[off++] = (unsigned char)(n >> 8);
    b[off++] = (unsigned char)(n & 0xff);
    memcpy(b + off, s, (size_t)n);
    return off + n;
}

/* MQTT remaining-length is a 7-bit varint. Only the 1- and 2-byte forms are
 * needed here (payloads stay well under 16 KB), but the loop is written properly
 * so the agent can reuse it without a lurking 128-byte cliff. */
static int put_len(unsigned char *b, int off, int len)
{
    do {
        unsigned char d = (unsigned char)(len % 128);
        len /= 128;
        if (len > 0) d |= 0x80;
        b[off++] = d;
    } while (len > 0);
    return off;
}

int main(int argc, char **argv)
{
    if (argc < 5) {
        fprintf(stderr, "usage: %s <host> <port> <user> <pass>\n", argv[0]);
        return 2;
    }
    const char *host = argv[1];
    int port = atoi(argv[2]);
    const char *user = argv[3], *pass = argv[4];

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) { perror("socket"); return 3; }

    /* Bounded, so a silently-dropping firewall reports in seconds instead of
     * hanging the gate. A hang here would be reported as "unreachable" by whoever
     * gave up first, which is a guess dressed as a result. */
    struct timeval tv = { .tv_sec = 5, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_port = htons((unsigned short)port);
    if (inet_pton(AF_INET, host, &sa.sin_addr) != 1) {
        fprintf(stderr, "RESULT tcp=badaddr\n"); return 4;
    }
    if (connect(fd, (struct sockaddr *)&sa, sizeof sa) != 0) {
        printf("RESULT tcp=refused errno=%d (%s)\n", errno, strerror(errno));
        return 5;
    }
    printf("RESULT tcp=open\n");

    /* ---- CONNECT ---------------------------------------------------------- */
    unsigned char pkt[512];
    int vh = 0;
    unsigned char var[256];
    vh = put_str(var, vh, "MQTT");
    var[vh++] = 0x04;                 /* protocol level 4 = MQTT 3.1.1        */
    var[vh++] = 0xC2;                 /* username+password+clean session      */
    var[vh++] = 0x00; var[vh++] = 0x3C;  /* keepalive 60 s                    */
    vh = put_str(var, vh, "icam365-230-probe");
    vh = put_str(var, vh, user);
    vh = put_str(var, vh, pass);

    int p = 0;
    pkt[p++] = 0x10;                  /* CONNECT                              */
    p = put_len(pkt, p, vh);
    memcpy(pkt + p, var, (size_t)vh);
    p += vh;
    if (write(fd, pkt, (size_t)p) != p) {
        printf("RESULT connect=writefail errno=%d\n", errno); close(fd); return 6;
    }

    unsigned char ack[4];
    int n = (int)read(fd, ack, sizeof ack);
    if (n < 4) {
        /* 🔑 THE INTERESTING FAILURE. A TCP connect that succeeds and then never
         * returns CONNACK is exactly the asymmetric-return-path symptom already
         * documented for the broker's VLAN8 leg: the VM answers out its default
         * gateway leg, so an off-leg client connects and then hears nothing.
         * Reporting it distinctly matters — "no CONNACK" and "refused" have
         * completely different fixes, and lumping them together as "unreachable"
         * would send the next person to the wrong layer. */
        printf("RESULT connack=none read=%d errno=%d — TCP opened but the broker "
               "never replied (asymmetric return path? wrong leg?)\n", n, errno);
        close(fd); return 7;
    }
    if (ack[0] != 0x20) {
        printf("RESULT connack=malformed first=0x%02x\n", ack[0]);
        close(fd); return 8;
    }
    int rc = ack[3];
    const char *why =
        rc == 0 ? "accepted" :
        rc == 1 ? "refused: unacceptable protocol version" :
        rc == 2 ? "refused: identifier rejected" :
        rc == 3 ? "refused: server unavailable" :
        rc == 4 ? "refused: bad username or password" :
        rc == 5 ? "refused: not authorized" : "refused: unknown";
    printf("RESULT connack=%d (%s)\n", rc, why);
    if (rc != 0) { close(fd); return 9; }

    /* ---- PUBLISH (QoS 0) — proves write access, not just auth ------------- */
    const char *topic = "icam365/230/probe";
    const char *msg = "gate-ok";
    int rl = 2 + (int)strlen(topic) + (int)strlen(msg);
    p = 0;
    pkt[p++] = 0x30;                  /* PUBLISH, QoS 0, no retain            */
    p = put_len(pkt, p, rl);
    p = put_str(pkt, p, topic);
    memcpy(pkt + p, msg, strlen(msg));
    p += (int)strlen(msg);
    if (write(fd, pkt, (size_t)p) != p) {
        printf("RESULT publish=writefail errno=%d\n", errno); close(fd); return 10;
    }
    printf("RESULT publish=sent topic=%s\n", topic);

    /* DISCONNECT, so the broker logs a clean close rather than a dropped socket
     * — a tidy exit keeps this probe out of any "unexpected disconnection"
     * investigation later. */
    unsigned char dis[2] = { 0xE0, 0x00 };
    (void)!write(fd, dis, sizeof dis);
    close(fd);
    printf("RESULT gate=PASS\n");
    return 0;
}
