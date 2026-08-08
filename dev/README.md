# Building and running your own code on these cameras

**Status: the toolchain is verified ABI-exact. Running a binary on hardware is not yet
confirmed** — the transfer route is the SD card and the card has not yet been back in a camera
since staging. **[M]** on everything below except the final execution step, which is **[?]**.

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
| `setsid` | the obvious detach idiom fails, **killing the agent you just replaced**. Use `nohup`, which IS present. |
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
