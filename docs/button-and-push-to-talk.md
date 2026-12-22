# The reset button as an input, and push-to-talk (57.x)

Companion to [audio-media.md](audio-media.md), which covers the speaker, the microphone and
`:8001/playaudio`. **This page is the *input* half** — reading a physical button on the camera and
turning it into a voice interaction.

> ## ✅ STATUS: the chain WORKS end to end. **[M]**
>
> **Verified by effect 2026-08-10:** tap → beep → *"Yes?"* → speech → assistant → reply out of the
> camera speaker. **Half-duplex was a false worry** — `capture_survived_playback: true`, so the
> microphone is not lost across a playback.
>
> Remaining TBD items below are about **robustness**, not feasibility.
>
> ✅ **Decided 2026-08-10: the interaction is TAP-BASED, never a hold.** Tap to start; the assist
> pipeline's own silence detection ends the turn. **This was a decision, not a measurement** — see
> the safety section, which explains what it avoids and what it does not.
>
> The button *detection* is measured. **The pipeline above it is not built yet.**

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

> ### 🔑 A measurement limit worth internalising: **reading a GPIO cannot tell you a button exists**
>
> Both `BoardReset` (6) and `CallKey` (17) **idle HIGH**. So a read returns `1` in *both* of these
> cases, and they are indistinguishable: **[M]**
>
> | | reads `1` |
> |---|---|
> | a button is wired, and is not being pressed | ✅ |
> | **nothing is wired at all, and the line floats high** | ✅ |
>
> 🔴 **Only a press discriminates.** No amount of polling an idle pin will ever tell you whether
> there is a button on the other end of it — the two hypotheses predict identical observations, so
> the measurement has no power to separate them.
>
> ⚠️ **And the corollary that catches people:** *"I watched the pin and nothing happened"* is
> therefore **not** evidence that the button is absent. It is equally consistent with *nobody
> pressed it*. A discovery run that observes no transition has **not** produced a negative result —
> it has produced **no result**. Record it that way. (This is the same shape as the absence claims
> elsewhere in this repo: the evidence is *"I looked and didn't see it"*, which describes the
> observation, not the device.)

### Other pins on the same board, for context **[S]**

| Function | GPIO | Note |
|---|---|---|
| `BoardReset` | **6** | the reset button — 🔴 see the hazard below |
| **`CallKey`** | **17** | 🔑 a *call button* concept — shares the pin with `SmokeAlarm`. Reads fine (idle `1`), and `one_key_call.wav` is compiled into the live unit's own binary |
| `SpeakerCtrl` | 64 | amp enable — **[I]** likely part of `playaudio`'s ~2.4 s startup overhead |
| `WhiteLight` / `ALarmLight` | 12 / 10 | |
| `IrCtrl` / `IrCut1B` / `IrCut2B` | 77 / 80 / 79 | |
| `BlueLed` / `RedLed` | **−1** | 🔑 *not present on this board* — which is why [`redled` resolves to nothing](vendor-api.md) |

---

## ✅ THE SAFETY QUESTION — RESOLVED BY DESIGN, not by measurement

> ### Read this distinction before changing anything about how the button is used
>
> | | |
> |---|---|
> | ✅ **[M]** | **Short taps are safe.** Three presses, no reboot, no reset |
> | 🔴 **[S]** | **`p2pcam` appears to poll `BoardReset` at runtime** — evidence below |
> | ⚠️ **[I]** | **A HOLD may arm a factory reset.** Plausible, unproven |
> | 🔵 **decision** | **Untested by deliberate choice.** The design uses **taps only**, so the watcher never produces a hold |
>
> 🔑 **The hazard is avoided, not disproven.** Nothing here shows a hold is safe; the design simply
> never performs one. **Any change that reintroduces a hold reintroduces the full, unmeasured
> risk** — and the evidence below is the reason that would be a serious change rather than a tweak.

**The project's original premise was "no firmware polls the reset button, so a runtime press is
harmless."** ⚠️ **That premise was never established, and the firmware contains evidence against
it.** It is recorded here in full because the decision above rests on it.

### What is actually measured

| | |
|---|---|
| ✅ **[M]** | **Three short presses produced no reboot and no factory reset.** |
| 🔴 **[S]** | `p2pcam` **parses the reset pin** — `parseHardWareCap`, logging `GPIO: RedLed[%d], BlueLed[%d], BoardReset[%d] ptzSupport[%d]...` |
| 🔴 **[S]** | `p2pcam` contains **`Reset Button Pressed %d!`** — sitting in the **`statusCtrl`** string group, immediately beside `wifi mode Button Pressed %d!`, `BatteryDetect`, `BatterystatusCtrl`, `lightmodechange`, `setLaserLight` and the `/dev/gio` initialisation |
| ✅ **[S] ON THE LIVE UNIT** | **The same string is present in the live camera's own `p2pcam` binary**, in the same runtime group — not only in the archived dump. **Two units, and the claim no longer rests on the archive.** |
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

### 🔴 The residual risk the design does NOT remove: a human finger

**The tap-only decision governs the watcher. It does not govern the person standing at the camera.**

The button is a physical peg on the outside of the device. **Someone will eventually hold it** —
because holding a button is what people do when a tap appears to have done nothing. And the firmware
polls that pin regardless of what our software chooses to do; **`statusCtrl` cannot be opted out
of.**

> 🔑 **So immediate feedback on tap is a SAFETY feature here, not a UX nicety.** The thing that makes
> a person hold a button is the absence of a response to pressing it. **A tap that produces an
> instant, unmistakable acknowledgement — a short prompt through the speaker is already available
> via [`playaudio`](audio-media.md) — is the main defence against the untested gesture.**
>
> ⚠️ **Design the acknowledgement to be fast, not pretty.** If it waits on the assist pipeline, STT
> or an LLM round-trip, the user gets silence for exactly as long as it takes them to decide the
> button is broken and hold it. **Acknowledge locally, on the press edge, before any network work
> begins.**

### What would close the question properly, if anyone ever wants it closed

1. **On a unit that can afford to be re-provisioned**, WiFi config backed up: hold for increasing
   durations (2 s, 5 s, 10 s, 20 s) watching for a reboot, AP-mode fallback, or a `/home` config
   wipe. 🔴 **Never on `icam365-01`.**
2. Or statically — disassemble `statusCtrl` around the `Reset Button Pressed` reference and read the
   threshold.

**Neither is needed for the current design.** They are recorded so that whoever *does* want a hold
knows exactly what it costs to earn it.

---

## 🟡 Design — TBD, pending Lucid's design and Morpheus's build

> **Nothing in this section is built or measured yet.** It is recorded so the shape is visible and
> the open questions are explicit; **every specific here is provisional.**

### Candidate architecture

```
 TAP on GPIO 6              ← press EDGE only. never a hold.
   → on-camera watcher (poll for the edge)
   → local acknowledgement   ← fires BEFORE any network work (see safety, above)
   → HA webhook
   → assist pipeline
        → mic (RTSP /0/av1 audio track) → STT
        → ⏹ turn ends on the pipeline's OWN silence detection — not on button release
        → LLM
        → TTS → WAV (G.711 A-law, 8 kHz, mono)
        → staged to /tmp over SSH
        → :8001/playaudio → speaker
```

🔑 **The tap decision is what moves turn-termination into the pipeline.** With a hold, the button
tells you when speech ends; with a tap, **VAD/silence has to**, which makes the pipeline's endpointing
behaviour load-bearing rather than incidental. That is a real trade the design accepted in exchange
for never performing the untested gesture — worth stating so it is not rediscovered as a surprise.

Everything from *mic* rightwards is **already measured** and documented in
[audio-media.md](audio-media.md) — the microphone track, the required WAV format, the SSH staging
path, the `playaudio` CGI, and the `Gain(Out)` volume control. **The new and unproven parts are the
button, the watcher and the webhook.**

### Open questions — all TBD

| # | Question | Status |
|---|---|---|
| 1 | Does a multi-second HOLD on GPIO 6 arm a factory reset? | 🔵 **Not being answered — sidestepped by the tap-only design.** Remains **[I]** plausible and **untested**; see the safety section before reintroducing a hold |
| 2 | Use **`CallKey` (GPIO 17)** instead? | 🟡 **Open, and better-supported than expected** — `gio -g 17` reads fine (idle `1`) on the live unit, and **`one_key_call.wav` is compiled into that unit's own `p2pcam`**, so the call-button concept is in *this* firmware, not just the archive. ⚠️ But see the measurement limit below: **reading cannot tell whether a button is wired to it.** If one is, this removes the factory-reset risk class entirely |
| 6 | Recording starts on press or release? | ✅ **Press edge**; the turn ends on the **pipeline's own silence detection**, not on release |
| 3 | Watcher: poll interval, debounce, and what it costs on a 64 MB device | **[?]** |
| 4 | 🔴 **Watcher: how it survives reboot** — `/tmp` is a tmpfs and the boot-hook surface is [installed, not stock](audio-media.md) | 🔴 **[?] and now URGENT — see below** |
| 5 | Webhook transport, auth, and behaviour when HA is unreachable | **[?]** |
| 7 | Interaction with `playaudio` **blocking** — the camera cannot listen and talk simultaneously through one owner of the ALSA devices | **[?]** |
| 8 | 🔑 **How fast is the local acknowledgement**, and does it beat a user's patience? | **[?]** — this is the [safety-relevant one](#-the-residual-risk-the-design-does-not-remove-a-human-finger) |
| 9 | Pipeline endpointing: how long a silence ends a turn, and what happens on a false trigger | **[?]** — load-bearing *because* the design is tap-based |

> ### 🔴 The camera reboots ITSELF, so watcher persistence is not a nice-to-have
>
> This firmware runs a **scheduled "silent reboot"** — `silent_reboot_time`, an hour:minute target,
> checkpointed to `/home/reboot.time` so it survives a power cut — plus self-reboot paths for a
> watchdog timeout, a dead subsystem (`%s is down, reboot!`) and 4G failure. **[S]**, corroborated on
> two units, with an unattended reboot observed in the wild **[M]**. Full detail in
> [audio-media.md](audio-media.md#-a-live-gainout-change-is-undone-on-a-schedule--the-camera-reboots-itself).
>
> 🔑 **So "it survives a reboot" is not an edge case to handle eventually — the reboot is scheduled,
> and it will happen unattended.** A watcher that lives in `/tmp`, or that depends on being started
> by hand, **is guaranteed to stop working on a timer**, and the symptom is *the button silently
> stops responding* with a camera that otherwise looks perfectly healthy — the same
> [invisible partial failure](audio-media.md) as the speaker losing its boot hook.
>
> ⚠️ **And the same reboot re-applies `voice_volume`**, so a calibrated live volume is reverted on
> the same cycle. **Both failures land at once, on a schedule, with no log connecting them.**
>
> ✅ **So make the reconnect ONE event that restores everything the reboot removed** — re-push the
> watcher, re-push the ack clip, restart the process, **and re-assert the intended volume.**
> [The reasoning and the failure-class ordering are in
> audio-media.md](audio-media.md#-the-consequence-for-any-ui-a-slider-and-the-hardware-silently-diverge-across-a-reboot).
> 🔑 **Two failures that share a trigger should share a recovery** — recovering them separately means
> fixing one, shipping, and leaving the other.

### 🔑 Why tap-only, recorded so the reasoning survives the decision

It preserves push-to-talk semantics while the watcher **never holds the line low for the duration a
reset detector might be counting.** It cost nothing to choose at design time and would have been
expensive to retrofit after a camera was reset in the field.

🔑 **The general form, which is the part worth reusing:** when a hazard is *plausible but unmeasured*
and there is a design that avoids it at no cost, **taking the free avoidance beats running the
experiment.** The experiment here would have spent a lab unit's provisioning state to learn
something the design does not need to know. ⚠️ **The corollary is the trap:** an avoided hazard is
easy to mistake later for a *disproven* one — which is why the safety section above states plainly
that the hold remains untested, and why this page says **decision**, not *finding*.

---

## 🔴 Three load-bearing defects in this pipeline

This repo's signature hazard — [a defect can be the load-bearing member](../README.md) — shows up
three more times here. All measured on the lab unit, 2026-08-10.

### 1. The beep/prompt overlap is prevented by a LATENCY that reads as pure waste

`playaudio` holds the **exclusive** ALSA device well past the clip: a **0.170 s** beep occupies it
for **1.43 s** (three samples: 1.43 / 1.43 / 1.44). **[M]** The press-beep therefore releases the
device at ~1.43 s, and the spoken prompt cannot fire until capture is confirmed live — **~2 s**
(RTSP dial + first frame). **[M]**

✅ **So the two never collide — but only by construction, and the construction was added for an
unrelated reason** (sequencing to avoid clipping the first word).

> 🔴 **The hazard: a pre-warmed `ffmpeg` is the obvious push-to-talk latency win, and it eats the
> margin.** Whoever implements it will be *reducing latency* — a virtue — **with no reason to think
> about an ack clip at all.** The failure is two concurrent `playaudio` calls on a no-queue
> exclusive device, presenting as **intermittently missing prompts**: nondeterministic, no error,
> and nearly impossible to attribute to a latency improvement made somewhere else.
>
> ✅ **Guard it where the person who breaks it will be standing.** A comment on the sequencing code
> is the wrong place — put an **import-time assertion** on the margin, and a warning **at the
> `ffmpeg` warm-up site**. Same treatment as the `CLIP_ATTENUATION` ↔ `ABSOLUTE_MAX_GAIN` coupling:
> **two values that read as unrelated, where changing the innocent one arms the dangerous one.**

### 2. A blocking side-effect contaminated the measurement it was meant to be independent of

Button `duration_ms` is measured press → release. The ack beep fired on the **press** edge through a
**synchronous** shell-out, so the poll loop could not observe the release edge until the beep
returned — **`duration_ms` measured the beep**, reporting a suspiciously round ~2000 ms for every
press regardless of gesture, and the guard then correctly rejected every real tap. **[M]** (Fixed:
double-fork, non-blocking.)

Two lessons outlast the fix:

* 🔑 **"Decoupled" has to include *time*, not just ordering.** The publish had *already* been moved
  to the release edge specifically to decouple the ack from the measurement — and a **blocking** ack
  is not decoupled at all. Ordering was right; occupancy was the problem.
* 🔴 **A wrong explanation that fits is stickier than an unexplained observation, because it stops
  the search.** The synthetic tests reported ~2000 ms no matter how long the synthetic press was —
  and that was explained away as *"the stub is slow."* **An anomaly with a plausible story attached
  gets filed instead of investigated.** Treat "that's probably just X" as a prompt to check X.

### 3. A verifier that cannot say `unknown` invents certainty — in whichever direction it defaults

The play-verification signal floors at **2.0 s**, derived from the **failure** band (1.17–1.30 s).
But a **successful** play costs [~1.16 s + ~1.6× the clip](audio-media.md#-updated-2026-08-10--a-second-clip-length-exists-and-the-answer-is-both).
So a short chime playing **correctly** reports as **not played**. **[M]**

🔴 **And it is worse than a mis-set threshold: for clips under ~90 ms the success and failure bands
overlap**, so no threshold can separate them. At the 0.17 s ack clip the margin is **+0.13 s —
exactly the failure band's own spread.** ✅ **The right answer there is `unknown`, permanently** —
not after more samples. [Full arithmetic in audio-media.md](audio-media.md#-updated-with-the-second-data-point--the-bands-overlap-and-no-floor-fixes-that).

> 🔑 **The generalisation, and it is the inverse of the more familiar bug.** A permissive check
> returns the *safe* answer when uninformed; this one returns the *pessimistic* answer. **Both are a
> check manufacturing certainty it does not have.** A false *"never played"* on healthy hardware
> sends someone to debug a working speaker — which costs as much as a false pass, and is harder to
> stop believing.

## See also

* [audio-media.md](audio-media.md) — the speaker, the mic, `playaudio`, volume, and the staging transport
* [vendor-api.md](vendor-api.md) — the `:8001` dispatch table, including `testreset`
* [root-access.md](root-access.md) — how shell access is obtained, and what is installed vs stock
* [provisioning.md](provisioning.md) — what a factory reset actually costs on these cameras
