/* icam365_mqtt_agent — the on-camera MQTT control plane for .230.
 *
 * Publishes the peg-button press, owns the speaker gain, and announces itself to
 * Home Assistant via MQTT device discovery. Replaces the SSH-piped button path;
 * SSH remains for admin/deploy/debug only.
 *
 * 🔴 BUILD DYNAMIC. DO NOT ADD -static. MEASURED on this camera:
 *
 *      function                     static        dynamic
 *      select()                     ENOSYS (38)   works
 *      clock_gettime(MONOTONIC)     ENOSYS (38)   works
 *      time(NULL)                   returns 0     works
 *
 *   A statically linked uClibc binary here cannot reach several syscalls, and they
 *   fail SILENTLY into wrong values rather than crashing. That single property
 *   explains three separate "mysteries" that each cost a debugging cycle: an
 *   apparently broken select(), a keepalive that never fired, and timers that
 *   stopped. It is also why the repo Makefile does not default to -static — now
 *   with a documented reason.
 *
 *   Dynamic is additionally 8x smaller (13.5 KB vs 108 KB), which matters because
 *   persistence means putting this in /bak, a jffs2 partition with ~844 KB free.
 *
 *   $TOOLCHAIN/bin/arm-linux-gcc -O2 -march=armv7-a -mfpu=vfpv4 -mfloat-abi=hard \
 *       -no-pie -Wall -Wextra -o icam365_mqtt_agent icam365_mqtt_agent.c
 *
 * ⚠️ A GLIBC toolchain is a different and equally fatal mistake: it produces
 *    binaries this camera cannot load at all, failing at exec in a way that reads
 *    like a missing file. Use the uClibc toolchain from dev/Makefile.
 *
 * RUN:  icam365_mqtt_agent <broker-ip> <port> <user> <pass> [label]
 *
 *   [label] is the HUMAN name only — "wall" gives the HA device "iCam365 wall",
 *   from which HA derives entity_ids icam365_wall_*. Omit it and the name falls
 *   back to "iCam365 <mac-flat>", which is ugly on purpose: a second unit must
 *   never inherit .230's entity slugs by default. Identity (`ids`, `uniq_id`,
 *   every topic) is MAC-keyed and is NOT affected by this argument.
 *
 *   🔴 .230 MUST NOW BE LAUNCHED WITH `.230` AS THE LABEL. Its old name was
 *      hardcoded, so relaunching it unlabelled renames the device to
 *      "iCam365 bc2b…" — existing entity_ids survive (HA fixes entity_id at
 *      registration, so sensor.icam365_230_uptime and the automations that
 *      reference it keep working), but the friendly names change and any entity
 *      created AFTER the rename gets the new slug. Delete-and-readd the device
 *      unlabelled and the staleness automation breaks on a sensor that no longer
 *      exists. Pass the label; do not rely on the registry's memory.
 *
 * ═══════════════════════════════════════════════════════════════════════════════
 * 🔴 THE GAIN CLAMP IS THE ONLY THING LEFT STANDING BETWEEN A PUBLISH AND A SIREN
 * ═══════════════════════════════════════════════════════════════════════════════
 *
 * Before this migration, the ceiling was enforced in Home Assistant: the icam365
 * media_player carried an import-time assertion tying ABSOLUTE_MAX_GAIN to the
 * fixed clip attenuation, and refused to load if the pair could come within 10 dB
 * of the siren. **That interlock does not survive the move to MQTT.** An MQTT
 * `number` writes Gain(Out) directly, and:
 *
 *   * `min`/`max` in the discovery payload are a UI constraint, not enforcement;
 *   * a raw `mosquitto_pub` to the command topic is not validated by anything;
 *   * so ANYTHING able to publish could ask for gain 73 — the siren lives at 42.
 *
 * ⚠️ This is the repo's signature hazard wearing new clothes: the protection was
 *    real, it lived at the layer being deleted, and nothing about deleting that
 *    layer announces that the protection is going with it. The clamp below is
 *    therefore not defensive tidiness — it is the whole guarantee, and it is
 *    written so that no code path can reach the mixer without passing through it.
 *
 * Reference points (all measured on this unit):
 *     Gain(Out) = dB + 25, 1 dB/step, and gain 0 is a MUTE rung, not -25 dB.
 *     42 -> +17 dB   the level the siren actually played at
 *     38 -> +13 dB   GAIN_CEILING: 3 dB above the ear-approved 35, and everything
 *                    above 35 is UNVERIFIED, so the top is headroom not advice
 *     35 -> +10 dB   the level JP approved by ear (20 was too quiet, twice)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <time.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/time.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/wait.h>

/* 🔑 THE MAC IS READ FROM THE DEVICE, NOT COMPILED IN — for two reasons.
 *
 * 1. THIS REPO IS PUBLIC and its convention is that addresses, MACs and UIDs are
 *    generic stand-ins. A hardcoded real MAC would have to be scrubbed by hand on
 *    every commit, and "remember to scrub" is a rule that gets forgotten exactly
 *    once. Reading it at runtime means there is nothing to scrub.
 * 2. It makes one binary work on any unit in the fleet. The MAC is the identity of
 *    record here (ONVIF's unique_id is a shared placeholder on 57.x and would let
 *    one camera silently take over another in HA), so deriving it from the device
 *    is also the correct source.
 */
static char MAC_FLAT[16], MAC_COLON[24];

static int read_mac(void)
{
    FILE *f = fopen("/sys/class/net/wlan0/address", "r");
    if (!f)
        return -1;
    char buf[32] = {0};
    if (!fgets(buf, sizeof buf, f)) { fclose(f); return -1; }
    fclose(f);
    size_t j = 0;
    for (size_t i = 0; buf[i] && j + 1 < sizeof MAC_FLAT; i++) {
        char c = buf[i];
        if (c == ':' || c == '\n' || c == '\r')
            continue;
        MAC_FLAT[j++] = (char)((c >= 'A' && c <= 'F') ? c + 32 : c);
    }
    MAC_FLAT[j] = 0;
    if (j != 12)
        return -1;                    /* not a MAC — refuse rather than guess */
    snprintf(MAC_COLON, sizeof MAC_COLON, "%c%c:%c%c:%c%c:%c%c:%c%c:%c%c",
             MAC_FLAT[0], MAC_FLAT[1], MAC_FLAT[2], MAC_FLAT[3],
             MAC_FLAT[4], MAC_FLAT[5], MAC_FLAT[6], MAC_FLAT[7],
             MAC_FLAT[8], MAC_FLAT[9], MAC_FLAT[10], MAC_FLAT[11]);
    return 0;
}

/* ---- the device NAME (the only per-unit human string) -------------------- *
 *
 * 🔑 IDENTITY IS MAC-KEYED; ONLY THE NAME IS COSMETIC — AND THE COSMETIC ONE IS
 *    THE ONE THAT LEAKS. `ids`, every `uniq_id` and every topic already carry the
 *    MAC, so two cameras cannot collide in HA's registry. But HA derives an
 *    entity_id from the DEVICE name + the component name, so a hardcoded
 *    "iCam365 .230" on a second unit produces button.icam365_230_talk_button_2 —
 *    a `_2` suffix that is not an error anywhere, just a permanently wrong-looking
 *    entity that every dashboard and automation must then spell out by hand.
 *
 * The unlabelled default is the MAC, not ".230", deliberately: an unnamed second
 * unit should look unnamed, not look like the first one.
 */
#define DEV_NAME_MAX 64
static char DEV_NAME[DEV_NAME_MAX];

/* Restricted to ASCII [A-Za-z0-9 ._-]. Two reasons, both about the payload:
 *   1. a `"` or `\` in the label would emit INVALID JSON, and HA discards
 *      malformed discovery in silence — presenting as "the entities never
 *      appeared", the exact failure the truncation guard downstream exists to
 *      prevent. Sanitising here means no argv string can produce broken JSON.
 *   2. ASCII-only makes truncation safe: a snprintf cut cannot land mid-UTF-8
 *      sequence and hand HA a byte string it refuses to parse.
 * Substitution is announced on stderr — a silently renamed device is how you end
 * up debugging the wrong entity_id. */
static void build_dev_name(const char *label)
{
    const char *src = (label && *label) ? label : MAC_FLAT;
    char clean[DEV_NAME_MAX];
    size_t j = 0;
    int changed = 0;
    for (size_t i = 0; src[i] && j + 1 < sizeof clean; i++) {
        char c = src[i];
        int ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == ' ' || c == '.' ||
                 c == '_' || c == '-';
        if (!ok) { c = '-'; changed = 1; }
        clean[j++] = c;
    }
    clean[j] = 0;
    if (j == 0) { clean[0] = '-'; clean[1] = 0; changed = 1; }   /* never empty */
    if (changed)
        fprintf(stderr, "label sanitised to \"%s\" (only [A-Za-z0-9 ._-] survive; "
                        "anything else would emit invalid discovery JSON, which HA "
                        "drops without a word)\n", clean);
    int need = snprintf(DEV_NAME, sizeof DEV_NAME, "iCam365 %s", clean);
    if (need < 0 || (size_t)need >= sizeof DEV_NAME)
        fprintf(stderr, "device name truncated to \"%s\" (label longer than %d) — "
                        "HA will derive entity_ids from the TRUNCATED name\n",
                DEV_NAME, DEV_NAME_MAX - 9);
}

/* ---- the clamp ---------------------------------------------------------- */
#define GAIN_CEILING   38   /* what we will ever apply                        */
#define GAIN_HARD_MAX  40   /* absolute refusal point                         */
#define SIREN_GAIN     42   /* what must remain unreachable                   */
#define SIREN_MARGIN   2    /* dB of headroom demanded below the siren        */

/* Compile-time proof that the ceiling cannot reach the siren. If someone raises
 * GAIN_CEILING past safety, the BUILD fails rather than the camera screaming —
 * an unbuildable agent is loud and obvious, a siren at 3am is not. */
typedef char siren_margin_assert[
    (GAIN_HARD_MAX + SIREN_MARGIN <= SIREN_GAIN) ? 1 : -1];
typedef char ceiling_assert[(GAIN_CEILING <= GAIN_HARD_MAX) ? 1 : -1];

#define BTN_PIN        6    /* <BoardReset> — CONFIRMED by observation: JP's tap
                             * showed on pin 6, not the <CallKey> 17.          */
#define POLL_MS        80
#define DEBOUNCE       2    /* 80 x 2 = 160 ms minimum press.
                             * 🔴 POLL_MS x DEBOUNCE IS A UX CONTRACT WITH A
                             * HUMAN FINGER. The first version used 200 x 2 =
                             * 400 ms and silently rejected real taps — the filter
                             * discarded exactly the gesture the feature is named
                             * after. Change either number and recompute the
                             * product before believing it.                    */
#define KEEPALIVE      60

/* How long to wait for wlan0 at startup: 2 s x 90 = 180 s. Bounded on purpose — an
 * agent that spins forever on a genuinely absent interface is harder to diagnose than
 * one that exits with a reason. See the retry block in main() for why this exists. */
#define MAC_WAIT_S     2
#define MAC_WAIT_TRIES 90

/* Heartbeat period. Covers the case a Last Will CANNOT: an agent that never connected
 * arms no will, so the stale retained "online" outlives it. A freshness signal is the
 * only thing that distinguishes "healthy" from "never started". */
#define HEARTBEAT_MS   60000L

/* 🔴 GAIN APPLIED ONCE AT PROCESS START. MEASURED 2026-08-11: a camera self-reboot
 * leaves the mixer at 42 — seven rungs above the 35 JP set by ear — because the
 * firmware derives its boot level from `voice_volume` in /bak (currently 5). The
 * button then works perfectly and is simply twice as loud as he chose, with the HA
 * entity reading `unknown`, so nothing reports it.
 *
 * 🔑 A reboot does not only stop the button; it brings it back WRONG and LOUD, and
 *    that is worse, because a dead button announces itself on the first press while a
 *    wrong gain waits for it.
 *
 * ⚠️ ONCE PER PROCESS, NOT PER RECONNECT. A network blip must not stomp a level the
 *    human adjusted mid-session; only a fresh process — i.e. a reboot or a crash —
 *    restores the default. Applied through gain_apply() so the ceiling still governs.
 *
 * ⚠️ This is a hard-coded default, and it will drift from JP's taste the moment he
 *    changes the slider and reboots. The durable fix is a preference store on the HA
 *    side re-asserting his value; until that exists this is strictly better than
 *    returning to the firmware's level. Change it here if his taste changes. */
#define GAIN_ON_START  35

/* Local reject threshold, mirroring HA's guard. The agent measures the duration,
 * so it can give the feedback immediately instead of waiting for a round trip that
 * produces nothing visible. */
#define HOLD_REJECT_MS 800

/* 🔴 THE SHORT-PRESS BAND IS REACHABLE, AND I WRONGLY ARGUED IT WAS NOT. I reasoned
 * that no real press could report under 160 ms because detection needs
 * POLL_MS x DEBOUNCE agreeing polls — but DETECTION and DURATION are different
 * quantities. Duration runs from CONFIRMATION to release, so a press confirmed at one
 * poll and released by the next reports ~80-90 ms. MEASURED: JP produced a 90 ms
 * press, HA's guard rejected it, and because the nope clip fired only on HOLDS he got
 * the ack chime and then silence.
 *
 * 🔑 A rejection must be audible. That principle was applied to holds and not to short
 *    presses purely because I had convinced myself short presses could not happen —
 *    the assumption smuggled the gap past the principle.
 *
 * ⚠️ THIS BOUND EXISTS IN TWO PLACES: here, and in the HA automation's
 *    `100 <= duration_ms < 800` guard. CHANGE ONE, CHANGE BOTH — the same
 *    two-files-one-value hazard that nearly shipped a mismatched uptime entity id. */
#define TAP_MIN_MS     100

static volatile int running = 1;
static void on_sig(int s) { (void)s; running = 0; }

/* sleep() returns EARLY when a signal lands, and SIGCHLD lands constantly here
 * because of popen/system. A bare sleep(2) between reconnects therefore provided
 * no backoff at all. Loop to the deadline instead. */
/* Monotonic-ish milliseconds, for measuring a press. CLOCK_MONOTONIC so a clock
 * step (this camera's clock does jump — it corrected by ~9 h in one observed case)
 * cannot produce a negative or absurd press duration and thereby defeat the tap
 * guard that depends on it. */
static long now_ms(void)
{
    /* 🔴 READS /proc/uptime, BECAUSE THIS CAMERA HAS NO SUB-SECOND CLOCK IN LIBC.
     *
     * MEASURED, with sentinels pre-loaded into the structs to see what the calls
     * actually write:
     *
     *     clock_gettime(CLOCK_MONOTONIC) -> rc=0, tv_sec SET, tv_nsec UNTOUCHED
     *     gettimeofday()                 -> rc=0, tv_sec SET, tv_usec UNTOUCHED
     *
     * Both report SUCCESS and populate only whole seconds. So any code that builds
     * milliseconds as `sec*1000 + nsec/1000000` is adding uninitialised stack
     * memory as its sub-second term. That is what produced a press "duration" of
     * 2000 ms for a synthetic 320 ms press: the millisecond component was garbage,
     * varying per call, and the guard then rejected a perfectly good tap.
     *
     * ⚠️ I had this on screen an hour earlier and misread it. An earlier probe
     *    printed `rc=0 sec=3206 nsec=-1` where -1 was MY OWN sentinel — the
     *    evidence that nsec was never written was right there, and I read only
     *    "rc=0, works". A success return is not proof that the output was filled
     *    in; check the OUTPUT, not the status. Same rule as everything else on this
     *    device.
     *
     * /proc/uptime is monotonic, populated, and has 10 ms resolution (measured
     * advancing 4068.02 -> 4068.19 -> 4068.36), which is ample for a 100-800 ms
     * gesture guard. It costs one small file read per poll.
     */
    int fd = open("/proc/uptime", O_RDONLY);
    if (fd < 0)
        return -1;
    char buf[64];
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0)
        return -1;
    buf[n] = 0;
    long sec = 0, frac = 0, scale = 1;
    char *p2 = buf;
    while (*p2 >= '0' && *p2 <= '9')
        sec = sec * 10 + (*p2++ - '0');
    if (*p2 == '.') {
        p2++;
        /* Two decimal places on this kernel; parse whatever is there so a future
         * kernel with more precision does not silently change the units. */
        while (*p2 >= '0' && *p2 <= '9' && scale < 1000) {
            frac = frac * 10 + (*p2++ - '0');
            scale *= 10;
        }
    }
    return sec * 1000L + (scale > 1 ? frac * 1000L / scale : 0);
}

/* Is the vendor app alive? If p2pcam is dead, NEITHER capture nor playback works
 * — it owns both ALSA PCM devices. So this is the one liveness fact the agent can
 * actually establish locally, and it is what `capture` should report.
 *
 * ⚠️ The first version published a hardcoded "yes" at connect. That is an
 *    UNVERIFIED ASSERTION dressed as a sensor: a binary_sensor called "Capture
 *    alive" that is structurally incapable of saying "no" is worse than no sensor,
 *    because someone will one day use it to rule capture out. */
static int p2pcam_alive(void)
{
    FILE *f = popen("ps 2>/dev/null | grep -c '[p]2pcam'", "r");
    if (!f)
        return -1;
    char line[32] = {0};
    if (!fgets(line, sizeof line, f)) { pclose(f); return -1; }
    pclose(f);
    return atoi(line) > 0;
}

static void sleep_s(int secs)
{
    time_t end = time(NULL) + secs;
    while (running) {
        time_t now = time(NULL);
        if (now >= end)
            return;
        sleep((unsigned)(end - now));
    }
}

#define ACK_CLIP   "/tmp/ha-tts/ack.wav"
/* Full-scale source the ack is derived from. ONE artefact, scaled on demand — not N
 * pre-rendered variants, because every variant is another file that must survive a
 * reboot, and this project lost the original ack clip precisely by keeping a needed
 * artefact in exactly one unguarded place. N of them is that risk N times over. */
#define ACK_FULL   "/tmp/ha-tts/ack_full.wav"
#define VENDOR_HDR 58            /* `data` payload begins here; see docs/audio-media */
#define CHIME_DEFAULT_PCT 10     /* JP's ear-approved level (0.10 of full scale) */
#define NOPE_CLIP  "/tmp/ha-tts/nope.wav"

static char T_STATUS[128], T_BUTTON[128], T_GAIN[128], T_GAIN_SET[128];
static char T_CAP[128], T_PLAY_SET[128], T_PLAY_RES[128], T_DISCOVERY[160];
static char T_UPTIME[128];
static char T_CHIME[128], T_CHIME_SET[128];

static void build_topics(void)
{
    snprintf(T_STATUS,    sizeof T_STATUS,    "icam365/%s/status",     MAC_FLAT);
    snprintf(T_BUTTON,    sizeof T_BUTTON,    "icam365/%s/button",     MAC_FLAT);
    snprintf(T_GAIN,      sizeof T_GAIN,      "icam365/%s/gain",       MAC_FLAT);
    snprintf(T_GAIN_SET,  sizeof T_GAIN_SET,  "icam365/%s/gain/set",   MAC_FLAT);
    snprintf(T_CAP,       sizeof T_CAP,       "icam365/%s/capture",    MAC_FLAT);
    snprintf(T_UPTIME,    sizeof T_UPTIME,    "icam365/%s/uptime",     MAC_FLAT);
    snprintf(T_CHIME,     sizeof T_CHIME,     "icam365/%s/chime",      MAC_FLAT);
    snprintf(T_CHIME_SET, sizeof T_CHIME_SET, "icam365/%s/chime/set",  MAC_FLAT);
    snprintf(T_PLAY_SET,  sizeof T_PLAY_SET,  "icam365/%s/play/set",   MAC_FLAT);
    snprintf(T_PLAY_RES,  sizeof T_PLAY_RES,  "icam365/%s/play/result",MAC_FLAT);
    snprintf(T_DISCOVERY, sizeof T_DISCOVERY,
             "homeassistant/device/icam365_%s/config", MAC_FLAT);
}

/* ---- MQTT 3.1.1 wire ---------------------------------------------------- */
/* 3.1.1, not v5, deliberately: the design suggested v5, but 3.1.1 is what this
 * camera has already been PROVEN to speak to this broker (CONNACK 0 and a publish
 * that a subscriber received), v5's properties buy nothing for these payloads, and
 * hand-rolling the extra framing would add risk for no capability. HA does not
 * care which version a device speaks. */
static int put_len(unsigned char *b, int off, int len)
{
    do {
        unsigned char d = (unsigned char)(len % 128);
        len /= 128;
        if (len > 0)
            d |= 0x80;
        b[off++] = d;
    } while (len > 0);
    return off;
}
static int put_str(unsigned char *b, int off, const char *s)
{
    int n = (int)strlen(s);
    b[off++] = (unsigned char)(n >> 8); b[off++] = (unsigned char)(n & 0xff);
    memcpy(b + off, s, (size_t)n); return off + n;
}
static int wr(int fd, const void *b, int n)
{
    const unsigned char *p = b;
    int left = n;
    while (left > 0) {
        int k = (int)write(fd, p, (size_t)left);
        if (k <= 0)
            return -1;
        p += k;
        left -= k;
    }
    return n;
}

static unsigned short next_pid = 1;

static int mqtt_publish(int fd, const char *topic, const char *payload,
                        int qos, int retain)
{
    static unsigned char b[8192];
    int plen = (int)strlen(payload);
    int rl = 2 + (int)strlen(topic) + plen + (qos ? 2 : 0);
    int p = 0;
    b[p++] = (unsigned char)(0x30 | ((qos & 3) << 1) | (retain ? 1 : 0));
    p = put_len(b, p, rl);
    p = put_str(b, p, topic);
    if (qos) { unsigned short id = next_pid++; if (!next_pid) next_pid = 1;
               b[p++] = (unsigned char)(id >> 8); b[p++] = (unsigned char)(id & 0xff); }
    memcpy(b + p, payload, (size_t)plen); p += plen;
    return wr(fd, b, p);
}

static int mqtt_subscribe(int fd, const char *const *topics, int n)
{
    static unsigned char b[1024];
    int rl = 2; for (int i = 0; i < n; i++) rl += 2 + (int)strlen(topics[i]) + 1;
    int p = 0; b[p++] = 0x82; p = put_len(b, p, rl);
    unsigned short id = next_pid++; if (!next_pid) next_pid = 1;
    b[p++] = (unsigned char)(id >> 8); b[p++] = (unsigned char)(id & 0xff);
    for (int i = 0; i < n; i++) { p = put_str(b, p, topics[i]); b[p++] = 1; }
    return wr(fd, b, p);
}

static int mqtt_connect(const char *host, int port, const char *user,
                        const char *pass)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct timeval tv = { .tv_sec = 10, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    struct sockaddr_in sa; memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET; sa.sin_port = htons((unsigned short)port);
    if (inet_pton(AF_INET, host, &sa.sin_addr) != 1) { close(fd); return -2; }
    if (connect(fd, (struct sockaddr *)&sa, sizeof sa) != 0) { close(fd); return -3; }

    unsigned char var[512]; int v = 0;
    v = put_str(var, v, "MQTT");
    var[v++] = 0x04;
    /* username+password | will retain | will QoS1 | will flag | clean session
     * 🔑 THE LAST WILL IS SET HERE, IN THE CONNECT — it cannot be added later. If
     *    the agent dies or the camera reboots (which it does, on its own schedule),
     *    the broker publishes `offline` for us and HA marks the device unavailable.
     *    Without it a dead agent looks identical to an idle one. */
    var[v++] = 0xC0 | 0x20 | 0x08 | 0x04 | 0x02;
    var[v++] = 0x00; var[v++] = KEEPALIVE;
    char cid[64]; snprintf(cid, sizeof cid, "icam365-%s", MAC_FLAT);
    v = put_str(var, v, cid);
    v = put_str(var, v, T_STATUS);      /* will topic   */
    v = put_str(var, v, "offline");     /* will message */
    v = put_str(var, v, user);
    v = put_str(var, v, pass);

    unsigned char pkt[640]; int p = 0;
    pkt[p++] = 0x10; p = put_len(pkt, p, v);
    memcpy(pkt + p, var, (size_t)v); p += v;
    if (wr(fd, pkt, p) != p) { close(fd); return -4; }

    unsigned char ack[4];
    if (read(fd, ack, sizeof ack) < 4 || ack[0] != 0x20) { close(fd); return -5; }
    if (ack[3] != 0) { close(fd); return -(100 + ack[3]); }
    return fd;
}

/* ---- the mixer: the ONLY path to Gain(Out) ------------------------------- */
/*
 * ⚠️ PARSE THE `Mono:` LINE, NOT THE FIRST "Playback". amixer prints
 *      Limits: Playback 0 - 73
 *      Mono: Playback 35 [48%] [10.00dB]
 *    so a naive match on "Playback" reads the LIMITS line and reports gain 0 —
 *    i.e. "muted" — for a device sitting at 35. I made exactly that mistake in a
 *    diagnostic earlier and briefly believed the speaker was muted. Anchor on
 *    "Mono:".
 */
static int gain_read(void)
{
    FILE *f = popen("LD_LIBRARY_PATH=/tmp amixer -c 0 sget 'Gain(Out)' 2>/dev/null",
                    "r");
    if (!f) return -1;
    char line[256]; int val = -1;
    while (fgets(line, sizeof line, f)) {
        char *m = strstr(line, "Mono:");
        if (!m) continue;
        char *pb = strstr(m, "Playback ");
        if (pb) val = atoi(pb + 9);
    }
    pclose(f);
    return val;
}

/* THE clamp. Every write to the mixer goes through here; there is no other
 * caller of amixer sset in this program. Returns the value actually applied. */
static int gain_apply(int want, int *was_clamped)
{
    int v = want;
    if (v < 0) v = 0;
    if (v > GAIN_CEILING) v = GAIN_CEILING;
    if (v > GAIN_HARD_MAX) v = GAIN_HARD_MAX;   /* unreachable; kept as a belt */
    *was_clamped = (v != want);
    char cmd[192];
    snprintf(cmd, sizeof cmd,
             "LD_LIBRARY_PATH=/tmp amixer -c 0 sset 'Gain(Out)' %d >/dev/null 2>&1",
             v);
    if (system(cmd) == -1) return -1;
    /* Read back rather than trusting the request: the echo HA receives must be
     * what the DEVICE says, or a non-optimistic `number` will sit at a value the
     * hardware never adopted. */
    return gain_read();
}

/* Fire a clip WITHOUT waiting for it.
 *
 * 🔴 THIS IS A BUG FIX, NOT AN OPTIMISATION, and it was diagnosed by
 *    lucid-audio-re from the HA side. The ack used to go through system(), which
 *    BLOCKS — and `playaudio` blocks for longer than the clip: measured 1 s of
 *    blocking for a 0.170 s beep, and 4.12 s for a 1.802 s clip elsewhere.
 *
 *    Because the ack fired on the PRESS edge and blocked, the poll loop could not
 *    observe the RELEASE edge until the beep finished. So `duration_ms` was
 *    measuring THE BEEP, not the button — which is why every press reported a
 *    suspiciously round ~2000 ms, and why my synthetic-pin tests reported ~2000 ms
 *    no matter how long I made the synthetic press. Two separate investigations
 *    (a "broken clock", a "slow stub") were chasing this one blocking call.
 *
 * 🔑 The irony is the instructive part: moving the publish to the release edge was
 *    supposed to DECOUPLE the ack from the measurement so correctness came for
 *    free. A blocking ack is not decoupled at all — it contaminated the very
 *    measurement it was meant to be independent of. "Decoupled" has to include
 *    time, not just ordering.
 *
 * Double-fork so the grandchild is reparented to init and reaped there: no zombie,
 * and no wait() anywhere on the hot path.
 */
/* ── G.711 A-law <-> linear ────────────────────────────────────────────────────
 * VERIFIED before use, not trusted: decode->encode is the identity for all 256 codes,
 * and this decoder reproduced ffmpeg's own output for the real chime file to
 * 3200/3200 samples. A wrong table here would garble the one sound JP hears on every
 * press, so it was checked against an independent reference rather than eyeballed. */
static int alaw2lin(unsigned char a)
{
    a ^= 0x55;
    int t = (a & 0x0F) << 4;
    int seg = (a & 0x70) >> 4;
    if (seg == 0)      t += 8;
    else if (seg == 1) t += 0x108;
    else             { t += 0x108; t <<= seg - 1; }
    return (a & 0x80) ? t : -t;
}

static const short seg_end[8] = {0x1F,0x3F,0x7F,0xFF,0x1FF,0x3FF,0x7FF,0xFFF};
static unsigned char lin2alaw(int pcm)
{
    int mask, seg = 8, aval;
    pcm >>= 3;
    if (pcm >= 0) mask = 0xD5;
    else { mask = 0x55; pcm = -pcm - 1; }
    for (int i = 0; i < 8; i++) if (pcm <= seg_end[i]) { seg = i; break; }
    if (seg >= 8) return (unsigned char)(0x7F ^ mask);
    aval = seg << 4;
    aval |= (seg < 2) ? (pcm >> 1) & 0x0F : (pcm >> seg) & 0x0F;
    return (unsigned char)(aval ^ mask);
}

/* Render ACK_CLIP from ACK_FULL at `pct` percent. Returns the applied value, or -1.
 *
 * 🔑 Scaling happens ONCE PER CHANGE, not per play — the ack must stay a `strcpy` of a
 *    path on the hot press path, never a DSP pass. And amplitude is the ONLY thing that
 *    moves: the 0.400 s length is what keeps the device hold clear of the mic-open
 *    window, so a volume control must never alter duration. */
static int chime_apply(int pct)
{
    if (pct < 0)   pct = 0;
    if (pct > 100) pct = 100;
    FILE *in = fopen(ACK_FULL, "rb");
    if (!in) { fprintf(stderr, "chime: %s missing — cannot rescale\n", ACK_FULL); return -1; }
    static unsigned char buf[131072];
    size_t n = fread(buf, 1, sizeof buf, in);
    fclose(in);
    if (n <= VENDOR_HDR) { fprintf(stderr, "chime: source too small (%u)\n", (unsigned)n); return -1; }
    for (size_t i = VENDOR_HDR; i < n; i++) {
        int lin = alaw2lin(buf[i]);
        buf[i] = lin2alaw((int)((long)lin * pct / 100));
    }
    /* .part then rename, so a press mid-write can never read a half-written clip. */
    char part[160]; snprintf(part, sizeof part, "%s.part", ACK_CLIP);
    FILE *out = fopen(part, "wb");
    if (!out) { fprintf(stderr, "chime: cannot write %s\n", part); return -1; }
    size_t w = fwrite(buf, 1, n, out);
    fclose(out);
    if (w != n) { remove(part); fprintf(stderr, "chime: short write\n"); return -1; }
    if (rename(part, ACK_CLIP) != 0) { remove(part); fprintf(stderr, "chime: rename failed\n"); return -1; }
    fprintf(stderr, "chime volume -> %d%% (%u bytes)\n", pct, (unsigned)n);
    return pct;
}

static void play_async(const char *path)
{
    pid_t a = fork();
    if (a < 0)
        return;
    if (a == 0) {
        if (fork() == 0) {
            char url[256];
            snprintf(url, sizeof url,
                     "http://127.0.0.1:8001/playaudio?file=%s", path);
            int dn = open("/dev/null", O_WRONLY);
            if (dn >= 0) { dup2(dn, 1); dup2(dn, 2); }
            /* 🔴 `get`, never `get2` — get2 writes its download to ota.bin, which is
             * firmware-shaped territory. And the verb is a literal here so nothing
             * can substitute a destructive one. */
            execl("/bin/httpclt", "httpclt", "get", url, (char *)0);
            _exit(127);
        }
        _exit(0);
    }
    waitpid(a, 0, 0);          /* reaps the intermediate immediately */
}

static int read_pin(int pin)
{
    char cmd[96];
    snprintf(cmd, sizeof cmd, "gio -g %d 2>/dev/null", pin);
    FILE *f = popen(cmd, "r");
    if (!f) return -1;
    char line[128]; int v = -1;
    while (fgets(line, sizeof line, f)) {
        char *p = strstr(line, "gio.value = ");
        if (p) v = atoi(p + 12);
    }
    pclose(f);
    return v;
}

static void publish_discovery(int fd)
{
    static char j[2048];
    int need = snprintf(j, sizeof j,
      "{\"dev\":{\"ids\":\"icam365_%s\",\"name\":\"%s\","
      "\"cns\":[[\"mac\",\"%s\"]],\"mf\":\"EYEPLUS / iCam365\","
      "\"mdl\":\"Augentix HC1703L\"},"
      "\"o\":{\"name\":\"icam365-agent\",\"sw\":\"0.1\"},"
      "\"avty_t\":\"%s\",\"pl_avail\":\"online\",\"pl_not_avail\":\"offline\","
      "\"cmps\":{"
        "\"btn\":{\"p\":\"event\",\"name\":\"Talk button\",\"stat_t\":\"%s\","
                 "\"evt_typ\":[\"press\"],\"uniq_id\":\"icam365_%s_button\"},"
        "\"gain\":{\"p\":\"number\",\"name\":\"Speaker gain\",\"cmd_t\":\"%s\","
                  "\"stat_t\":\"%s\",\"min\":0,\"max\":%d,\"step\":1,"
                  "\"mode\":\"slider\",\"uniq_id\":\"icam365_%s_gain\"},"
        "\"cap\":{\"p\":\"binary_sensor\",\"name\":\"Capture alive\","
                 "\"stat_t\":\"%s\",\"pl_on\":\"yes\",\"pl_off\":\"no\","
                 "\"uniq_id\":\"icam365_%s_capture\"},"
        /* ⚠️ NAMED "Uptime", NOT "Agent uptime". HA derives the entity_id from the
         * device name plus this one, so "Agent uptime" would become
         * sensor.icam365_230_agent_uptime — and the staleness automation on the HA
         * side references sensor.icam365_230_uptime. That automation is fail-closed,
         * so a mismatch would not fail silently: it would alert every 5 minutes
         * forever about a sensor that never existed. Caught by reading, before
         * either side shipped. Change one of these two and you must change both. */
        "\"up\":{\"p\":\"sensor\",\"name\":\"Uptime\",\"stat_t\":\"%s\","
                "\"unit_of_meas\":\"s\",\"dev_cla\":\"duration\","
                "\"uniq_id\":\"icam365_%s_uptime\"},"
        /* JP asked for the volumes on the dashboard. Named "Chime volume" so the
         * entity reads chime_volume, distinct from the speaker gain beside it. */
        "\"chime\":{\"p\":\"number\",\"name\":\"Chime volume\",\"cmd_t\":\"%s\","
                   "\"stat_t\":\"%s\",\"min\":0,\"max\":100,\"step\":5,"
                   "\"unit_of_meas\":\"%%\",\"mode\":\"slider\","
                   "\"uniq_id\":\"icam365_%s_chime\"}"
      "}}",
      MAC_FLAT, DEV_NAME, MAC_COLON, T_STATUS, T_BUTTON, MAC_FLAT,
      T_GAIN_SET, T_GAIN, GAIN_CEILING, MAC_FLAT, T_CAP, MAC_FLAT,
      T_UPTIME, MAC_FLAT,
      T_CHIME_SET, T_CHIME, MAC_FLAT);
    /* 🔴 REFUSE TO PUBLISH A TRUNCATED PAYLOAD. snprintf() truncates SILENTLY and
     * returns the length it WANTED, so a buffer one component too small yields
     * invalid JSON that HA discards without a word: no entities appear, nothing
     * explains it, and the camera looks broken while the agent reports success.
     * There is room — but the next component added is exactly when this bites, and
     * it would bite silently. Publishing nothing and saying so is strictly better
     * than publishing half a device.
     *
     * ⚠️ This comment used to say "~870 of 2048". MEASURED 2026-08-11 by capturing
     *    the real PUBLISH frame: 1160 B with a short name, 1211 B worst case (a
     *    maximum-length label). The old figure predated the chime component and had
     *    drifted ~290 B low — a stale number in a comment about not overflowing is
     *    the kind of thing that reads as reassurance while being evidence of nothing.
     *
     * The device name is now VARIABLE (argv label), which is what turns a static
     * "there is room" into a runtime question. Safe on both counts: the name is
     * hard-bounded at DEV_NAME_MAX, AND this check needs no adjusting however long
     * the name grows, because snprintf returns the length it WANTED, not the length
     * it wrote — so it measures the real payload, not the truncated one. */
    if (need < 0 || (size_t)need >= sizeof j) {
        fprintf(stderr, "discovery payload would need %d bytes but the buffer is "
                        "%u — NOT publishing truncated JSON. Grow j[] and rebuild; "
                        "HA silently ignores malformed discovery, so this would "
                        "otherwise present as 'the entities never appeared'.\n",
                need, (unsigned)sizeof j);
        return;
    }
    /* Retained: HA must find the device after ITS own restart, not only after
     * ours. Discovery and state are retained; COMMAND topics never are — a
     * retained command replays to every new subscriber, so a retained play would
     * make the camera speak on every reconnect, boot and WiFi blip, presenting as
     * a haunted camera with nothing in HA to explain it. */
    mqtt_publish(fd, T_DISCOVERY, j, 1, 1);
}

static void handle_message(int fd, const char *topic, const char *payload)
{
    if (strcmp(topic, T_CHIME_SET) == 0) {
        int applied = chime_apply(atoi(payload));
        if (applied >= 0) {
            char v[16]; snprintf(v, sizeof v, "%d", applied);
            /* RETAINED, and that is the whole preference store. A reboot wipes /tmp,
             * but the broker still holds this value and redelivers it on subscribe —
             * so the human's chosen chime level survives a reboot for free, without a
             * file on the camera or an input_number in HA. The mixer gain has no such
             * memory, which is exactly why it comes back wrong and this will not. */
            mqtt_publish(fd, T_CHIME, v, 1, 1);
        }
        return;
    }
    if (strcmp(topic, T_GAIN_SET) == 0) {
        int want = atoi(payload);
        int clamped = 0;
        int applied = gain_apply(want, &clamped);
        if (clamped)
            fprintf(stderr, "gain/set %d CLAMPED to %d (ceiling %d, siren %d)\n",
                    want, applied, GAIN_CEILING, SIREN_GAIN);
        else
            fprintf(stderr, "gain/set %d applied, device reports %d\n", want, applied);
        char v[16]; snprintf(v, sizeof v, "%d", applied);
        /* Echo the APPLIED value, retained. Mandatory, not cosmetic: a
         * non-optimistic `number` waits for its state topic, so without this the
         * slider snaps back to the old value and reads as broken hardware. And
         * echoing the clamped value is what makes the clamp VISIBLE in HA rather
         * than a silent override. */
        mqtt_publish(fd, T_GAIN, v, 1, 1);
    } else if (strcmp(topic, "homeassistant/status") == 0) {
        /* HA restarted and forgot everything not retained. Re-announce so the
         * device does not quietly vanish from the UI while the agent is fine. */
        if (strncmp(payload, "online", 6) == 0) {
            fprintf(stderr, "HA came online — re-publishing discovery\n");
            publish_discovery(fd);
            mqtt_publish(fd, T_STATUS, "online", 1, 1);
            int g = gain_read();
            if (g >= 0) { char v[16]; snprintf(v, sizeof v, "%d", g);
                          mqtt_publish(fd, T_GAIN, v, 1, 1); }
        }
    } else if (strcmp(topic, T_PLAY_SET) == 0) {
        /* Transport swap is deliberately the LAST migration step, so this is a
         * stub that answers rather than a half-built player: the working reply
         * path still goes through the media_player's ssh leg, and breaking it
         * mid-migration would take away the one thing already verified. */
        fprintf(stderr, "play/set received (not yet implemented): %.120s\n", payload);
        mqtt_publish(fd, T_PLAY_RES,
                     "{\"ok\":false,\"error\":\"play not implemented yet\"}", 1, 0);
    }
}

int main(int argc, char **argv)
{
    if (argc < 5) {
        fprintf(stderr,
                "usage: %s <broker> <port> <user> <pass> [label]\n"
                "  [label] names the HA device \"iCam365 <label>\" (entity_ids\n"
                "  icam365_<label>_*). Omitted -> \"iCam365 <mac-flat>\". Quote a\n"
                "  label containing spaces. Identity/topics are MAC-keyed either way.\n",
                argv[0]);
        return 2;
    }
    /* 🔴 A LABEL WITH AN UNQUOTED SPACE IS THE SILENT-WRONG-NAME CASE. `deploy-unit
     * ... back door` arrives as argv[5]="back", argv[6]="door": the agent starts
     * fine, HA shows "iCam365 back", and the entity_ids are wrong forever with
     * nothing anywhere calling it a mistake. Refusing would kill a boot-hook start
     * over a cosmetic string, so it runs — loudly. */
    if (argc > 6)
        fprintf(stderr, "⚠️  %d extra argument(s) after the label are IGNORED — if "
                        "the label contains spaces it must be QUOTED, or only its "
                        "first word becomes the device name\n", argc - 6);
    const char *label = (argc >= 6) ? argv[5] : NULL;
    signal(SIGINT, on_sig); signal(SIGTERM, on_sig); signal(SIGPIPE, SIG_IGN);
    /* 🔴 BOUNDED RETRY, BECAUSE THE ONE-SHOT VERSION MADE PERSISTENCE UNTESTABLE.
     *
     * The refuse-rather-than-invent rule below is right and unchanged: a wrong MAC
     * would collide two cameras in HA's device registry, the exact failure the MAC
     * keying exists to prevent. What was wrong was WHERE the check sat — outside the
     * reconnect loop, so a single failure was fatal.
     *
     * The boot hook runs from `custom_pre_init.sh`, i.e. at PRE-INIT, where wlan0
     * very likely does not exist yet. So the one-shot version would:
     *   - pass every hand test, because a human tests with the network already up;
     *   - exit rc=3 on every real cold boot and never come back.
     *
     * 🔑 And the failure would have been INVISIBLE. A Last Will is registered by a
     *    CONNECT, so an agent that never connects never arms one — while the RETAINED
     *    "online" from the previous session persists, along with retained gain and
     *    capture values. HA would show the device available and healthy over a dead
     *    agent and a button that does nothing.
     *
     * So: wait for the interface, never invent an identity, and give up loudly after
     * a bounded wait rather than spinning forever.
     */
    {
        int tries = 0;
        while (read_mac() != 0) {
            if (++tries >= MAC_WAIT_TRIES) {
                fprintf(stderr, "cannot read wlan0 MAC after %d attempts (%ds) — "
                                "refusing to start rather than invent an identity\n",
                        tries, MAC_WAIT_TRIES * MAC_WAIT_S);
                return 3;
            }
            if (tries == 1)
                fprintf(stderr, "wlan0 MAC not readable yet — waiting for the "
                                "interface (pre-init boot is expected here)\n");
            sleep_s(MAC_WAIT_S);
        }
        if (tries)
            fprintf(stderr, "wlan0 appeared after %ds\n", tries * MAC_WAIT_S);
    }
    fprintf(stderr, "identity: %s\n", MAC_COLON);
    /* AFTER read_mac(): the unlabelled fallback name is the MAC, so this cannot be
     * hoisted above the identity wait without silently naming the device
     * "iCam365 " on every pre-init boot. */
    build_dev_name(label);
    fprintf(stderr, "device name: \"%s\"%s\n", DEV_NAME,
            label ? "" : "  (no label given — pass one to get readable entity_ids)");
    build_topics();
    setvbuf(stderr, NULL, _IOLBF, 0);

    int backoff = 2;
    int gain_restored = 0;          /* once per PROCESS — see GAIN_ON_START */
    int chime_rendered = 0;         /* default render; a retained value overrides it */
    while (running) {
        int fd = mqtt_connect(argv[1], atoi(argv[2]), argv[3], argv[4]);
        if (fd < 0) {
            fprintf(stderr, "connect failed rc=%d; retrying in %ds\n", fd, backoff);
            sleep_s(backoff);
            if (backoff < 60) backoff *= 2;
            continue;
        }
        backoff = 2;
        fprintf(stderr, "connected to broker\n");

        if (!chime_rendered) {
            chime_rendered = 1;
            int c0 = chime_apply(CHIME_DEFAULT_PCT);
            if (c0 >= 0) { char v[16]; snprintf(v, sizeof v, "%d", c0);
                           mqtt_publish(fd, T_CHIME, v, 1, 1); }
        }
        if (!gain_restored) {
            gain_restored = 1;
            int clamped = 0;
            int applied = gain_apply(GAIN_ON_START, &clamped);
            fprintf(stderr, "startup gain -> %d (requested %d%s)\n",
                    applied, GAIN_ON_START, clamped ? ", CLAMPED" : "");
        }

        const char *subs[4] = { T_GAIN_SET, T_PLAY_SET, T_CHIME_SET,
                                "homeassistant/status" };
        mqtt_subscribe(fd, subs, 4);
        publish_discovery(fd);
        mqtt_publish(fd, T_STATUS, "online", 1, 1);
        int g0 = gain_read();
        if (g0 >= 0) { char v[16]; snprintf(v, sizeof v, "%d", g0);
                       mqtt_publish(fd, T_GAIN, v, 1, 1); }
        mqtt_publish(fd, T_CAP, p2pcam_alive() == 1 ? "yes" : "no", 1, 1);

        int last = read_pin(BTN_PIN), cand = last, agree = 0;
        if (last < 0) last = 1, cand = 1;
        /* 🔴 MONOTONIC, NOT WALL CLOCK — and using time(NULL) here cost two
         * debugging cycles. This camera's clock STEPS (observed correcting by ~9 h
         * in one session, and p2pcam runs a scheduled-reboot timer that touches
         * time). A wall-clock delta can therefore stall or go NEGATIVE, so
         * `now - last_ping >= 30` never becomes true, the PINGREQ is never sent,
         * and the broker times the client out at 1.5x keepalive — measured at
         * exactly 91 s, twice, with the keepalive code sitting right there looking
         * correct.
         *
         * 🔑 I had ALREADY switched the press-duration timer to CLOCK_MONOTONIC for
         *    precisely this reason, in this same file, and still reached for
         *    time(NULL) for the keepalive. Fixing a hazard in one place does not fix
         *    the habit — grep for the pattern, not just the symptom. */
        long last_ping_ms = now_ms(), last_cap_ms = 0, last_hb_ms = 0;
        long press_start_ms = 0;
        /* One-time instrumentation: the loop period determines the SMALLEST press
         * this agent can physically detect (period x DEBOUNCE). Assuming it equals
         * POLL_MS is how a "160 ms" minimum turned out to be much larger in
         * practice, so measure it and say it out loud. */
        long loop_t0 = now_ms();
        int loop_n = 0, loop_reported = 0;
        unsigned char buf[4096];

        while (running) {
            /* ---- housekeeping FIRST -----------------------------------
             * 🔴 THIS MUST RUN BEFORE ANY `continue`, AND IT USED TO NOT.
             *
             * The keepalive originally sat at the BOTTOM of this loop. Every
             * read_pin() forks a `gio` child, so SIGCHLD lands constantly and
             * poll() returns EINTR often — and each EINTR `continue` jumped past
             * the end of the body, skipping the ping. The broker then timed us out
             * at 1.5x keepalive: measured at 91 seconds, every time.
             *
             * 🔑 The EINTR fix that stopped a crash loop silently introduced a
             *    90-second one. `continue` plus end-of-loop housekeeping is the
             *    trap — work is only "periodic" if EVERY path reaches it. Putting
             *    it first makes that true by construction rather than by review.
             */
            long now = now_ms();
            if (!loop_reported && ++loop_n >= 40) {
                loop_reported = 1;
                long per = (now - loop_t0) / loop_n;
                fprintf(stderr, "loop period ~%ld ms over %d iters => minimum "
                                "detectable press ~%ld ms (POLL_MS=%d x DEBOUNCE=%d "
                                "assumed %d ms)\n",
                        per, loop_n, per * DEBOUNCE, POLL_MS, DEBOUNCE,
                        POLL_MS * DEBOUNCE);
            }
            if (now - last_ping_ms >= (KEEPALIVE / 2) * 1000L) {
                unsigned char ping[2] = { 0xC0, 0x00 };
                if (wr(fd, ping, 2) < 0) {
                    fprintf(stderr, "keepalive write failed errno=%d\n", errno);
                    break;
                }
                last_ping_ms = now;
                /* Logged so the NEXT failure is diagnosable in one run instead of
                 * three: a silent keepalive is indistinguishable from a keepalive
                 * that never fires, which is exactly what happened here. */
                fprintf(stderr, "ping\n");
            }
            /* Refresh liveness periodically — a value published once at connect
             * would be a snapshot presented as a state, and p2pcam can die long
             * after we came up. */
            if (now - last_cap_ms >= 60000L) {
                last_cap_ms = now;
                mqtt_publish(fd, T_CAP, p2pcam_alive() == 1 ? "yes" : "no", 1, 1);
            }
            /* 🔑 FRESHNESS, not liveness — and the value is free. now_ms() already
             * reads /proc/uptime, so now/1000 IS the camera's uptime in seconds and
             * resets on reboot, which is exactly the semantic HA wants.
             *
             * Why this exists at all: availability alone cannot report an agent that
             * NEVER STARTED, because a will is armed by a CONNECT. Retained "online"
             * from the previous session then sits over a dead agent. HA watches this
             * topic going stale instead, which catches all three cases — died after
             * connecting, never started, and network partition. */
            if (now - last_hb_ms >= HEARTBEAT_MS) {
                last_hb_ms = now;
                char up[24];
                snprintf(up, sizeof up, "%ld", now / 1000L);
                mqtt_publish(fd, T_UPTIME, up, 1, 1);
            }

            /* Poll the button between socket reads: one short wait serves both,
             * so neither starves.
             *
             * 🔴 poll(), NOT select(). MEASURED on this camera: select() returns
             *    errno 38 (ENOSYS, "Function not implemented"). This ARM/uClibc/
             *    kernel-3.18 combination has no usable select syscall, so the
             *    obvious choice is simply unavailable — and it fails at RUNTIME
             *    while compiling and linking perfectly, which is the worst place
             *    for a portability gap to appear.
             *
             * 🔑 This was found in ONE run only because the previous fix made
             *    every break log its reason. Before that, the same failure showed
             *    up as an unexplained reconnect storm with no message at all. */
            struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
            int r = poll(&pfd, 1, POLL_MS);
            /* 🔴 EINTR IS NOT AN ERROR, AND TREATING IT AS ONE CRASH-LOOPED THE
             * AGENT. This loop shells out to `gio` and `amixer` via popen/system,
             * so every child exit raises SIGCHLD — which interrupts select() and
             * returns -1/EINTR. The first version broke the session on ANY r < 0,
             * so the agent reconnected on essentially every button poll: 851
             * "connected to broker" lines in ten seconds, hammering the broker.
             *
             * ⚠️ The tell was the SILENCE, not the noise: the log had no "socket
             *    closed" line, so the exit had to be via one of the two paths that
             *    logged nothing. A break with no message is how a self-inflicted
             *    hot loop hides its cause — every remaining break here logs. */
            if (r < 0) {
                if (errno == EINTR)
                    continue;
                fprintf(stderr, "poll failed errno=%d (%s)\n",
                        errno, strerror(errno));
                break;
            }
            if (r > 0 && (pfd.revents & POLLIN)) {
                int n = (int)read(fd, buf, sizeof buf);
                if (n < 0 && errno == EINTR)
                    continue;                    /* same reason as select() */
                if (n <= 0) {
                    fprintf(stderr, "socket closed (read=%d errno=%d)\n", n, errno);
                    break;
                }
                /* Minimal inbound parse: PUBLISH only, QoS 0/1, one packet per
                 * read. Sufficient because every topic we subscribe to is small
                 * and low-rate; anything else is skipped rather than mis-parsed. */
                if ((buf[0] & 0xF0) == 0x30) {
                    int i = 1, mult = 1, rl = 0;
                    do { rl += (buf[i] & 0x7f) * mult; mult *= 128; } while (buf[i++] & 0x80);
                    int tl = (buf[i] << 8) | buf[i + 1]; i += 2;
                    char topic[256];
                    int tc = tl < (int)sizeof topic - 1 ? tl : (int)sizeof topic - 1;
                    memcpy(topic, buf + i, (size_t)tc); topic[tc] = 0; i += tl;
                    if (((buf[0] >> 1) & 3) > 0) i += 2;   /* packet id */
                    int plen = rl - (2 + tl) - ((((buf[0] >> 1) & 3) > 0) ? 2 : 0);
                    char pay[1024];
                    int pc = plen > 0 && plen < (int)sizeof pay ? plen : 0;
                    memcpy(pay, buf + i, (size_t)pc); pay[pc] = 0;
                    handle_message(fd, topic, pay);
                }
            }

            /* ---- button ------------------------------------------------- */
            int v = read_pin(BTN_PIN);
            if (v == 0 || v == 1) {
                if (v == cand) agree++; else { cand = v; agree = 1; }
                if (agree >= DEBOUNCE && cand != last) {
                    if (last == 1 && cand == 0) {
                        /* PRESS: ack immediately, publish nothing yet.
                         *
                         * The local ack is the SAFETY feature and must not wait
                         * for anything — the interval between a tap and audible
                         * feedback is exactly when a person decides it failed and
                         * HOLDS, and a hold is the factory-reset risk on this pin.
                         */
                        press_start_ms = now_ms();
                        play_async(ACK_CLIP);      /* non-blocking; see play_async */
                        fprintf(stderr, "press (ack fired)\n");
                    } else if (last == 0 && cand == 1) {
                        /* 🔑 PUBLISH ON RELEASE, WITH THE MEASURED DURATION.
                         *
                         * The first version published on the falling edge with
                         * duration_ms hardcoded to POLL_MS*DEBOUNCE. That made the
                         * HA-side tap guard (`duration_ms < 800`) DECORATIVE: a
                         * constant 160 can never fail the test, so the condition
                         * could not reject anything while looking like protection.
                         * A guard that cannot fire is worse than no guard, because
                         * it gets trusted.
                         *
                         * You cannot report a duration you have not finished
                         * measuring — so the event moves to the release edge, where
                         * the number is real. The cost is that the assist starts
                         * one press-length later (~200 ms for a tap), which is
                         * imperceptible and already covered by the beep the user
                         * heard on the way down.
                         *
                         * A hold that is never released now produces NO event at
                         * all, which is the correct behaviour for a gesture we
                         * refuse to support.
                         *
                         * 🔴 JSON, NOT a bare string: HA's `event` platform does
                         *    json_loads_object() then pops "event_type", and a bare
                         *    "press" is SILENTLY discarded — entity stays unknown
                         *    with no error anywhere.
                         */
                        long dur = press_start_ms ? (now_ms() - press_start_ms) : -1;
                        press_start_ms = 0;
                        char msg[160];
                        snprintf(msg, sizeof msg,
                                 "{\"event_type\":\"press\",\"duration_ms\":%ld}",
                                 dur);
                        /* 🔊 TEACH THE GESTURE. A rejected press was previously
                         * SILENT — beep, then nothing, which is indistinguishable
                         * from a broken system and gives the user no way to learn
                         * the difference. Worse, it invites holding LONGER, and a
                         * long hold on this pin is the factory-reset gesture. So
                         * the reject gets its own voice: descending two-tone,
                         * clearly distinct from the rising ack, soft and short.
                         *
                         * Fired locally on the agent's own measurement rather than
                         * waiting for HA — the feedback has to be immediate to
                         * teach anything, and HA's rejection produces nothing
                         * audible by construction.
                         *
                         * Only on this branch. A valid tap never hears it. */
                        if (dur >= HOLD_REJECT_MS || (dur >= 0 && dur < TAP_MIN_MS)) {
                            play_async(NOPE_CLIP);
                            fprintf(stderr, "%s %ld ms — outside [%d,%d) so HA will "
                                            "reject it; nope clip played so the press "
                                            "is never silently ignored\n",
                                    dur >= HOLD_REJECT_MS ? "HELD" : "TOO SHORT",
                                    dur, TAP_MIN_MS, HOLD_REJECT_MS);
                        }
                        mqtt_publish(fd, T_BUTTON, msg, 1, 0);  /* never retained */
                        fprintf(stderr, "TAP published (duration_ms=%ld)\n", dur);
                    }
                    last = cand;
                }
            }

        }
        /* Say goodbye explicitly when we are leaving on purpose. The LWT covers
         * the crash case; this covers the clean one, so `offline` is not left to
         * a keepalive timeout. */
        mqtt_publish(fd, T_STATUS, "offline", 1, 1);
        close(fd);
        if (running) sleep_s(2);
    }
    fprintf(stderr, "agent stopped\n");
    return 0;
}
