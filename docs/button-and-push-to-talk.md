# The reset button as an input, and push-to-talk (57.x)

Companion to [audio-media.md](audio-media.md), which covers the speaker, the microphone and
`:8001/playaudio`. **This page is the *input* half** — reading a physical button on the camera and
turning it into a voice interaction.

> ## 🔴 STATUS: DESIGN IN PROGRESS. Most of this page is TBD **on purpose.**
>
> The button *detection* is measured. **The safety question underneath it is not**, and the
> architecture above it is not built. **Nothing here should be treated as a working recipe yet.**

**[M]** measured · **[S]** read from the vendor binary/board config · **[I]** inferred.

> ## 🔴 PLATFORM SCOPE: Augentix 57.x, board **HC1703L**.
> GPIO assignments come from **`/bak/hardinfo.bin`**, which is per-board. **Every pin number on this
> page is a property of that file, not of "the camera"** — read it on the unit in front of you
> before relying on any of them.

---

## ✅ Detection — reading the button

The reset button is **GPIO 6**, readable from userspace: **[M]**

```sh
gio -g 6      # 1 = up (released) · 0 = pressed      — active-low
```

✅ **Independently corroborated** by the board's own hardware description on an archived unit: **[S]**

```xml
<GPIO>
  <BoardReset>6_0x00000000_0_0</BoardReset>
  ...
</GPIO>
```

Two sources, two units, same pin. **That is the strongest evidence class this repo has** — and it is
worth noting *what* it corroborates, which is not only "the button is on 6" but **"the firmware is
told the button is on 6."** See the safety section immediately below.

### Other pins on the same board, for context **[S]**

| Function | GPIO | Note |
|---|---|---|
| `BoardReset` | **6** | the reset button — 🔴 see the hazard below |
| **`CallKey`** | **17** | 🔑 a *call button* concept — shares the pin with `SmokeAlarm` |
| `SpeakerCtrl` | 64 | amp enable — **[I]** likely part of `playaudio`'s ~2.4 s startup overhead |
| `WhiteLight` / `ALarmLight` | 12 / 10 | |
| `IrCtrl` / `IrCut1B` / `IrCut2B` | 77 / 80 / 79 | |
| `BlueLed` / `RedLed` | **−1** | 🔑 *not present on this board* — which is why [`redled` resolves to nothing](vendor-api.md) |

---

## 🔴 THE OPEN SAFETY QUESTION — read this before designing anything that HOLDS the button

**The working premise for this project has been "no firmware polls the reset button, so a runtime
press is harmless."** ⚠️ **That premise is NOT established, and the firmware contains evidence
against it.**

### What is actually measured

| | |
|---|---|
| ✅ **[M]** | **Three short presses produced no reboot and no factory reset.** |
| 🔴 **[S]** | `p2pcam` **parses the reset pin** — `parseHardWareCap`, logging `GPIO: RedLed[%d], BlueLed[%d], BoardReset[%d] ptzSupport[%d]...` |
| 🔴 **[S]** | `p2pcam` contains **`Reset Button Pressed %d!`** — sitting in the **`statusCtrl`** string group, immediately beside `wifi mode Button Pressed %d!`, `BatteryDetect`, `BatterystatusCtrl`, `lightmodechange`, `setLaserLight` and the `/dev/gio` initialisation |
| **[I]** | That grouping is **the shape of a periodic runtime poller**, not a boot-time check |
| **[?]** | **The press duration that arms a factory reset — if any — is UNKNOWN.** No threshold appears as a string; it would be a numeric constant |

*(A second reference, `isResetButtonPressed = %d`, sits in the CGI-handler region beside
`cmd_test_iperf_handler` — **[I]** the `testreset` endpoint from the [dispatch
table](vendor-api.md). That one is a **reader**, not the poller.)*

### 🔑 Why "three presses, no reset" does not clear a push-to-talk design

**Push-to-talk means HOLDING the button.** The test that was run measured **short taps**. A `%d` in
`Reset Button Pressed %d!` is exactly what a **duration or press-count** looks like — and a
multi-second hold is how essentially every device in this class arms a factory reset.

> 🔴 **So the one gesture the architecture depends on is the one gesture nobody has tested — and it
> is the gesture a long-press reset detector exists specifically to catch.**
>
> This is [`method.md`](method.md)'s central genre: **a check that passes while measuring the wrong
> thing.** The taps really did prove something — *taps are safe*. They say nothing about a hold, and
> the difference between them is the entire design.

⚠️ **This is not a claim that a hold WILL reset the camera.** It is a claim that **nobody has
checked**, and the check that was run does not cover it. **The direction of the error is what
matters:** the cost of testing is one deliberate experiment on a lab unit; the cost of being wrong
is [a factory reset that loses the WiFi config](provisioning.md), which on these cameras means a
physical visit — and this project has already lost a camera.

### What would close it

1. **On a unit you can afford to re-provision**, with the WiFi config backed up: hold the button for
   increasing durations (2 s, 5 s, 10 s, 20 s) and watch for a reboot, an AP-mode fallback, or a
   `/home` config wipe. **Never on `icam365-01`.**
2. Or resolve it statically — disassemble `statusCtrl` around the `Reset Button Pressed` reference
   and read the threshold.

**Until one of those lands, prefer a design that never holds the line** — see below.

---

## 🟡 Design — TBD, pending Lucid's design and Morpheus's build

> **Nothing in this section is built or measured yet.** It is recorded so the shape is visible and
> the open questions are explicit; **every specific here is provisional.**

### Candidate architecture

```
 button (GPIO)  →  on-camera watcher (poll)  →  HA webhook
                                              →  assist pipeline
                                              →  mic (RTSP /0/av1 audio track)  →  STT
                                              →  LLM
                                              →  TTS  →  WAV (G.711 A-law 8 kHz mono)
                                              →  staged to /tmp over SSH
                                              →  :8001/playaudio  →  speaker
```

Everything from *mic* rightwards is **already measured** and documented in
[audio-media.md](audio-media.md) — the microphone track, the required WAV format, the SSH staging
path, the `playaudio` CGI, and the `Gain(Out)` volume control. **The new and unproven parts are the
button, the watcher and the webhook.**

### Open questions — all TBD

| # | Question | Status |
|---|---|---|
| 1 | 🔴 **Does a multi-second HOLD on GPIO 6 arm a factory reset?** | **[?]** — blocks the whole design |
| 2 | Is **`CallKey` (GPIO 17)** readable, and is anything physically wired to it? | **[?]** — `gio -g 17` is free to try and would be a purpose-built input |
| 3 | Watcher: poll interval, debounce, and what it costs on a 64 MB device | **[?]** |
| 4 | Watcher: how it survives reboot — 🔴 **`/tmp` is a tmpfs and the boot-hook surface is [installed, not stock](audio-media.md)** | **[?]** |
| 5 | Webhook transport, auth, and behaviour when HA is unreachable | **[?]** |
| 6 | Whether recording starts on press or on release, and how the end of speech is detected | **[?]** |
| 7 | Interaction with `playaudio` **blocking** — the camera cannot listen and talk simultaneously through one owner of the ALSA devices | **[?]** |

### 🔑 A design constraint that is already known

**Prefer a tap protocol over a hold**, whichever pin is used — e.g. *tap to start, tap to stop*, or
*tap to record N seconds*. **[I]**

It preserves push-to-talk semantics, and it means the watcher **never holds the line low for the
duration a reset detector might be counting.** It costs nothing to design this way from the start
and it is expensive to retrofit after a camera has been reset in the field. ⚠️ Note the watcher
cannot protect against this by itself: **if the firmware is also polling that pin, a long hold is a
long hold regardless of who else is reading it.**

---

## See also

* [audio-media.md](audio-media.md) — the speaker, the mic, `playaudio`, volume, and the staging transport
* [vendor-api.md](vendor-api.md) — the `:8001` dispatch table, including `testreset`
* [root-access.md](root-access.md) — how shell access is obtained, and what is installed vs stock
* [provisioning.md](provisioning.md) — what a factory reset actually costs on these cameras
