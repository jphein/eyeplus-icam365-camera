# The vendor API on port 8001, and the other ports

> ## 🔴 PLATFORM SCOPE: this page is **Augentix 57.x only**. [M]
>
> Everything below was measured on 57.x units. **It does not hold on xmedia 47.x**, and the
> difference is not cosmetic:
>
> | | 57.x (Augentix) | 47.x (xmedia, e.g. `.224`) |
> |---|---|---|
> | `:8001/snapshot` | ✅ 200, JPEG | 🔴 **HTTP 501 — deliberately unimplemented** |
> | `/onvif/snapshot` | (unused) | ❌ HTTP 500, 0 bytes |
> | RTSP paths | `/0/av0`, `/0/av1` | **`/H264`, `/H264/sub`** |
> | Main stream | 1080p | **720p** — and ONVIF's resolution is *correct* here |
>
> 🔑 **The 501-vs-404 distinction is what makes this a finding rather than a failed search.**
> `:8001` answers **404** for unknown paths and **501** for `/snapshot` — so the endpoint is
> *recognised by the dispatcher and deliberately not implemented*, not a path someone failed to
> guess. **Only that difference justifies changing a design**; "we couldn't find it" never does.
>
> **Both halves of the control are now measured, on both platforms:**
>
> | | |
> |---|---|
> | **47.x** (`lucid-camprobe`, `.224`) | `/snapshot` → **501**; `/image` and `/cover.jpg` → **404**. Three attempts each, deterministic. **So 47.x does *not* answer 501 to everything — it reserves it.** **[M]** |
> | **57.x** (`nebula-shellhunt`, `.223`) | 8 paths probed; unknown paths → **404 uniformly**; 🔴 **no 501 anywhere on 57.x.** **[M]** |
>
> ✅ **So the platforms use different conventions for the same absence, and 501 is not either one's
> "unknown path" answer.** **[I]** the 47.x server knows about `/snapshot` and declines it.
>
> 🔑 **This is the same distinction this repo already established one layer up** — ONVIF's
> `500 + ter:ActionNotSupported` (*dispatched and declined*) versus a bare `400` (*unknown to the
> dispatcher*) — **reappearing in plain HTTP.** A declined handler is a much better prospect than an
> absent one: ✅ **[I] it may be re-enableable with root on a 47.x unit**, where an absent handler
> could not be.
>
> ⚠️ **The caveat that made this solid is worth keeping visible.** The upgrade was offered
> conditionally — *"it rests on 47.x using 404 for genuinely unknown paths; one probe of a nonsense
> path settles it."* **That control already existed**, in the other agent's original measurement,
> unseen by the person who asked for it. **Two agents each held one half and neither could see the
> other's.**
>
> ⚠️ **Consequence for live view, and it breaks the standard pattern:** the JPEG-tile strategy
> exists *because* JPEG needs no H.265 decoder. **47.x has no JPEG source at all**, so it needs a
> transcode (go2rtc/Frigate) or no picture entity. See
> [home-assistant.md](home-assistant.md).

`Server: TAS-Tech IPCam`. Plain HTTP/1.1, **no authentication on anything**. `GET /` returns 404.

## The API is at least three endpoints, and the binary names 42

> ### ✅ RETRACTED 2026-08-09: "the whole API is two endpoints"
>
> This section read **"4826 paths were fuzzed … Exactly two exist. [M]"** and concluded that **no
> AI, detection, motion, event, configuration or authentication endpoint exists on `:8001`.**
>
> 🔴 **The conclusion is withdrawn. A third endpoint — [`/playaudio`](audio-media.md) — is
> measured**, and `p2pcam`'s dispatch string table names **42 candidate tokens** including
> `reloadcfg`, `flip`, `alert_light`, `sdformat`, `ptzposition` and `battery_info`.
>
> **The measurement was sound; the generalisation was not.** 4826 paths really did return 404 —
> that is a fact about *the wordlist*. `playaudio`, `buleled`, `ircut_only` and `testdualsensor`
> are not dictionary words and no wordlist was going to contain them. **The `[M]` label was the
> worse error**: it attached a measurement's authority to an inference drawn far past it.
>
> 🔑 **And the endpoint list was on the device the whole time** — in `/bak/auto_test.sh`, the
> factory burn-in script, and in `p2pcam`'s own `.rodata`. **When you already hold the firmware,
> enumerate from the binary, not from SecLists.** 4826 guesses lost to one `cat`.

### Confirmed working — three

| Endpoint | Method | Result |
|---|---|---|
| **`/snapshot`** | GET | **200, `image/jpeg`, [9.8–56.8 KB scene-dependent](#️-frame-size-is-a-distribution-not-a-number), 640×360 baseline JPEG.** No auth. **57.x only — 🔴 `501` on 47.x.** [M] |
| **`/ptzctrl?act=<0–11>`** | GET | **200, body `OK`.** No auth. Both cameras. [Direction map unknown](ptz.md#the-vendor-ptz-endpoint--direction-map-unknown). [M] |
| **`/playaudio?file=<path>`** | GET | **200, body `OK`**, blocks ~clip length, **plays a WAV out of the camera's speaker.** No auth. 🔑 **The only speaker path that exists** — see [audio-media.md](audio-media.md). [M] |

### 🟡 Named in the binary, NOT verified — 39 more

Read from the contiguous dispatch string region in `p2pcam` (`/bak/p2pcam.sqfs`), 57.x. **[S]**

```
view          cfgwnic       iwlist        get_sdc_status  ptzctrl*      fisheye_org
veattr        reloadcfg     rstsys        whitelight      ircut         wexit
4gstatus      wifitype      flip          alert_light     alarm         lensdc
battery_info  cmei          sdformat      startageing     adc           ircut_only
irctrl        testhard      testiperf     testreset       testredled    testblueled
stopharding   humiture      ptzposition   tool2voicecfg   getfilemd5    runipc
getptztype    playaudio*    redinfra      buleled         testdualsensor
                                                          snapshot*
```

`*` = confirmed working. Parameter names seen adjacent: `para`, `name`, `mode`, `file`,
`filepath`, `ssid`, `enable`, `authmode`, `encryptype`.

> ### 🔴 Do not treat this list as an API. It is a list of leads.
>
> **`/bak/auto_test.sh` calls `cgi_cmd 'redled?mode=on'` — and `redled` does not exist as a string
> anywhere in `p2pcam`** (exact-match grep, zero hits, while `buleled`, `redinfra`, `testredled`
> and `testblueled` all hit). **[S]** So **the vendor's own factory script calls at least one
> endpoint the firmware does not implement.**
>
> Nor is table membership proof: `view`, `flip`, `alarm` and `adc` are generic enough to belong to
> some other table entirely, and the region demonstrably interleaves parameter names with paths.
>
> **Each one needs what `playaudio` got — present in the binary, *and* confirmed by effect.** On
> this firmware a `200` means parsed, not honoured; here, a name means *present in a string table*,
> not routed.

⚠️ **Several are interesting well beyond audio and none are probed.** `reloadcfg` bears on whether
`/bak/hwcfg.ini` edits need a reboot; `flip` on whether the [native image
flip](imaging-controls.md) can be set without a flash write; `ptzposition` on the
[absolute-position question](ptz.md). 🔴 **Probe on `icam365-02` only** — several of these names
(`sdformat`, `rstsys`, `startageing`, `wexit`) are plainly destructive.

## `/snapshot` is the most useful thing on these cameras

```bash
curl -o frame.jpg http://192.168.1.21:8001/snapshot
```

**Measured cost: ~32–90 ms per frame.** [M] Cheap enough to poll at 1–2 fps.

### ⚠️ Frame size is a **distribution**, not a number

This page previously gave the size **twice and inconsistently** — `~25 KB` in the table above and
`~9.8 KB` here — and both were labelled measured, because **both were measured.** They are samples
of a scene-dependent quantity, and quoting either as *the* size is the defect. Independent
measurements to date, all **[M]**:

| sample | source |
|---|---|
| **9.8 KB** | the low end, and the figure that propagated furthest |
| ~25 KB | this page's table |
| ~28.7 KB | 6 frames, `.23`, 2026-08-07 |
| 33,546 B | HA VM, `.23`, 2026-08-07 |
| 41 KB | [provisioning.md](provisioning.md) |
| **56.8 KB** | the high end |

**README.md already carried the correct statement** — *"9.8 KB – 56.8 KB, scene-dependent. **Do
not budget bandwidth from one sample**"* — and every page that quoted a single figure was
contradicting a warning this repo had already written down.

> 🔑 **The instructive part is how the wrong shape survived.** Nobody measured badly. A single
> sample got written as a scalar, was copied into other pages, and each copy read as corroboration
> of the others. When the discrepancy finally surfaced, the natural move was to **pick a winner** —
> and that would have replaced two honest samples with one confident wrong constant.
>
> **A range that disagrees with itself is not two claims to arbitrate between; it is evidence the
> quantity is not a scalar.** Before reconciling two measurements, check whether the thing being
> measured is allowed to vary.

⚠️ A 3× error here changes the arithmetic for anyone costing a poll interval. **Budget from the
top of the range**, not the middle and never the bottom.

It matters more than a snapshot endpoint normally would, because it **sidesteps the HEVC
problem entirely**. These cameras emit H.265 only, which Chrome and Firefox on Linux cannot
decode, and transcoding costs about a core per viewer. A JPEG needs **no decoder and no
transcode** — so a dashboard tile fed from `/snapshot` works in any browser at essentially zero
CPU. See [home-assistant.md](home-assistant.md#live-view-in-a-linux-browser).

> **This corrects an earlier note** which recorded "no snapshot server" for these cameras. There
> is one, on both units.

## Port map

Measured on both cameras. A full 65535-port TCP sweep of one camera came back clean (65529
closed/reset, no ambiguous bucket); the other was confirmed by targeted probes. [M]

| Port | Service | Notes |
|---|---|---|
| 80 | `Ginatex-HTTPServer` | [ONVIF](onvif.md) + a dead [ISAPI-shaped surface](onvif.md#the-isapi-surface-on-port-80-is-a-dead-end) |
| 554 | `TAS-Tech Streaming Server V100R001` | RTSP, no auth |
| 3576 | ? | Open on **at least two** units. Silent to everything. Purpose unknown |
| 6670 | vendor binary protocol | see below |
| 8001 | `TAS-Tech IPCam` | the endpoints above — ⚠️ **not two**, [retracted 2026-08-09](#-retracted-2026-08-09-the-whole-api-is-two-endpoints) |
| 20202 | HTTP | [`/setwifi` provisioning](provisioning.md) — **stays open after pairing** |

⚠️ **This used to read "identical surface except 3576, which only one has. Unexplained. [M]"**
— retracted. `3576` is open on **at least two** units [M], and **which unit the original note
meant is unrecoverable**, because the informal "cam #N" numbering is documented as inconsistent
across sessions. **The `[M]` was the worse error**: it presented an unrecoverable attribution as a
measurement.

> **An earlier note recorded "ports 80, 554, 8001" for one camera.** That is incomplete — it
> omits **6670** and **20202**.

## ⚠️ nmap is unreliable against these cameras

**Learned the hard way, twice.** [M]

* A `-p-` sweep of one camera returned "45226 filtered (no-response)" and reported only 6670 and
  20202 — **missing ports 80 and 554 that were actively in use minutes earlier**.
* An earlier full sweep in AP mode **missed port 20202 entirely** (retransmission cap).

These are WiFi-attached devices with a small network stack, and they drop probes under load.

**Always re-probe named ports directly and confirm by connecting. Never trust the "filtered"
bucket on this hardware** — and never conclude a port is closed from a sweep alone.

## Port 6670 — partially reverse-engineered

> ### 🔴 `:6670` IS AN UNAUTHENTICATED DEBUG CONSOLE. The sweep below was wrong.
>
> **Measured 2026-08-06. The endianness retraction that briefly sat here is LIFTED** — big-endian
> was right all along, confirmed by five matching echoes (ids 1, 300, 814, 4096, 32800); LE-framed
> probes get a TCP reset. The real defect was simpler and worse:
>
> | packet | result |
> |---|---|
> | `00000008 00000001` — header only | **TCP RST, no reply** |
> | `0000000c 00000001 00000000` — **+4 payload bytes** | ✅ `unknown comd 1.` |
>
> **A message with no payload is answered with a reset.** The original sweep sent header-only
> frames, got RST for every id, and concluded the whole range was invalid.
>
> ### ❌ RETRACTED: "command ids 0–599 were swept and none is valid"
>
> **False. [M]** `id=2` dumps the **task table**, `id=3` dumps **semaphores with live kernel
> addresses**, `id=5` is **`redirectionOutput`**. Ids **6–14** return an empty reply with a clean
> EOF — a *third* response class, meaning recognised-but-needs-arguments. All of these sit inside
> the range recorded as swept.
>
> 🔴 **This is a diagnostic surface, not a data leak, and it outranks the credential disclosure in
> kind** — see [security.md](security.md). No authentication on any of it.
>
> **The task table is the most informative thing found on these cameras:**
>
> ```
> twd  tReboot  tNetIfDeamon  ctp  sddetectTask  tStatusCtrl
> tIcrCtrlThread  tMotDet  tSpeaker  tCmdServer
> thttp_thread  tONVIF_Initiate  tDhcp          (all pid=298)
> ```
>
> | thread | what it settles |
> |---|---|
> | **`tIcrCtrlThread`** | ICR = IR-Cut Removable. **IR-cut control exists and is driven internally.** The correct wording is *"the mechanism exists and is unreachable"*, never *"it does not exist"*. |
> | **`tSpeaker`** | A speaker thread runs. Corroborates the [physical inspection](../README.md#hardware-confirmed-by-looking-at-it). |
> | **`sddetectTask`** | SD support is in the firmware, despite ONVIF storage ops being unsupported. |
> | **`tReboot`** | A reboot task exists although ONVIF `SystemReboot` is a measured no-op — a **wiring gap in the ONVIF handler**, not an absent capability. |
> | **`twd`** | A watchdog, supporting the crash-plus-watchdog reading of the `:8001` overload incident. |
>
> ### ❌ RETRACTED within the hour: "this looks like VxWorks"
>
> The `tXxx` naming and `redirectionOutput` read as VxWorks idiom, and that was written here as an
> **[I]** with a warning that it would invalidate any Linux-shaped rooting plan. **Adjudicated
> and reversed the same afternoon — the evidence says Linux, and the headline argument was
> backwards:**
>
> * 🔑 **"All 14 threads share `pid=298`" is *Linux* semantics, not VxWorks.** Every thread of a
>   POSIX process shares the TGID, which is what `getpid()` returns — so a multithreaded Linux app
>   looks exactly like this. **Classic VxWorks has no PID concept at all**, only task IDs. The
>   observation offered as proof of VxWorks is proof of the opposite.
> * **All 14 names are ≤15 characters, the longest exactly 15** (`tONVIF_Initiate`) — precisely the
>   `pthread_setname_np()` limit of 16 bytes including NUL. VxWorks imposes no such bound.
> * The dump also carries `taskid=3869112` — the shape of a **`pthread_t`**, not a task index.
> * ONVIF reports interfaces as **`wlan0`/`eth0`** (cfg80211 naming); VxWorks uses `gei0`/`fei0`.
>   Weak on its own, being a self-report, but it points the same way.
>
> **The `tXxx` names are a developer's habit, not an API's requirement** — and the names say so
> themselves: `tNetIfDeamon` is *misspelled*, and `thttp_thread` carries both a `t` prefix and a
> `_thread` suffix. An OS convention would not be inconsistent with itself.
>
> ⚠️ **Still open, and stated rather than buried:** nobody has checked externally whether any
> VxWorks camera family presents `Ginatex-HTTPServer`/`TAS-Tech`. This rests on in-repo
> measurement plus reasoning, with no external corroboration.
>
> **Worth keeping as a method case.** A single striking observation (`tXxx`, one pid) produced a
> confident cross-cutting inference that was about to redirect a physical experiment — and it
> inverted on inspection. **The tell was that nobody had checked what the observation implied
> under the *other* hypothesis**, only that it fit the first one.
>
> ### The lesson that cost four months
>
> The original note said the id was *"checked against three different payloads"* — and **recorded
> no values.** A later attempt to re-adjudicate the framing from the record found the conclusion
> preserved and the evidence discarded, so the question could not be settled without going back to
> the hardware. **Three numbers would have cost nine characters.** Where a claim rests on a
> comparison, write down what was compared.

### 🔑 The header is **12 bytes**, not 8 — measured

The framing recorded below is incomplete. Measured against `id=1`, which has a *known* reply, so a
well-formed message is positively identifiable rather than inferred from silence: **[M]**

| payload bytes | `total_len` | result |
|---|---|---|
| 0, 1, 2, 3 | 8–11 | **TCP RST** |
| **4, 5, 6** | **12–14** | ✅ `unknown comd 1.` |

**A hard cutoff at exactly four.** So:

```
[4B BE total_len][4B BE command id][4B BE arg0][... optional further payload]
total_len >= 12
```

**[I]** `arg0` is a mandatory third header field, not "payload". That explains the original failed
sweep more cleanly than *"a payload is required"* did: **an 8-byte frame is not a short message, it
is an incomplete one.**

### ❌ RETRACTED: "ids 6–14 are recognised commands that need real arguments"

**Enumerated and refuted. [M]** Ten payload shapes on `id=6` — 1/4/8 NUL bytes, BE int, LE int,
`?`, `help`, `-h`, `usage`, `0xFFFFFFFF` — plus three shapes across ids 7–14. **Every one returned
an empty reply with a clean EOF. Not one error string, not one usage line.** Interleaved `id=1`
controls returned `unknown comd 1.` before, between and after, so this is **real silence from a
live socket**, not a dead connection.

**An argument-hungry command that never complains under ten inputs, including three help tokens, is
not the simplest explanation.** Retracted to unproven.

> 🔑 **The better hypothesis, and it is evidence-backed rather than a guess: their output goes to
> the debug console, not to the socket.**
>
> * **The recognised set is sparse, not a range** — `0, 1, 4` → `unknown comd`; `2, 3, 5, 6…14` →
>   recognised. **A bounds check cannot produce holes at 0, 1 and 4**, so those nine have genuine
>   per-id handler entries. [M]
> * Writing to the socket is clearly possible — `id=2` and `id=3` do it at length. [M]
> * **`id=5` is literally `redirectionOutput`.**
>
> A console whose commands print to serial, plus one command to redirect that output, is an
> entirely ordinary design. **So `redirectionOutput` is most likely the enabler for the other nine
> rather than one more command beside them.**
>
> ⚠️ `redirectionOutput` returns `-3` for `arg0 = 0` — **[I]** an *invalid target value* rather than
> a missing argument, i.e. the call was well-formed and the value rejected. Not yet actuated.

Framing was recorded as:

```
[4-byte big-endian total length][4-byte big-endian command id][payload]
```

It replies `unknown comd <id>` for ids it does not recognise, which confirmed the id is literally
the first 4 payload bytes read as a big-endian integer — checked against three different
payloads.

❌ **This paragraph is retracted — see the box above.** It used to read *"command ids 0–599 were
swept and none is valid, so the real ids are large or magic."* The ids were fine; the probe was
sending header-only frames, which this server answers with a TCP reset. Ids 2, 3 and 5 are live
and 6–14 are recognised. **Retained rather than deleted, because the reasoning it produced —
"the real ids must be large or magic" — is a good example of a sound inference from a broken
measurement.**

This is the most likely home of the vendor's real feature set — see
[ai-and-events.md](ai-and-events.md), where the decompiled app shows IOCTRL command numbers in
the hundreds and tens of thousands. ⚠️ **Do not read that as support for "large or magic"** —
that inference is retracted above; ids 2, 3 and 5 are live and the app's table belongs to a
different daemon anyway.

## Port 3576 — no information

One camera only. Silent to connect-only, to HTTP, to length-prefixed framing, and to zero
payloads. Nothing learned.
