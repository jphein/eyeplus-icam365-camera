# Building and running your own code on these cameras

**Status: CONFIRMED RUNNING ON HARDWARE (57.x, 2026-08-10).** Three binaries built with this
toolchain have executed on a live `icam365` 57.x unit over the SSH transport: a `mqtt_probe`, a
resident `icam365_mqtt_agent` (holds an MQTT session, polls GPIO, drives the mixer), and two
throwaway syscall probes. The `[?]` on the execution step is discharged — but see
**"Static vs dynamic"** below, because *how* you link decides whether the thing works.

## 🔴 The one thing to know — and the first version of this page got it WRONG

**The two platforms share an ABI and do NOT share a libc. You need two toolchains.**

```
57.x Augentix : uClibc-ng 1.0.38   interpreter /lib/ld-uClibc.so.0   (genuine)
47.x xmedia   : musl               interpreter /lib/ld-uClibc.so.0   (a SYMLINK to musl)
```

Both are **ARMv7VE · EABI5 · VFPv4 · hard-float**, so a binary built for either will load and
begin relocating on the other. It then dies:

```
Error relocating /tmp/probe: __uClibc_main: symbol not found
```

### 🔑 Why this was missed, and why it could only be caught by running it

On 47.x the vendor ships **`/lib/ld-uClibc.so.0` as a symlink to musl's `libc.so`**:

```
/lib/ld-musl-arm.so.1 -> libc.so        "musl libc (arm)"
/lib/ld-uClibc.so.0   -> libc.so        <- compatibility symlink
```

So `file` reports the *same interpreter path* on both platforms, and `readelf -A` reports the
same CPU/FP attributes. **Every static check agrees. The path matched; the implementation did
not.**

> ⚠️ **An interpreter path is a NAME, not an identity** — the same error as trusting ONVIF's
> `unique_id`, one layer down. **The only check that distinguishes them is executing a binary on
> the device**, which is why the `check` target below verifies what it *can* and this page tells
> you not to trust it alone.

⚠️ A glibc toolchain works on neither.

## 🔴 Static vs dynamic — BUILD DYNAMIC. Static silently breaks time and select.

**MEASURED 2026-08-10 on a 57.x unit. Same source, same camera, only the linkage differs:**

| function | `-static` | dynamic |
|---|---|---|
| `select()` | **ENOSYS (38)** | works |
| `clock_gettime(CLOCK_MONOTONIC)` | **ENOSYS (38)** | rc=0 — but see below |
| `time(NULL)` | **returns 0** | works |

A statically linked uClibc binary here cannot reach several syscalls, **and they fail silently
into wrong values rather than crashing.** That single property produced three separate
"mysteries", each of which cost a debugging cycle:

* an apparently broken `select()` — it is fine when linked dynamically;
* a keepalive that never fired, because the timer was built on a `clock_gettime` that returned
  −1 and left the `timespec` as garbage. Symptom: an MQTT broker dropping the client at
  1.5 × keepalive — **91 s, reproducibly** — with the timing code looking correct;
* `time(NULL)` returning 0, so any wall-clock logic silently froze.

Dynamic is also **8× smaller**: 13,544 vs 107,928 bytes for the same agent. That matters when
persistence means putting the binary in `/bak`, a jffs2 partition with ~844 K free — 1.6 % of
the remaining space instead of 12.8 %.

⚠️ This is why the `Makefile` does not default to `-static`. It previously had no stated reason,
so the flag looked like a free robustness win. It is the opposite.

### 🔴 And even DYNAMIC, there is no sub-second clock in libc

Do not stop at "dynamic fixes the clock". **MEASURED with sentinels pre-loaded into the structs,
so the OUTPUT could be inspected rather than the return code:**

```
clock_gettime(CLOCK_MONOTONIC) -> rc=0, tv_sec SET, tv_nsec UNTOUCHED   (sentinel survived)
gettimeofday()                 -> rc=0, tv_sec SET, tv_usec UNTOUCHED   (sentinel survived)
```

Both **report success and populate only whole seconds.** Any code computing
`sec*1000 + nsec/1000000` is therefore adding uninitialised stack memory as its sub-second term.

🔑 **For sub-second monotonic timing on these cameras, read `/proc/uptime`.** It is monotonic,
actually populated, and has 10 ms resolution (measured advancing `4068.02 → .19 → .36`). One
small file read per sample.

⚠️ **The rule this is an instance of:** a success return is not evidence that the output was
filled in. That is the same rule as the firmware's HTTP `200` meaning *parsed*, not *honoured* —
here it appears one layer down, at the syscall boundary. Check the output, not the status.
(I had `rc=0 sec=3206 nsec=-1` on screen for an hour, where `-1` was my own sentinel, and read
it as "works".)

## ⚠️ `which` LIES on these cameras — use `busybox --list`

`which nc` prints `/usr/bin/nc`. That path is a **symlink to busybox**, and `nc` is not a
compiled-in applet, so it fails at runtime with `applet not found`. **Dozens of `/usr/bin`
entries dangle the same way**, including `basename`, `bc`, `bzcat`, `chrt`, `cksum`, `cmp`,
`crontab`, `cut`, `diff`, `dirname`, `dos2unix`.

🔑 One property, many surprises: `stat`, `wc`, `cut`, `pidof`, `timeout`, `diff`, `setsid`,
`nohup`, `dirname` and `basename` were each discovered missing separately, over hours, because
`which` reports success for every one of them. **A dangling symlink and a working binary are
indistinguishable to `which`.** Check the applet list, and check remote commands against it
rather than against POSIX habit — these failures print to stderr while the surrounding command
limps on, so the visible symptom lands wherever the empty string does.

There is also **no usable TCP client at all**: no `curl`, no `wget`, no `nc`, no
`mosquitto_pub`. `httpclt` speaks HTTP only. Anything that needs a socket has to be compiled.

## Toolchain

Bootlin `armv7-eabihf--uclibc--stable-2025.08-1`, gcc **14.3.0**, triple
`arm-buildroot-linux-uclibcgnueabihf`, installed at `~/toolchains/`.

🔴 **A glibc toolchain (`arm-linux-gnueabihf`) will not work.** It produces binaries with the
wrong interpreter path and the wrong libc, and the camera rejects them at exec time with a
message that reads like a *missing file*. That is easy to misdiagnose as a bad transfer, so the
`Makefile` asserts the interpreter on every build rather than leaving it to be discovered on a
device with no `strace` and no `od`.

## Build

```sh
make                      # builds every src/*.c, ABI-checked
make static               # if you cannot verify the target's libc
make card CARD=/media/jp/ICAMDBG
```

The ABI check is not ceremony: **a binary that compiles is not a binary that runs**, and the
three properties checked (interpreter, CPU arch, float ABI) are exactly the three that fail
silently at exec rather than loudly at link.

## Getting code onto a camera — this is the hard part

🔴 **BusyBox on these units is compiled with almost nothing.** Measured on 57.x:

```
MISS  base64  uudecode  xxd  od  printf  wget  tftp  nc  curl
HAVE  dd  awk  sed  ash  sh
```

⚠️ **`command -v` and `which` LIE** — they report applets that are not compiled in. Test by
*running*, never by asking.

**So there is no network fetch and no binary decoder on the device.** A base64 blob transfers
over the telnet pty intact (verified: 7064 bytes, uncorrupted) and then **there is nothing to
decode it with.**

### ✅ SUPERSEDED — SSH is now the transport (2026-08-07)

The paragraph above was **true when written and its condition has since expired**: it described a
device with no shell daemon. Dropbear now runs on `:2222` on all five units, and it carries bytes
exactly:

```sh
cat build/icamagent | ssh -p 2222 -o PubkeyAcceptedKeyTypes=+ssh-rsa root@<cam> \
    'cat > /tmp/icamagent && chmod +x /tmp/icamagent'
```

**[M]** 187 728 bytes, md5 `0cff…023a` identical on both ends. Turnaround is seconds instead of a
physical card swap.

> ⚠️ **This is a superseded fact, not a retracted one** — the distinction this repo already draws
> between *false* and *unproven*, one step further out. The old claim correctly described the old
> state, so do not delete it: someone re-flashing a unit lands back in exactly that world, and the
> card route is what gets them out.

**The card is still required for one thing SSH cannot do: surviving a reboot.** `/tmp` is tmpfs,
so an SSH-pushed binary is gone on power-cycle. Persistence still comes from the card hook.

🔴 **Two BusyBox applets that are missing here and bite during deployment** — both discovered by
running them, which is the only reliable test:

| missing | consequence |
|---|---|
| `setsid` | the obvious detach idiom fails, **killing the agent you just replaced**. ❌ **And the old advice here — "use `nohup`, which IS present" — is RETRACTED: see below.** |
| `cut` | `md5sum … \| cut -f1` silently yields an empty string, and an empty-vs-empty comparison **passes**. Compare the raw line, or `awk` it on the *sending* side. |

### The card route

```sh
make card CARD=/media/jp/ICAMDBG      # stages into <card>/bin/
# put the card in the camera, then on the camera:
cp /mnt/bin/probe /tmp/ && chmod +x /tmp/probe && /tmp/probe
```

🔴 **The card is VFAT and carries NO EXECUTE BIT.** Running straight from `/mnt` fails with
`Permission denied`, which reads as a broken build. **It must be copied off the card and
`chmod +x` there.** `/tmp` is tmpfs (~29 MB free) — no flash wear, gone on reboot, which is what
you want while iterating.

### 🔴 NEVER name anything `firmware.bin` — and note *when* it fires

A file with that name triggers a flash via `sdc_tool` — the one action that bricks rather than
inconveniences. **47.x has four trigger paths, 57.x has three, and on both platforms most are
NOT on the card.** Measured from `start.sh` on each family:

| path | when it fires |
|---|---|
| `/home/firmware.bin` | boot |
| `/mnt/firmware.bin` | boot (the only one older docs covered) |
| `/mnt/mmc01/0/firmware.bin` | boot, 47.x |
| 🔴 **`/tmp/firmware.bin`** | **57.x: the CRASH / SHUTDOWN path** — after `umount /p2pcam`, in a branch whose sibling reads *"Crashed ? dump log…"* |

🔴 **`/tmp` is the dangerous one and this page tells you to use `/tmp`.** Two reasons it is worse
than the others:

1. **`/tmp` is where everyone scratches a file.** `/home` at least looks like configuration.
2. **[I]** It fires **when `p2pcam` exits or the unit shuts down — not at boot.** So a file
   dropped there *arms* a flash that goes off later, at a moment nobody connects to the file they
   created. **A delayed brick is worse than an immediate one, because the causal link is
   invisible.**

**Guard the filename, not the location** — the path list is an accident of which `start.sh` lines
someone has read, and 57.x's third path was found only today. Name your builds anything else.
See [`../docs/root-access.md`](../docs/root-access.md).

## 🔴 Manual restart of the MQTT agent — the fallback, written down BEFORE it is needed

Reboot-persistence is deliberately **not** installed yet (see
`scripts/bak/custom_pre_init.sh`, staged and undeployed). Until it is, **the agent does
not survive a camera reboot OR a crash**, and recovery is this manual restart.

🔑 **This is written down while nobody needs it, on purpose.** The decision to defer
persistence rests on "recovery is just a one-line restart" — and a fallback that has never
been written down is not a fallback, it is a reconstruction performed under pressure by
whoever is available. That is the moment to be handed a landmine, not to find one.

```sh
# 1. Is it actually dead? `ps | grep`, never `pidof` — see the `which` LIES section.
#    The bracket stops the pattern matching its own grep.
ps | grep '[i]cam365_mqtt'

# 2. Restart it. Credentials are passed as ARGV, fetched in-session, and never written
#    to this repo or to the camera.
# 🔴 THE 5th ARGUMENT IS NOT OPTIONAL IN PRACTICE. It is the device LABEL, and HA
#    derives entity_ids from the device name it produces. Omit it here and .230 comes
#    back named "iCam365 <mac>" instead of "iCam365 .230". Nothing breaks in the
#    moment — HA fixes entity_id at registration and does not re-derive it on rename —
#    which is precisely why this is dangerous: the damage is deferred to whoever next
#    deletes and re-adds the device, at which point every id regenerates and the
#    fail-closed staleness automation alerts forever about sensor.icam365_230_uptime,
#    a sensor that no longer exists. For .230 the preserving label is the literal `.230`.
( /tmp/icam365_mqtt_agent <broker> <port> <user> <pass> <label> \
  </dev/null >>/tmp/icam365-agent.log 2>&1 & )

# 3. Verify by EFFECT, not by the absence of an error: the agent publishes `online`
#    retained to its status topic, so HA's entities come back available within seconds.
#    A silent process that never connected looks identical to a working one from here.
```

🔴 **RETRACTED 2026-08-10: `nohup` is NOT available on the 57.x unit.** This procedure
originally said to use it, on the strength of the table below — and the first time anyone
ran it, the agent did not start: `nohup: applet not found`. `busybox --list` confirms
**neither `nohup` nor `setsid`** is compiled in; only `start-stop-daemon`. The subshell form
above is **measured working** (agent started, MAC read, broker connected).

🔑 **So writing the fallback down was necessary and not sufficient — a procedure that has
never been RUN is not a fallback either.** It was written an hour before it was needed,
carefully, citing this page's own traps, and it was still wrong.

🔴 **And this page already said so, 75 lines earlier.** The `which` LIES section lists
`nohup` by name among the applets "discovered missing separately, over hours" — while the
troubleshooting table below said `nohup` "IS present". **The document held the fact and its
contradiction at once, and the line that got acted on was the wrong one**, because it sat
where someone reaches when they are about to do something rather than where the claim was
justified.

⚠️ So the rule is not only "check `busybox --list`" — it is **check it at the point of
action**, because a correct statement 75 lines away does not protect the person following
the recipe. That same missing-applet list also names `pidof`, which is why the boot hook
(`scripts/bak/custom_pre_init.sh`) refuses it in favour of `ps | grep`.

⚠️ **Three traps, each already documented elsewhere on this page and each fatal here:**

| trap | consequence |
|---|---|
| **`nohup` AND `setsid` are both absent** | ❌ this page used to say `nohup` "IS present". `busybox --list` on the 57.x unit shows **neither**. `nohup` fails at runtime with `applet not found` — the dangling-symlink pattern this page documents two sections up. Detach with the subshell form above, or `start-stop-daemon`, which IS compiled in. |
| **`/tmp` is tmpfs** | after a reboot the binary is GONE, not merely stopped. Step 2 fails with "not found" and reads like a path error. Re-push the binary first. |
| **the clips are gone too** | `/tmp/ha-tts/ack_full.wav`, `ack.wav` and `nope.wav` vanish with the same reboot. The tap still works and the local beep silently does not, which reads to the person standing there as a **dead button**. |

🔑 So after a **reboot** the recovery is **four** artefacts, not one — binary, `ack_full.wav`,
`ack.wav`, `nope.wav`. After a **crash**, only step 2 is needed, because tmpfs still holds them.

⚠️ **CORRECTED 2026-08-11: this said THREE, and the boot hook staged three.** The missing one
was `ack_full.wav`, which is not a clip the agent plays — it is the **source** the agent
rescales `ack.wav` from at the retained chime percentage. Restore the two outputs without the
source and `chime_apply()` fopen()s a missing file, returns −1 and skips the retained publish:
the chime slider goes blank and the level is lost. That exact bug was diagnosed once already
and "fixed" by staging the asset into `/tmp` — which a reboot wipes, so it was scheduled to
return on every power cut. **A derived file and its source are not interchangeable just
because both live in the same directory.**

🔑 **Prefer `scripts/deploy-agent.sh`** over doing this by hand — it recovers the running
agent's argv (so no credential is fetched or typed), refuses to rename a live device, refuses
to guess when two agents are running, and refreshes the persistent store so the next reboot
brings back the binary you just deployed rather than the previous one.

## What's here

| | |
|---|---|
| `src/hello.c` | smallest possible round-trip test |
| `src/probe.c` | reports kernel, RAM, page size, CPU count, uid **from the kernel and libc directly** — because the shell misreports itself |

## Linking against vendor libraries

The 57.x rootfs carries `libuClibc-1.0.38.so`, `libstdc++.so.6.0.28`, `libgcc_s.so.1`,
`libatomic.so.1`, `libnl.so.1.1.4`. The vendor application and its `libPPCS_API.so` live in a
**nested squashfs** (`/bak/p2pcam.sqfs` on 57.x). Extract it before trying to link or inspect
symbols; it is not on the root filesystem.

⚠️ **`/` is a read-only squashfs.** Persistent changes go in `/home` (JFFS2). The boot hook
chain is `custom_init.sh` → `start.sh`, both vendor shell scripts — there is no systemd, no
sysvinit and no package manager.
