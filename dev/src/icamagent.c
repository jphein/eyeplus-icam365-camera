/* icamagent — self-discovering hardware agent with an embedded web UI.
 *
 * Runs ON the camera. Probes what the hardware actually is, documents every
 * finding with its evidence, and serves the result as a web page from the
 * device itself. No runtime, no interpreter, no dependencies.
 *
 * WHY C, AND WHY THIS SHAPE. Measured on a live 47.x unit, 2026-08-07:
 *
 *     MemTotal      35688 kB      MemAvailable  11456 kB
 *     /home          3.8 M         676 K free      <- flash, 83% full
 *     /tmp          17.4 M tmpfs
 *     1 CPU core, and /p2pcam/ipc already holds most of it
 *
 * 🔴 THE BINDING CONSTRAINT IS /home, NOT RAM. 676 KB of persistent writable
 * space. Filling it does not slow the camera — it breaks the camera's ability
 * to save its WiFi config and PPCS identity, which live there. This runs from
 * /tmp or the SD card and NEVER installs into /home. Every off-the-shelf agent
 * is 10-50x the entire free flash; that is the argument, not a taste for C.
 *
 * 🔴 MUST BE STATIC. The two families share an ABI and NOT a libc: 57.x is
 * genuine uClibc-ng, 47.x is musl shipping /lib/ld-uClibc.so.0 as a SYMLINK to
 * musl. A dynamic build loads on both and dies at relocation.
 *
 * 🔴 opendir() IS UNUSABLE HERE. It returns ENOSYS (38) — the toolchain's libc
 * calls a syscall this 2016-era kernel does not implement. Measured, not
 * guessed. We call getdents64 directly. THIS IS THE CLASS OF THING THE AGENT
 * EXISTS TO FIND: the failure was invisible until code ran on the device, and
 * it presented as "no processes found" rather than as an error.
 *
 * BUILD: make static
 * RUN:   /tmp/icamagent            one JSON line, exit
 *        /tmp/icamagent -w 8088    serve the discovery web UI on :8088
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <sys/utsname.h>
#include <sys/sysinfo.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <netinet/in.h>

/* ---------- primitives -------------------------------------------------- */

static int slurp(const char *path, char *buf, size_t n)
{
    int fd = open(path, O_RDONLY);
    ssize_t r;
    if (fd < 0) return -1;
    r = read(fd, buf, n - 1);
    close(fd);
    if (r < 0) return -1;
    buf[r] = 0;
    return 0;
}

static void firstline(char *s) { char *p = strchr(s, '\n'); if (p) *p = 0; }

/* Directory listing via raw getdents64. See the ENOSYS note above — opendir()
 * is not available on this kernel/libc pairing, and its failure looks like an
 * empty directory rather than an error. */
struct lde { long long ino; long long off; unsigned short reclen; unsigned char type; char name[]; };

static int dir_each(const char *path, void (*cb)(const char *, void *), void *ctx)
{
    char buf[8192];
    int fd = open(path, O_RDONLY | O_DIRECTORY), n, seen = 0;
    if (fd < 0) return -1;
    while ((n = (int)syscall(SYS_getdents64, fd, buf, sizeof buf)) > 0) {
        int pos = 0;
        while (pos < n) {
            struct lde *d = (struct lde *)(buf + pos);
            if (d->name[0] != '.') { cb(d->name, ctx); seen++; }
            pos += d->reclen;
        }
    }
    close(fd);
    return seen;
}

/* ---------- discovery --------------------------------------------------- */

struct find { char key[40]; char val[220]; char how[120]; };
static struct find F[128];
static int NF;

/* Every finding carries HOW it was obtained. A value without provenance is
 * exactly what this project keeps being bitten by — a name standing in for an
 * identity, a status standing in for an effect. */
/* 🔴 JSON values MUST be escaped. /proc/mtd emits  mtd0: ... "uboot"  and the
 * raw quotes produced output that LOOKED like JSON and would not parse — an
 * error arriving as plausible data, which is this project's signature defect.
 * Escaping at the point of storage means every consumer is safe, rather than
 * each one remembering. */
static void jesc(char *dst, size_t n, const char *src)
{
    size_t o = 0;
    for (; *src && o + 2 < n; src++) {
        if (*src == '"' || *src == '\\') { dst[o++] = '\\'; dst[o++] = *src; }
        else if ((unsigned char)*src < 0x20) dst[o++] = ' ';
        else dst[o++] = *src;
    }
    dst[o] = 0;
}

static void add(const char *key, const char *val, const char *how)
{
    if (NF >= 128 || !val || !*val) return;
    snprintf(F[NF].key, sizeof F[NF].key, "%s", key);
    jesc(F[NF].val, sizeof F[NF].val, val);
    snprintf(F[NF].how, sizeof F[NF].how, "%s", how);
    NF++;
}

static void addf(const char *key, const char *how, const char *fmt, ...)
{
    char tmp[220];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    add(key, tmp, how);
}

/* One <Tag>value</Tag> out of hardinfo.bin — the per-board XML the firmware
 * reads at boot. ⚠️ GPIO numbers are PER-BOARD: IrCut is 80/79 on 57.x and
 * 14/15 on 47.x. Nothing transfers; always read the unit in front of you. */
static int hwinfo(const char *tag, char *out, size_t n)
{
    static const char *paths[] = { "/home/hardinfo.bin", "/bak/hardinfo.bin", NULL };
    char open_tag[64], buf[8192], *p, *q;
    int i;
    snprintf(open_tag, sizeof open_tag, "<%s>", tag);
    for (i = 0; paths[i]; i++) {
        if (slurp(paths[i], buf, sizeof buf) < 0) continue;
        if ((p = strstr(buf, open_tag))) {
            p += strlen(open_tag);
            if ((q = strchr(p, '<'))) {
                size_t len = (size_t)(q - p);
                if (len >= n) len = n - 1;
                memcpy(out, p, len); out[len] = 0;
                return 0;
            }
        }
    }
    return -1;
}

static long meminfo_kb(const char *key)
{
    char buf[4096], *p;
    long v = -1;
    if (slurp("/proc/meminfo", buf, sizeof buf) < 0) return -1;
    if ((p = strstr(buf, key))) sscanf(p + strlen(key), " %ld", &v);
    return v;
}

static int udp_bound(unsigned port)
{
    char buf[16384], *line, *save;
    unsigned local;
    if (slurp("/proc/net/udp", buf, sizeof buf) < 0) return -1;
    for (line = strtok_r(buf, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        char *c = strchr(line, ':');
        if (!c || !(c = strchr(c + 1, ':'))) continue;
        if (sscanf(c + 1, "%x", &local) == 1 && local == port) return 1;
    }
    return 0;
}

static int PROC_N, PROC_P2P;
static void proc_cb(const char *name, void *ctx)
{
    char path[64], comm[128];
    (void)ctx;
    if (name[0] < '0' || name[0] > '9') return;
    PROC_N++;
    snprintf(path, sizeof path, "/proc/%s/comm", name);
    if (slurp(path, comm, sizeof comm) == 0) {
        firstline(comm);
        if (strstr(comm, "p2pcam") || strstr(comm, "ipc") || strstr(comm, "TgSDK")) PROC_P2P++;
    }
}

static char MTD[512];
static void mtd_cb(const char *name, void *ctx)
{
    (void)ctx;
    if (strncmp(name, "mtd", 3) == 0 && !strchr(name, 'r') && strlen(name) <= 5) {
        if (strlen(MTD) + strlen(name) + 2 < sizeof MTD)
            { if (*MTD) strcat(MTD, " "); strcat(MTD, name); }
    }
}

static long slurp_field(const char *path, const char *key); /* defined below */

static void discover(void)
{
    struct utsname u;
    struct sysinfo si;
    char b[8192], v[220];
    long tot, avail;

    /* --- identity ---------------------------------------------------- */
    if (uname(&u) == 0) {
        addf("kernel", "uname(2)", "%s %s", u.sysname, u.release);
        add("arch", u.machine, "uname(2)");
    }
    if (hwinfo("Model", v, sizeof v) == 0)         add("board.model", v, "hardinfo.bin <Model>");
    if (hwinfo("FirmwareIdent", v, sizeof v) == 0) add("board.firmware_ident", v, "hardinfo.bin <FirmwareIdent>");
    if (hwinfo("BoardType", v, sizeof v) == 0)     add("board.type", v, "hardinfo.bin <BoardType>");
    if (hwinfo("Manufacturer", v, sizeof v) == 0)  add("board.vendor", v, "hardinfo.bin <Manufacturer>");
    if (hwinfo("WifiChip", v, sizeof v) == 0)
        add("board.wifi_chip_CLAIMED", v, "hardinfo.bin — ⚠️ known to be WRONG on some units; the loaded driver is authoritative");

    /* --- libc: the thing that broke the first build ------------------- */
    if (slurp("/lib/ld-musl-arm.so.1", b, 64) == 0 || access("/lib/ld-musl-arm.so.1", F_OK) == 0)
        add("libc", "musl", "/lib/ld-musl-arm.so.1 present — ⚠️ /lib/ld-uClibc.so.0 is a SYMLINK to it, so the interpreter PATH lies");
    else if (access("/lib/ld-uClibc.so.0", F_OK) == 0)
        add("libc", "uClibc-ng", "/lib/ld-uClibc.so.0 with no musl loader present");

    /* --- cpu / memory ------------------------------------------------- */
    if (slurp("/proc/cpuinfo", b, sizeof b) == 0) {
        char *p;
        if ((p = strstr(b, "model name")) || (p = strstr(b, "Processor"))) {
            char *c = strchr(p, ':'); char *e = c ? strchr(c, '\n') : NULL;
            if (c && e) { size_t l = (size_t)(e - c - 2); if (l > 200) l = 200; memcpy(v, c + 2, l); v[l] = 0; add("cpu", v, "/proc/cpuinfo"); }
        }
        if ((p = strstr(b, "Hardware"))) {
            char *c = strchr(p, ':'); char *e = c ? strchr(c, '\n') : NULL;
            if (c && e) { size_t l = (size_t)(e - c - 2); if (l > 200) l = 200; memcpy(v, c + 2, l); v[l] = 0; add("cpu.hardware", v, "/proc/cpuinfo Hardware"); }
        }
    }
    addf("cpu.cores", "sysconf(_SC_NPROCESSORS_ONLN)", "%ld", sysconf(_SC_NPROCESSORS_ONLN));
    tot = meminfo_kb("MemTotal:"); avail = meminfo_kb("MemAvailable:");
    addf("mem.total_kb", "/proc/meminfo", "%ld", tot);
    addf("mem.available_kb", "/proc/meminfo — 🔴 this, not RAM, is rarely the limit; /home is", "%ld", avail);
    /* The agent's OWN resident memory. Read natively from /proc/self/status — no
     * awk/sed subshell fork — which satisfies BOTH self proposals at once:
     * opt-agent-rss-baseline (report agent_rss_kb) and opt-agent-sed-filter (drop
     * the awk pipeline; native C beats both awk and sed). discover() re-runs per
     * request, so this is live: a rising value across cycles flags a parsing leak. */
    {
        long rss = slurp_field("/proc/self/status", "VmRSS:");
        if (rss > 0)
            addf("agent.rss_kb", "/proc/self/status VmRSS — the agent's own resident "
                 "memory, read natively (no awk/sed fork); watch across cycles for leaks",
                 "%ld", rss);
    }
    if (sysinfo(&si) == 0) addf("uptime_s", "sysinfo(2)", "%ld", si.uptime);
    if (slurp("/proc/loadavg", b, sizeof b) == 0) { firstline(b); add("loadavg", b, "/proc/loadavg — ⚠️ on ONE core"); }

    /* --- flash: the real constraint ----------------------------------- */
    *MTD = 0;
    dir_each("/dev", mtd_cb, NULL);
    add("flash.mtd_devices", *MTD ? MTD : "(none)",
        "/dev scan — 6 partitions => 57.x Augentix, 5 => 47.x xmedia");
    if (slurp("/proc/mtd", b, sizeof b) == 0) {
        char *nl = strchr(b, '\n');
        if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; add("flash.mtd0", nl + 1, "/proc/mtd"); }
    }

    /* --- processes ---------------------------------------------------- */
    PROC_N = PROC_P2P = 0;
    if (dir_each("/proc", proc_cb, NULL) < 0)
        add("proc.scan", "FAILED", "getdents64 on /proc — if this fails nothing below is trustworthy");
    else {
        addf("proc.count", "getdents64 /proc (opendir returns ENOSYS here)", "%d", PROC_N);
        addf("proc.vendor_app", "comm match p2pcam|ipc|TgSDK", "%d", PROC_P2P);
    }

    /* --- PPCS reachability -------------------------------------------- */
    addf("ppcs.udp32108_bound", "/proc/net/udp — 🔑 the vendor app can RUN with this socket ABSENT; process liveness is NOT reachability", "%d", udp_bound(32108));

    /* --- network ------------------------------------------------------ */
    if (slurp("/sys/class/net/wlan0/address", b, sizeof b) == 0) {
        firstline(b);
        add("net.wlan0_mac", b, "sysfs — 🔑 the ONLY per-unit identity these cameras expose; ONVIF unique_id is a shared constant");
    }
    if (slurp("/proc/net/wireless", b, sizeof b) == 0) {
        char *nl = strchr(b, '\n'); if (nl) nl = strchr(nl + 1, '\n');
        if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; add("net.wireless", nl + 1, "/proc/net/wireless"); }
    }

    /* --- GPIO map, per board ------------------------------------------ */
    {
        static const char *pins[] = { "IrCut1B", "IrCut2B", "IrCtrl", "WhiteLight",
                                      "ALarmLight", "SpeakerCtrl", "DualSensorCtrl",
                                      "WifiCtrl", "4GCtrl", NULL };
        int i;
        for (i = 0; pins[i]; i++)
            if (hwinfo(pins[i], v, sizeof v) == 0) {
                char key[40];
                snprintf(key, sizeof key, "gpio.%s", pins[i]);
                add(key, v, "hardinfo.bin — ⚠️ PER-BOARD. Never carry a pin number to another unit.");
            }
    }
}

/* ---------- web UI ------------------------------------------------------ */

static const char *CSS =
"*{box-sizing:border-box}body{margin:0;font:14px/1.5 ui-monospace,Menlo,Consolas,monospace;"
"background:#0d1117;color:#c9d1d9}"
"@media(prefers-color-scheme:light){body{background:#f6f8fa;color:#1f2328}"
".c{background:#fff!important;border-color:#d0d7de!important}.k{color:#0550ae!important}"
"th{background:#f6f8fa!important}.how{color:#57606a!important}}"
"header{padding:18px 20px;border-bottom:1px solid #30363d}"
"h1{margin:0;font-size:18px;letter-spacing:.5px}"
".sub{color:#8b949e;font-size:12px;margin-top:4px}"
"main{padding:18px;max-width:1000px;margin:0 auto}"
".c{background:#161b22;border:1px solid #30363d;border-radius:8px;padding:14px;margin-bottom:16px}"
"h2{font-size:13px;text-transform:uppercase;letter-spacing:1px;color:#8b949e;margin:0 0 10px}"
"table{width:100%;border-collapse:collapse}"
"td,th{padding:6px 8px;border-bottom:1px solid #21262d;text-align:left;vertical-align:top}"
"th{font-size:11px;color:#8b949e;text-transform:uppercase}"
".k{color:#58a6ff;white-space:nowrap}.v{word-break:break-all}"
".how{color:#8b949e;font-size:11px}"
".warn{color:#d29922}.bad{color:#f85149}.ok{color:#3fb950}"
"button{font:inherit;background:#21262d;color:#c9d1d9;border:1px solid #30363d;"
"border-radius:6px;padding:8px 14px;margin:3px;cursor:pointer}"
"button:hover{background:#30363d}"
".danger{border-color:#f85149;color:#f85149}"
"img{max-width:100%;border-radius:6px;border:1px solid #30363d}";

static void send_all(int fd, const char *s, size_t n)
{
    size_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, s + off, n - off);
        if (w <= 0) return;
        off += (size_t)w;
    }
}
static void sendz(int fd, const char *s) { send_all(fd, s, strlen(s)); }

/* ---------- lore: the interpretation, pushed in from the loremaster ------- */

/* The camera measures; something with more memory than this decides what the
 * measurements MEAN and pushes the answer back here, so the device hosts the
 * whole story rather than half of it.
 *
 * 🔴 RAM ONLY, deliberately. Persisting this would put a language model's
 * output onto a device whose writable partition has ~676 KB free and holds the
 * WiFi config and the PPCS identity. A verbose model could fill /home and stop
 * the camera from saving itself. This is display text; the durable copy lives
 * in the pusher's journal, which is on a machine with a disk.
 *
 * ⚠️ Anything on this VLAN can POST here. That is acceptable only because the
 * VLAN is isolated and the blast radius is "text on a page" — this endpoint
 * MUST NOT grow the ability to run, write or configure anything. If it ever
 * needs to, it needs authentication first. */
#define LORE_MAX 6000
static char LORE[LORE_MAX + 1];
static long LORE_AT = -1;          /* camera uptime when pushed; -1 = never */

/* The MODEL PROMPT the off-device agent is working under — pushed here so the
 * device page shows not just what was concluded but WHAT THE AGENT WAS ASKED.
 * Same RAM-only, injection-escaped, isolated-VLAN reasoning as LORE above; it is
 * display text and nothing more. Sized larger because the system prompt carries
 * the whole curriculum phase and the standing rules. */
#define PROMPT_MAX 8000
static char PROMPTX[PROMPT_MAX + 1];
static long PROMPT_AT = -1;

/* WHAT THE AGENT DID — the commands actually executed on this device and their
 * results, pushed in so the page shows the ACTION between the question and the
 * conclusion. With the executor now running probes as root, this is the audit
 * the device itself displays. Same RAM-only, escaped, isolated-VLAN contract. */
#define ACTIONS_MAX 8000
static char ACTIONS[ACTIONS_MAX + 1];
static long ACTIONS_AT = -1;

/* HTML-escape into a bounded buffer. The lore is model-generated text that we
 * splice into a page — unescaped it is both a rendering bug and an injection
 * vector, and the model has no idea it is writing HTML. */
static void hesc(char *dst, size_t cap, const char *src)
{
    size_t o = 0;
    for (; *src && o + 7 < cap; src++) {
        const char *r = (*src == '&') ? "&amp;" : (*src == '<') ? "&lt;"
                      : (*src == '>') ? "&gt;"  : NULL;
        if (r) { size_t l = strlen(r); memcpy(dst + o, r, l); o += l; }
        else dst[o++] = *src;
    }
    dst[o] = 0;
}

static long uptime_now(void)
{
    char b[64];
    int fd = open("/proc/uptime", O_RDONLY);
    ssize_t n;
    if (fd < 0) return -1;
    n = read(fd, b, sizeof b - 1);
    close(fd);
    if (n <= 0) return -1;
    b[n] = 0;
    return strtol(b, NULL, 10);
}

/* Receive a POST body into one named RAM slot. Generic over (dst, dst_max, at)
 * so /lore and /prompt share exactly one parser — a second copy would be a
 * second place for the Content-Length handling to drift. */
static void slot_recv(int fd, char *req, size_t have, size_t cap,
                      char *dst, size_t dst_max, long *at, const char *label)
{
    char *hdrend = strstr(req, "\r\n\r\n"), *p;
    long want = 0;
    size_t bodyhave;

    if (!hdrend) { sendz(fd, "HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"); return; }

    /* Content-Length, matched case-INSENSITIVELY. HTTP header names are
     * case-insensitive by spec, and a parser that only matches one spelling
     * fails by reading a zero-length body from a request that really had one —
     * which looks exactly like "the pusher sent nothing". */
    for (p = req; p + 15 < hdrend; p++)
        if ((*p == 'C' || *p == 'c') && strncasecmp(p, "Content-Length:", 15) == 0) {
            want = strtol(p + 15, NULL, 10);
            break;
        }
    if (want < 0) want = 0;
    if (want > (long)dst_max) want = (long)dst_max;

    bodyhave = have - (size_t)(hdrend + 4 - req);
    while ((long)bodyhave < want && have < cap) {
        ssize_t n = read(fd, req + have, cap - have);
        if (n <= 0) break;                     /* short body is a fact, not a retry */
        have += (size_t)n;
        bodyhave += (size_t)n;
    }
    if ((long)bodyhave > want) bodyhave = (size_t)want;
    if (bodyhave > dst_max) bodyhave = dst_max;

    memcpy(dst, hdrend + 4, bodyhave);
    dst[bodyhave] = 0;
    *at = uptime_now();

    sendz(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
              "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\nstored\n");
    fprintf(stderr, "icamagent: %s updated, %u bytes\n", label, (unsigned)bodyhave);
}

static void page(int fd)
{
    char buf[2048];
    int i;
    char mac[64] = "?", model[64] = "?";

    for (i = 0; i < NF; i++) {
        if (!strcmp(F[i].key, "net.wlan0_mac")) snprintf(mac, sizeof mac, "%s", F[i].val);
        if (!strcmp(F[i].key, "board.model"))   snprintf(model, sizeof model, "%s", F[i].val);
    }

    sendz(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
              "Cache-Control: no-store\r\nConnection: close\r\n\r\n");
    sendz(fd, "<!doctype html><meta charset=utf-8>"
              "<meta name=viewport content='width=device-width,initial-scale=1'>"
              "<title>icamagent</title><style>");
    sendz(fd, CSS);
    sendz(fd, "</style><header><h1>&#9678; icamagent</h1><div class=sub>");
    snprintf(buf, sizeof buf, "%s &middot; %s &middot; self-discovered, served from the camera", model, mac);
    sendz(fd, buf);
    sendz(fd, "</div></header><main>");

    /* findings */
    sendz(fd, "<div class=c><h2>What this device is</h2>"
              "<table><tr><th>property</th><th>value</th><th>how it was determined</th></tr>");
    for (i = 0; i < NF; i++) {
        const char *cls = strstr(F[i].how, "\xf0\x9f\x94\xb4") ? "bad"
                        : strstr(F[i].how, "\xe2\x9a\xa0") ? "warn" : "how";
        snprintf(buf, sizeof buf,
                 "<tr><td class=k>%s</td><td class=v>%s</td><td class='how %s'>%s</td></tr>",
                 F[i].key, F[i].val, cls, F[i].how);
        sendz(fd, buf);
    }
    sendz(fd, "</table></div>");

    /* THE THREE PUSH-IN SLOTS, in narrative order: asked -> did -> concluded.
     * The device measures everything above; these three are filled from off
     * device, because interpretation and action need memory this device lacks. */

    /* 1. asked — the model prompt */
    sendz(fd, "<div class=c><h2>What the agent was asked</h2>");
    if (PROMPT_AT >= 0) {
        static char pesc[PROMPT_MAX * 6 + 16];
        hesc(pesc, sizeof pesc, PROMPTX);
        snprintf(buf, sizeof buf,
                 "<div class=sub>the exact prompt the loremaster sent the model, "
                 "pushed at uptime %ld s &mdash; the curriculum phase and the "
                 "standing rules it works under.</div>"
                 "<pre style='max-height:22em;overflow:auto'>", PROMPT_AT);
        sendz(fd, buf);
        sendz(fd, pesc);
        sendz(fd, "</pre>");
    } else {
        sendz(fd, "<div class=sub>No prompt pushed yet. The off-device agent POSTs "
                  "the system prompt it is using to <code>/prompt</code> so this page "
                  "shows what the model is being asked, not just what it concluded.</div>");
    }
    sendz(fd, "</div>");

    /* 2. did — the commands actually executed on this device, and their output */
    sendz(fd, "<div class=c><h2>What it did</h2>");
    if (ACTIONS_AT >= 0) {
        static char aesc[ACTIONS_MAX * 6 + 16];
        hesc(aesc, sizeof aesc, ACTIONS);
        snprintf(buf, sizeof buf,
                 "<div class=sub>probes actually run on this device (as root, "
                 "read-only, guarded), pushed at uptime %ld s &mdash; the action "
                 "between the question and the conclusion.</div>"
                 "<pre style='max-height:22em;overflow:auto'>", ACTIONS_AT);
        sendz(fd, buf);
        sendz(fd, aesc);
        sendz(fd, "</pre>");
    } else {
        sendz(fd, "<div class=sub>Nothing executed yet. When the agent runs a probe "
                  "on this device its command and output are POSTed to "
                  "<code>/actions</code> &mdash; an audit the device displays itself.</div>");
    }
    sendz(fd, "</div>");

    /* 3. concluded — the interpretation, pushed in, never computed here */
    sendz(fd, "<div class=c><h2>What it means</h2>");
    if (LORE_AT >= 0) {
        static char esc[LORE_MAX * 6 + 16];
        hesc(esc, sizeof esc, LORE);
        snprintf(buf, sizeof buf,
                 "<div class=sub>pushed by the loremaster at uptime %ld s &mdash; "
                 "the camera measures, something with memory interprets.</div><pre>", LORE_AT);
        sendz(fd, buf);
        sendz(fd, esc);
        sendz(fd, "</pre>");
    } else {
        sendz(fd, "<div class=sub>Nothing pushed yet. This device reports what it "
                  "measures; it has 11 MB of RAM and cannot interpret its own findings. "
                  "A process off-device reads <a style='color:#58a6ff' href='/api'>/api</a>, "
                  "asks a model what changed, and POSTs the answer back to "
                  "<code>/lore</code>.</div>");
    }
    sendz(fd, "</div>");

    /* live view */
    sendz(fd, "<div class=c><h2>Live</h2>"
              "<img id=s src='' alt='snapshot'>"
              "<div class=sub id=snote>loading&hellip;</div></div>");

    /* controls */
    sendz(fd, "<div class=c><h2>Controls</h2>"
              "<div class=sub style='margin-bottom:8px'>press &amp; hold to move, release to stop</div>"
              "<button onmousedown=\"hold(7)\" onmouseup=\"stp()\" onmouseleave=\"stp()\" ontouchstart=\"tch(event,7)\" ontouchend=\"stp()\">&#8592; left</button>"
              "<button onmousedown=\"hold(3)\" onmouseup=\"stp()\" onmouseleave=\"stp()\" ontouchstart=\"tch(event,3)\" ontouchend=\"stp()\">&#8593; up</button>"
              "<button onmousedown=\"hold(1)\" onmouseup=\"stp()\" onmouseleave=\"stp()\" ontouchstart=\"tch(event,1)\" ontouchend=\"stp()\">&#8595; down</button>"
              "<button onmousedown=\"hold(6)\" onmouseup=\"stp()\" onmouseleave=\"stp()\" ontouchstart=\"tch(event,6)\" ontouchend=\"stp()\">&#8594; right</button>"
              "<button onclick=\"location.reload()\">&#8635; re-probe</button>"
              "<div class=sub style='margin-top:10px'>"
              "Hold to move, release to stop. Verified vendor map (:8001): &#8592;=act7 "
              "&#8594;=act6 &#8593;=act3 &#8595;=act1, stop=act0 (continuous drive). No position "
              "feedback, no presets, no home. IR-cut is deliberately absent: driving <b>both</b> "
              "pins of the pair latches the filter to the wrong side, and pin numbers differ per board."
              "</div></div>");

    sendz(fd, "<div class=c><h2>Raw</h2><div class=sub>"
              "<a style='color:#58a6ff' href='/api'>/api</a> &mdash; the same findings as JSON."
              "</div></div>");

    /* Snapshot is fetched from :8001 on the SAME host the page came from, so it
     * works regardless of the camera's address. ⚠️ 47.x answers 501 there by
     * design — deliberately unimplemented, not missing — so the note below is a
     * real finding rather than an error message. */
    sendz(fd, "</main><script>"
              "var h=location.hostname;"
              "var im=document.getElementById('s'),nt=document.getElementById('snote');"
              "im.onerror=function(){nt.textContent='no JPEG on this unit \\u2014 :8001/snapshot returns 501 on 47.x, by design (RTSP only)';im.style.display='none'};"
              "im.onload=function(){nt.textContent='/snapshot on :8001'};"
              "im.src='http://'+h+':8001/snapshot?'+Date.now();"
              "function pz(a){fetch('http://'+h+':8001/ptzctrl?act='+a).catch(function(){});}"
              "function hold(a){pz(a);}function stp(){pz(0);}function tch(e,a){e.preventDefault();pz(a);}"
              "</script>");
}

static void api(int fd)
{
    char buf[600];
    int i;
    sendz(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
              "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n{\"findings\":[");
    for (i = 0; i < NF; i++) {
        snprintf(buf, sizeof buf, "%s{\"key\":\"%s\",\"value\":\"%s\",\"how\":\"%s\"}",
                 i ? "," : "", F[i].key, F[i].val, F[i].how);
        sendz(fd, buf);
    }
    sendz(fd, "]}\n");
}

/* ---------- /inventory: phase-1 software discovery ----------------------- */

/* 🔴 READS ONLY. Nothing here spawns a process, and that is the whole point:
 * the off-device half proposes probes, and if the device could run arbitrary
 * ones then a hallucination would become an execution. Everything phases 1 and
 * 2 need is a READ — directories, /proc, /sys, /dev — so the device never
 * grows an execution path for a model to aim at.
 *
 * Streamed rather than collected into the findings array: F[128] with 220-byte
 * values cannot hold a rootfs listing, and truncating an inventory produces the
 * most dangerous artefact available here — a SHORT LIST THAT LOOKS COMPLETE. */

struct dctx { int fd; const char *dir; int *first; };

static void inv_entry(const char *name, void *v)
{
    struct dctx *c = v;
    char path[512], link[256], ename[256], elink[512], out[1200];
    struct stat st;
    ssize_t ln;

    if (!strcmp(name, ".") || !strcmp(name, "..")) return;
    snprintf(path, sizeof path, "%s/%s", c->dir, name);

    link[0] = 0;
    ln = readlink(path, link, sizeof link - 1);
    if (ln > 0) link[ln] = 0;

    if (lstat(path, &st) != 0) st.st_size = 0, st.st_mode = 0;

    jesc(ename, sizeof ename, name);
    jesc(elink, sizeof elink, link);
    snprintf(out, sizeof out,
             "%s{\"name\":\"%s\",\"size\":%ld,\"exec\":%s,\"link\":\"%s\"}",
             *c->first ? "" : ",", ename, (long)st.st_size,
             (st.st_mode & 0111) ? "true" : "false", elink);
    *c->first = 0;
    sendz(c->fd, out);
}

static void inv_dir(int fd, const char *dir)
{
    int first = 1;
    struct dctx c;
    char head[128];
    c.fd = fd; c.dir = dir; c.first = &first;
    snprintf(head, sizeof head, "\"%s\":[", dir);
    sendz(fd, head);
    dir_each(dir, inv_entry, &c);
    sendz(fd, "]");
}

static long slurp_field(const char *path, const char *key)
{
    char b[2048], *p;
    int f = open(path, O_RDONLY);
    ssize_t n;
    if (f < 0) return -1;
    n = read(f, b, sizeof b - 1);
    close(f);
    if (n <= 0) return -1;
    b[n] = 0;
    p = strstr(b, key);
    return p ? strtol(p + strlen(key), NULL, 10) : -1;
}

/* 🔴 THESE ARE TASKS, NOT PROCESSES — and the distinction is not pedantry.
 *
 * Walking PID NUMBERS (rather than reading /proc's directory listing) reaches
 * /proc/<tid>/ for every THREAD, because those directories exist and are
 * readable even though readdir(/proc) never lists them. The first version of
 * this endpoint reported 26 entries for the vendor application. It runs ONE.
 *
 * Left unlabelled that error compounds: every later conclusion about CPU load,
 * memory and "needless daemons to kill" would inherit a rootfs that appears to
 * run two dozen copies of its own camera app. So each entry carries its `tgid`,
 * and `thread` is true whenever tgid != pid. Group by tgid to count processes.
 *
 * Same failure shape as this platform's other traps: a NAME standing in for an
 * IDENTITY. A pid-shaped number is not a process. */
static void inv_tasks(int fd)
{
    int first = 1, p;
    sendz(fd, "\"tasks\":[");
    for (p = 1; p < 8192; p++) {
        char path[64], raw[512], esc[1200], out[1500], comm[64] = "";
        int f, i;
        long tgid;
        ssize_t n;
        snprintf(path, sizeof path, "/proc/%d/cmdline", p);
        f = open(path, O_RDONLY);
        if (f < 0) continue;
        n = read(f, raw, sizeof raw - 1);
        close(f);
        if (n <= 0) { raw[0] = 0; n = 0; }        /* kernel threads: empty cmdline */
        for (i = 0; i < n - 1; i++) if (!raw[i]) raw[i] = ' ';   /* NUL -> space */
        raw[n > 0 ? n : 0] = 0;

        snprintf(path, sizeof path, "/proc/%d/comm", p);
        f = open(path, O_RDONLY);
        if (f >= 0) {
            ssize_t m = read(f, comm, sizeof comm - 1);
            close(f);
            if (m > 0) { comm[m] = 0; for (i = 0; comm[i]; i++) if (comm[i] == '\n') comm[i] = 0; }
        }
        snprintf(path, sizeof path, "/proc/%d/status", p);
        tgid = slurp_field(path, "Tgid:");

        jesc(esc, sizeof esc, raw);
        snprintf(out, sizeof out,
                 "%s{\"pid\":%d,\"tgid\":%ld,\"thread\":%s,\"comm\":\"%s\",\"argv\":\"%s\"}",
                 first ? "" : ",", p, tgid,
                 (tgid > 0 && tgid != p) ? "true" : "false", comm, esc);
        first = 0;
        sendz(fd, out);
    }
    sendz(fd, "]");
}

static void inventory(int fd)
{
    sendz(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
              "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n{");
    sendz(fd, "\"_how\":\"getdents64 + lstat + readlink + /proc reads. "
              "NO process is spawned by this endpoint.\",");

    /* ⚠️ A BusyBox applet symlink is a CLAIM, not a capability. These units
     * carry symlinks for applets that were never compiled in, so `command -v`
     * and this listing agree with each other and both lie. The only proof is
     * running the applet — which this endpoint deliberately will not do. The
     * field name says claimed so a reader cannot forget. */
    sendz(fd, "\"_applets_are_claims\":\"names below may be symlinks to busybox for "
              "applets NOT compiled in; confirm by running, never by listing\",");

    inv_dir(fd, "/bin");    sendz(fd, ",");
    inv_dir(fd, "/sbin");   sendz(fd, ",");
    inv_dir(fd, "/usr/bin");sendz(fd, ",");
    inv_dir(fd, "/usr/sbin");sendz(fd, ",");
    inv_dir(fd, "/lib");    sendz(fd, ",");
    inv_tasks(fd);
    sendz(fd, "}\n");
}

static int serve(int port)
{
    int srv = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    struct sockaddr_in a;
    if (srv < 0) return 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    a.sin_port = htons((unsigned short)port);
    if (bind(srv, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return 1; }
    if (listen(srv, 4) < 0) { perror("listen"); return 1; }
    fprintf(stderr, "icamagent: serving on :%d\n", port);

    for (;;) {
        /* static, not stack: a POST body can be several KB and this is a
         * single-threaded server on a device where stack is not free. */
        static char req[PROMPT_MAX + 2048];    /* must hold the largest POST body */
        int c = accept(srv, NULL, NULL);
        ssize_t n;
        if (c < 0) continue;
        n = read(c, req, sizeof req - 1);
        if (n > 0) {
            req[n] = 0;
            if (strncmp(req, "POST /lore", 10) == 0) {
                /* no re-probe: storing a slot must not cost a discovery pass */
                slot_recv(c, req, (size_t)n, sizeof req - 1, LORE, LORE_MAX, &LORE_AT, "lore");
            } else if (strncmp(req, "POST /prompt", 12) == 0) {
                slot_recv(c, req, (size_t)n, sizeof req - 1, PROMPTX, PROMPT_MAX, &PROMPT_AT, "prompt");
            } else if (strncmp(req, "POST /actions", 13) == 0) {
                slot_recv(c, req, (size_t)n, sizeof req - 1, ACTIONS, ACTIONS_MAX, &ACTIONS_AT, "actions");
            } else if (strncmp(req, "GET /inventory", 14) == 0) {
                inventory(c);               /* no discovery pass: different question */
            } else {
                NF = 0;
                discover();                 /* re-probe per request: cheap, always current */
                if (strncmp(req, "GET /api", 8) == 0) api(c);
                else page(c);
            }
        }
        close(c);
    }
}

/* ---------- main -------------------------------------------------------- */

int main(int argc, char **argv)
{
    int i, port = 0;
    for (i = 1; i < argc; i++)
        if (!strcmp(argv[i], "-w") && i + 1 < argc) port = atoi(argv[++i]);

    if (port) return serve(port);

    discover();
    printf("{\"findings\":[");
    for (i = 0; i < NF; i++)
        printf("%s{\"key\":\"%s\",\"value\":\"%s\"}", i ? "," : "", F[i].key, F[i].val);
    printf("]}\n");
    return 0;
}
