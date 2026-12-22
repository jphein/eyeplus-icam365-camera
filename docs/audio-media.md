# Audio and media on 57.x — the speaker, the microphone, and the CGI that drives them

> ## 🔴 PLATFORM SCOPE: **Augentix 57.x only.** [M]
>
> Everything here is measured on 57.x units or read out of a 57.x `/bak` partition
> (`p2pcam.sqfs`, kernel `3.18.31`). **47.x xmedia is a different platform** with a different
> vendor binary (`/p2pcam/ipc`, not `/p2pcam/p2pcam`) and a `:8001` that already differs on
> `/snapshot`. **Nothing on this page may be assumed to hold there.** See
> [vendor-api.md](vendor-api.md) for the platform split.

**[M]** measured · **[S]** read from the vendor binary/scripts · **[I]** inferred.

> 🔗 **This page is the OUTPUT half.** The *input* half — reading a physical button on the camera
> and turning it into a voice interaction — is
> [button-and-push-to-talk.md](button-and-push-to-talk.md). 🔴 **It carries an open safety question
> about holding the reset button — read it before designing anything that presses one.**

---

## 🔑 The speaker path is an unauthenticated HTTP CGI: `:8001/playaudio`

```
GET http://<cam>:8001/playaudio?file=/tmp/VOICE/<clip>.wav
```

Returns **`200` / body `OK`**, no auth, and **blocks for roughly the length of the clip**. The
camera plays the file out of its own speaker. **[M]** — confirmed by effect, JP at the device.

**Three independent sources agree, which is why this is `[M]` and not a hopeful `[S]`:**

| Source | What it shows | |
|---|---|---|
| `/bak/auto_test.sh` (factory burn-in script) | `cgi_cmd 'playaudio?file=/tmp/VOICE/alarm.wav' &` — the vendor's own caller | **[S]** |
| `p2pcam` binary `.rodata` | `playaudio` in the `:8001` dispatch string table, plus `g_playaudio_mSem`, `avcodecPlayAudioFile`, `------playSound %s` | **[S]** |
| The live camera | request issued, sound heard from the unit | **[M]** |

The caller idiom, verbatim from `/bak/auto_test.sh`: **[S]**

```sh
cgi_cmd()
{
    httpclt get 'http://127.0.0.1:8001/'$1
}
...
cgi_cmd 'playaudio?file=/tmp/VOICE/alarm.wav' &
```

`httpclt` targets loopback because the script runs on-device. **The port is bound on the LAN
too** and answers the same request from off-box, unauthenticated — that is how this was confirmed.
**[M]**

> ## 🔴 `alarm.wav` IS A SIREN. Do not use the factory example as a test clip.
>
> The vendor's own line above names `/tmp/VOICE/alarm.wav`, and it is **the loudest thing on the
> device** — a literal siren, confirmed by ear. **[M]** It reads like a harmless format datum in a
> factory script; it is not. **Copying that line to "just check the endpoint works" fires an alarm
> siren**, possibly from a camera mounted outdoors, at whatever hour you are debugging.
>
> ✅ **Test with a clip you rendered yourself, at a known level.** If you must use a vendor clip,
> `Reset.wav` is speech.

> ## 🪤 A `200` here does NOT mean it played — assert on **elapsed time**
>
> **`playaudio` returns `200` / `OK` for a file that does not exist.** **[M]**
>
> | Request | Response | Elapsed |
> |---|---|---|
> | `?file=/tmp/<dir>/definitely-not-real.wav` | `200`, body `OK` | **1.17 s** |
> | `?file=<a real 2.088 s clip>` | `200`, body `OK` | **4.51 s** |
>
> 🔑 **The status code cannot tell these apart. The clock can.** `playaudio` blocks while the clip
> decodes, so **a call that returns too fast never reached the decoder.** Anything automating this
> must assert on *elapsed vs expected duration*, never on the response body — which is the
> [seventh confirmation](../README.md) of this repo's central rule, and by far the cheapest to
> reproduce.

> # 🔴 CORRECTED 2026-08-10 (second pass) — read before ANY timing number below
>
> **Three inputs that much of the timing analysis below rests on have been refuted or re-sourced.**
> This block is the single place their status is stated; **where the text below disagrees with this
> block, this block wins.** *(Stating it once rather than patching fifteen sites is deliberate — the
> [find-every-consumer rule](#-the-experiment-that-closes-it--three-requirements-each-found-the-hard-way) failed twice on this page
> when applied by hand.)*
>
> | input | status |
> |---|---|
> | **`sd = 0.282`** | 🔴 **RETRACTED — inflated by pooling two different clips** (a longer *reply* clip with the shorter *prompt* clip). **Same-clip spread is ≈ 0.060.** **[M]** |
> | ⚠️ *"…so there was no heavy tail"* | 🔴 **OVER-RETRACTED, corrected below.** One excursion is **within a single clip's own cluster at 16σ** — genuinely unexplained, **1 in 13** |
> | **the collision hypothesis** | 🔴 **REFUTED as the cause.** The excursion had **403.8 s of idle before it**, and plays that *did* closely follow another (gaps 8.6 / 13.9 / 19.7 s) show **no elevation at all.** **[M]** |
> | **`g_playaudio_mSem`** | ✅ **Real, and a serialisation mechanism** — but **a mechanism that exists**, *not* the explanation for any variance measured here. |
> | **failure timing `1.17 s`** | ✅ **SOURCED** — HA-side, on a nonexistent file, through the helper's own call. **Same vantage as the success points.** **[M]** |
> | **failure timing `1.30 s`** | 🔴 **NOT sourced, and load-bearing.** See the margins section — **the blind-region boundary halves depending on which of these two is used.** |
> | **the linear fit** | ✅ **RE-DERIVED on 5 distinct lengths, span 2.93 s** — see below |
>
> ### 🔴 I over-retracted, and that is its own lesson
>
> The pooling retraction was right about `0.282` and **wrong to take the whole observation with it.**
> Two separate things were conflated:
>
> | value | verdict |
> |---|---|
> | **5.35 s** | a **different clip** — pooling it inflated the sd. ✅ retraction correct |
> | **3.51 s** | **same clip**, **16σ against that cluster's own `sd = 0.060`**. Real, unexplained, 1 in 13 |
>
> 🔑 **That is [`RE-SCOPE, DON'T BIN`](method.md) — committed by the author one day after writing it
> into the checklist.** Withdrawing an inference does not withdraw the measurements under it, and
> **an over-correction destroys information just as effectively as an over-claim; it simply feels
> like rigour while doing it.**
>
> ### ✅ The fit, re-derived — and requirement 3 is now MET
>
> **Five distinct clip lengths, span 2.93 s** (previously two lengths over 1.24 s):
>
> ```
> elapsed ≈ 1.036 + 1.731 × d      residuals +0.030 −0.041 −0.027 +0.057 −0.019
> ```
>
> ✅ **Linearity above 2.1 s is now confirmed rather than extrapolated** — the three previously
> unconstrained points land within ±0.06 s. 🔑 **And it needed no experiment**, only asking the same
> source a longer question. *That* is the second time telemetry we were already emitting answered a
> question we were designing a rig for.
>
> ⚠️ **The numbers moved every time the span widened** — floor `1.19 → 1.16 → 1.036`, slope
> `1.57 → 1.605 → 1.731` — **exactly as `2 × noise ÷ span` predicts.** Anything derived from an
> earlier floor is superseded.
>
> ✅ **So `b ≈ 1.7` survives on clean, span-3× data** — but see immediately below: **an independent
> device-side vantage now exists, and it disagrees.**

> # 🔴 SOLVED 2026-08-10 — the `playaudio` CALL caps at ~8.0 s (playback does not)
>
> | clip | hold | hold − clip | marginal |
> |---|---|---|---|
> | 0.2 s | 1.475 | +1.275 | — |
> | 1.0 s | 2.710 | +1.710 | +1.54 |
> | 3.0 s | 6.205 | +3.205 | +1.75 |
> | 4.0 s | 7.90 | +3.90 | +1.70 |
> | 5.0 s | 8.02 | +3.02 | **+0.12** |
> | 6.0 s | 8.02 | +2.02 | **0.00** |
> | **12.0 s** | **8.02** | 🔴 **−3.98** | **0.00** |
>
> 🔑 **The measured hold saturates at ≈8.02 s. A 12-second clip returns in exactly the same time as a
> 6-second one.** The boundary is **4.073 s of audio**, predicted by the sub-cap fit
> `hold ≈ 1.08 + 1.70 × audio` and confirmed either side (**3.9 s → 7.86 s**, **4.1 s → 8.02 s**).
> **[M]**, measured directly — no extrapolation.
>
> ⚠️ **"Hold" here means how long the CALLER waits, which is not the same as how long the device
> plays** — see the correction below. Conflating those two produced a false product-defect report.
>
> ## 🔴 CORRECTED — the CALL is capped, the PLAYBACK is not. **No speech is lost.**
>
> An earlier version of this section concluded *"audio beyond ~4 s is not played, so replies are cut
> off mid-sentence."* **That inference was wrong.** The disproof: **[M]**
>
> | 0.2 s clip issued… | takes |
> |---|---|
> | on an **idle** device | **1.46 s** |
> | **immediately after the 12 s call returned** | **8.02 s** |
>
> 🔑 **Had playback stopped at the cap, the device would have been free and the short clip would have
> taken 1.46 s. It blocked instead** — the device is still busy after the call returns, and the
> second call queues on [the play semaphore](#-the-hypothesis-as-it-stood-the-tail-may-be-the-overlap)
> exactly as the binary predicts.
>
> ⇒ ✅ **`playaudio`'s CALL saturates at ~8.02 s. Playback continues past it.**
>
> ### The real consequence — smaller, and different in kind
>
> **Above ~4 s of audio the caller is told "done" while the speaker is still going.** That gives:
> * 🔴 **overlap risk** — a following call is issued into a still-busy device (it *queues*, it does
>   not fail)
> * 🔴 **an unreliable completion signal** — ⚠️ **this conditions the "key on observed completion"
>   recommendation elsewhere on this page: the observation is only truthful below ~4 s of audio.**
>
> ### ✅ MEASURED — the full clip is rendered. Truncation excluded by ~3×.
>
> The comfortable reading was **not** left assumed. A 12 s clip was played and the device then probed
> with short clips until one returned fast: **[M]**
>
> | | elapsed | state |
> |---|---|---|
> | 12 s clip | 8.04 | call returns (capped) |
> | probe 1 | 8.01 | still busy |
> | probe 2 | 8.04 | still busy |
> | probe 3 | 2.20 | **free** |
> | probe 4 | 1.45 | idle baseline (1.46) |
>
> 🔑 **The 12 s clip occupied the device ≈25 s.** Truncation at the 4.07 s boundary would predict
> ≈8 s of occupancy — **measured is 3.2× that**, and it scales with the *full* clip length (the
> sub-cap fit extrapolates to 21.5 s; measured 25.5 s, +19 % three times beyond its range, which is
> the expected direction of drift).
>
> ⚠️ **Named residual: this establishes the device is OCCUPIED for the full duration, not that audio
> is EMITTED throughout.** Occupancy could in principle exceed emission. **But sub-cap clips obey the
> same relationship *and* audibly play**, so the law extending to 12 s is strong evidence.
> ✅ **An ear on one long clip would convert it from strong evidence to proof, and remains the only
> thing that would.**
>
> 🔑 **Worth noting how it was answered: not with a better recording, but with a different question.**
> Two microphone-based attempts failed — both measured room noise, one printing a confident
> *"not truncated"* from it. **The question that succeeded (*how long is the device occupied?*)
> needed no audio at all.**
>
> ### ✅ And this is where the duration floor actually applies
>
> At 12 s the hold is **shorter than the clip** — `overhead = −3.98 s`. **A device cannot play 12 s
> of audio in 8.02 s** unless it plays faster than real time, **and the linear region rules that out**
> (marginal ≈1.7, i.e. *slower* than real time throughout). ⇒ **Truncation, decisively.**
>
> 🔑 **The floor argument was valid — and it yields a DISJUNCTION, which is where the error was.**
> A reported hold of 8.02 s for 12 s of audio means **either the audio was incomplete, or the report
> is untruthful.** Those are the only options, and the argument cannot choose between them.
>
> 🔴 **The published claim collapsed that disjunction to the first branch without warrant.** The
> measurement above shows it is the **second**: the device stays busy after the call returns, so
> **the report saturates while playback continues.**
>
> ⚠️ **This is a distinct failure from an invalid argument** — the reasoning was sound and the
> conclusion still wrong, because *a valid argument that yields "A or B" gives no licence to publish
> A.* ✅ **When an argument produces a disjunction, publish the disjunction** — it is usually still
> actionable (*"one of these two things is wrong, and here is the test that separates them"*), and it
> does not have to be retracted when the other branch turns out to be the live one.
>
> ⚠️ Separately: its earlier use on the *slope* was wrong for a different reason — **the floor
> constrains the level, not the derivative** — and being vindicated on the level does not
> retroactively validate that version.

> # 🔴 RETRACTED 2026-08-10 (later) — the fixed-hold conclusion did NOT survive a wider span
>
> **The section immediately below is wrong and is kept only as the worked case.** A wide-span
> device-side series refutes it:
>
> | clip | holds | mean | **excess** | marginal rate vs previous |
> |---|---|---|---|---|
> | 0.2 s | 1.45, 1.50 | 1.475 | **1.275** | — |
> | 1.0 s | 2.67, 2.75 | 2.710 | **1.710** | 1.54 |
> | 3.0 s | 6.20, 6.21 | 6.205 | **3.205** | 1.75 |
> | 6.0 s | 8.01, 8.02 | 8.015 | **2.015** | 🔴 **0.60** |
>
> **The excess is neither constant nor monotonic**, duplicates agree to 0.01–0.08 s (so this is
> reproducible behaviour, not noise), and a least-squares line leaves residuals to **+1.09 s** —
> **no line describes this between 0.2 and 6.0 s.** **[M]**
>
> 🔑 **The original claim came from two points 0.23 s apart.** *"The excess is essentially fixed"* was
> never robust — **it was LOCAL**, and two adjacent points cannot distinguish a constant offset from
> a curve. ⚠️ **What survives is only: between 0.17 and 0.40 s the excess is ≈1.25–1.28 s.** True,
> and narrow.
>
> 🔴 **And the caveat that would have prevented this was PRESENT.** The measurer wrote *"the span is
> far too narrow to pin a slope; the constant-excess observation is the robust part"* **in the same
> message as the claim** — and it was read, quoted approvingly, and carried into the doc **beside**
> the conclusion it should have constrained.
>
> 🔑 **So this was not "evidence not yet taken." It was a stated caveat that failed to bind the claim
> it qualified** — the [condition-at-the-point-of-action](method.md) fault, one more time, in a
> paragraph where two people had just read the condition. ⚠️ **A caveat adjacent to a claim does not
> constrain it. Only a caveat *inside* the claim does** — *"the excess is fixed **between 0.17 and
> 0.40 s**"* would have survived contact with the wider span; *"the excess is fixed"* with a warning
> underneath it did not.
>
> 🔴 **So the "real-time playback + fixed overhead" model built on it is withdrawn, and the
> hold-vs-slow-playback question is REOPENED.**
>
> ### 🔑 The 6.0 s point is the anomaly — because the OVERHEAD shrank, not because the rate fell
>
> | | overhead (`hold − clip`) |
> |---|---|
> | 0.2 → 1.0 s | 1.275 → 1.710 (**+**) |
> | 1.0 → 3.0 s | 1.710 → 3.205 (**+**) |
> | **3.0 → 6.0 s** | **3.205 → 2.015 — a drop of 1.19 s** 🔴 |
>
> **Overhead shrank as the clip lengthened**, which no model on this page predicts. ✅ **That
> localises the fault to the 6.0 s point and makes it testable by listening to that one clip** —
> and by checking the file's true duration first, as the dullest possible explanation.
>
> ⚠️ **A stronger argument was drafted here and withdrawn: that a marginal rate below 1.0 is
> physically impossible for complete playback.** It isn't. `hold = overhead + clip` requires only
> `overhead ≥ 0`, so the marginal rate is `1 + overhead′` and **falls below 1.0 whenever overhead
> decreases — no truncation needed.** At 6.0 s the hold is **8.015 s against a 6.0 s clip**, so
> complete playback is entirely consistent.
>
> 🔑 **The error was applying a valid argument to the wrong quantity: the duration floor constrains
> the LEVEL, not the SLOPE.** And it mattered because the impossibility framing was **more
> persuasive than the evidence supports** — *a claim strong enough that its collapse takes the true
> part down with it.* **The localisation is correct; only the reason for it needed replacing.**
>
> ### ⚠️ Postscript: the wrong argument pointed at the right test — and that is a hazard, not a technique
>
> The refuted *"impossible"* framing is what turned *"unexplained, wants understanding"* into *"one
> specific clip is not playing in full"* — and **the decisive experiment followed immediately from
> that: if there is a cap, a longer clip holds the same.** It did.
>
> ⚠️ **But the corrected version pointed at the same clip and the same test** — *overhead dropped
> where every model predicts growth → check that clip, duration first.* **Nothing actionable was
> lost in the retraction.** So the useful property was **specificity, not strength.**
>
> 🔴 **Recorded because the tempting lesson here is the wrong one.** *"The over-claim got us there
> faster"* generalises to **over-claim more**, and the evidence does not support it: a claim being
> *acted on sooner because it sounds more urgent* is [an effect on the
> reader](method.md), independent of whether it is true. ✅ **Make claims specific. Strength is not
> the same lever, and it is the one that fails silently.**

> ### ❌ SUPERSEDED — the fixed-hold reading (kept as the worked case)
>
> **Timed on the camera itself**, through the same `httpclt` → `playaudio` path the agent uses —
> **the first genuinely independent vantage, not another read of the same rows: [M]**
>
> | clip | n | hold | **excess over the clip** |
> |---|---|---|---|
> | 0.170 s | 2 | 1.42 | **1.250 s** |
> | 0.400 s | 3 | 1.68 | **1.283 s** |
>
> 🔑 **The excess moves 0.033 s across a 2.35× change in clip length.** Under slow playback it would
> have scaled with the clip; it doesn't. **So the device plays at roughly real time and then holds
> the port for a fixed ≈1.25 s.**
>
> ```
> device-side:  hold ≈ 1.23 + 1.15 × d      2σ on the slope → [0.99, 1.30]
> HA-side:      hold ≈ 1.04 + 1.73 × d
> ```
> **Real time (1.0) sits inside the device-side interval; 1.73 sits outside it.**
>
> ⚠️ **This revises the latency prize DOWN.** Reclaimable dead air is **≈1.25 s per play, fixed** —
> **not** `0.6 × clip`. On a long reply that is ~1.25 s, not the ~3 s the proportional model implied.
> Still worth having; much less than hoped.
>
> ✅ **And it answers by timing a question that was expected to need an ear.** *"Plays slowly"* and
> *"plays normally then holds"* are indistinguishable **from one vantage** — but they make different
> predictions about how the excess scales, and **a second vantage separated them without anyone
> listening.** The ear test is now **confirmatory, not decisive**.
>
> ### 💡 Why the two vantages differ — and the test that CANNOT settle it
>
> **[I]** HA-side elapsed plausibly includes the **file push**, whose duration scales with bytes and
> therefore with clip length — inflating the slope exactly this way, while device-side excludes it
> because the file is already there. It predicts HA-slope > device-slope, which is observed
> (1.73 vs 1.15), at an implied ≈13.6 KB/s effective transfer.
>
> 🔴 **Do NOT test that hypothesis by comparing the two intercepts.** The obvious check — *"a push
> adds fixed SSH setup, so the HA intercept should be higher"* — appears to **refute** it
> (HA `1.04` < device `1.23`). ⚠️ **That comparison is unsound: both intercepts are extrapolations
> to `d = 0`, from ranges that do not overlap** — device measured over `0.17–0.40 s`, HA over
> `0.86–3.79 s`, **a 5× difference in how far each reaches to zero.**
>
> 🔴 **Nor by comparing the fits anywhere else — the two ranges do not overlap AT ALL:**
>
> ```
> device measured:  0.17 – 0.40 s
> HA measured:                    0.86 – 3.79 s
> overlap:          NONE  (gap 0.40 → 0.86)
> ```
>
> **There is no clip length at which both fits are inside their measured range.** Any comparison
> point extrapolates one of them — and at `2.09 s` the device fit's slope uncertainty alone carries
> **±0.33 s against the 1.03 s difference the hypothesis exists to explain: a third of the signal.**
>
> ⚠️ **An earlier draft said "compare them only where each was measured."** That fix **had the same
> defect as the trap it was fixing** — there is no such place. 🔑 **A repair that repeats the flaw it
> repairs is the day's most common failure**, and it is hardest to see when the repair is *correct
> in form*: comparing only measured regions is right in general and impossible here.
>
> ✅ **So the conclusion is stronger and simpler than the earlier one: the two fits cannot be
> compared at all.** Which makes **timing a push directly against clip size** not merely the better
> test but **the only available one.**
>
> # ❌ REFUTED 2026-08-10 (later) — the push hypothesis is dead, killed by its own named test
>
> **Pushes timed directly against clip size:**
>
> | clip | bytes | push |
> |---|---|---|
> | 0.2 s | 1,658 | 0.18 s |
> | 1.0 s | 8,058 | 0.18 s |
> | 3.0 s | 24,058 | 0.20 s |
> | 6.0 s | 48,058 | 0.22 s |
>
> 🔴 **30× more data costs 0.04 s. The push is ≈0.2 s flat and does not scale with size** — an
> effective **213 KB/s** against the **13.6 KB/s** the reconciliation required, a factor of ~16.
> **[M]** So it cannot explain a gap that grows from +0.32 s to +1.03 s.
>
> ✅ **And it died the right way.** The section below named two tests and warned that **the intercept
> comparison would falsely refute a correct hypothesis** — so the mechanism was measured directly
> instead, and the direct measurement refuted it *properly*.
>
> 🔑 **The prediction is what killed it.** *"If the measured rate disagrees with the implied one, the
> reconciliation is wrong regardless of what the scaling test shows"* — written before the
> measurement, and that is exactly what happened. **A hypothesis that forecasts a checkable quantity
> dies in one measurement; one that merely explains the observations does not die at all.**

> ### ✅ The hypothesis made a checkable prediction — which is what allowed it to be killed
>
> The reconciliation implies an effective transfer rate of **≈13.6 KB/s**. That is a *number*, not a
> story, and it can be checked **without the timing experiment at all** — one transfer of a
> known-size file measures it directly.
>
> | test | measures | independent of |
> |---|---|---|
> | time a push against clip size | whether push duration scales with bytes | the fits |
> | check the implied **≈13.6 KB/s** against a real transfer | whether the *magnitude* is physical | the timing experiment |
>
> 🔴 **If the measured rate disagrees with the implied one, the reconciliation is wrong regardless of
> what the scaling test shows.** ✅ **Prefer a hypothesis that predicts a quantity you can go and
> measure by another route** — that is what made [the collision hypothesis die in one
> query](#-refuted-2026-08-10--the-hypothesis-below-is-kept-as-a-worked-example-not-as-a-claim)
> instead of surviving as a plausible story.
>
> ### ✅ And the push test is SILENT — so it is separable from the audio series
>
> Timing `cat > file` over the shell **plays nothing**: no `playaudio`, no device lock, no sound.
> **[M]** So it needs a far smaller window than the clip series, can run without a human being
> disturbed, and **does not contend with a live button press.**
>
> 🔑 **Which also makes it the better-shaped experiment:** it measures the push **directly**, rather
> than inferring it from the difference between two fits that [cannot be
> compared](#-why-the-two-vantages-differ--and-the-test-that-cannot-settle-it).
> **Measuring the mechanism beats measuring a residual.**
>
> ⚠️ **Caveat carried from the measurer, in this page's own terms:** the device-side series spans
> **0.23 s across two clip lengths** — far too narrow to pin a slope by [requirement
> 3](#-the-experiment-that-closes-it--three-requirements-each-found-the-hard-way). **The constant-excess observation is the robust
> part; `1.145` is not a number to lean on.**
>
> ✅ **Confirmed a second way, and this one is decisive — by counterexample, not by immunity.**
> The suspicion was that the far cluster's elapsed values might have been inflated by
> row-misalignment. **Two of those plays follow a *different, longer* clip and still carry their own
> elapsed:** they read **4.61** and **4.46** where a one-row lag would have shown the preceding
> plays' **7.15** and **7.58**. **[M]** So the slope is **not** inflated by construction.
>
> ⚠️ **An earlier draft justified this as "those plays were self-preceded" — that is false**, and it
> was also the *weaker* argument. 🔑 **Immunity-by-coincidence never tests the thing it exempts:**
> if the preceding clip always matched, misalignment would be undetectable rather than disproved,
> and the claim dies the moment anyone finds a counterexample. **The counterexamples are the
> evidence**, and they establish *"the lag didn't matter"* where the exemption could only ever have
> established *"the lag can't have mattered here."*
>
> 🔑 **How the false version got in — a table without its denominator.** Four rows were presented,
> all self-preceded; the cluster has eight. **Neither the table nor the reading of it carried
> "four of eight."** ⚠️ **A partial table invites generalisation unless it states what it is a part
> of** — so the presenter names the denominator, and the reader asks for it when it's missing.
> **Both steps failed here, which is why it is recorded as a shared lesson rather than either
> party's error.**
>
> 🔑 **The method is worth stealing: rather than fighting the one-row lag, exploit it.** If a row
> shows its predecessor's values, then **every play reports what came before it, for free** — which
> turns the defect into the instrument that checks it.
>
> ⚠️ **Two cautions on that dataset.** Per-row assignment is **approximate where consecutive plays
> share an identical elapsed value**, so the clusters are solid but individual early rows should not
> be quoted. And a second derivation from two same-clip families gives **slope 1.70, floor 1.09** —
> reassuringly close to `1.731 / 1.036`. ✅ **Asked and answered: both readings come from the same
> history rows**, so this is [**subset stability, not replication**](method.md) — the fifth gate.
> **The two figures are one observation analysed twice**, and 🔴 **no independent vantage for the
> slope exists yet.** Real replication would require timing it **device-side**, which is a camera
> contact and therefore scheduled, not casual. **[M]** on the provenance.
>
> 🔑 **Note what nearly happened twice.** The weaker reading was published *provisionally* because
> the provenance was unstated — and **a gate-5 flag was itself about to rest on an unchecked
> provenance assumption.** *"Same vantage or not"* is the question this page has now got wrong four
> times, and **applying a gate is not exempt from the gate.** ✅ Asking cost one message; the answer
> made a number we all wanted to believe count for **less**, which is the direction that tells you
> the question was worth asking.
>
> ### ⚠️ The row-alignment trap — real in general, ABSENT on this path
>
> In Home Assistant's history API a completion write can be attribute-only and therefore invisible,
> making a naively-read `elapsed` belong to the **previous** play. **[M]** — and it did affect a
> different call path.
>
> ✅ **It does not affect the rows this fit came from**, checked directly: at **three** separate
> duration changes the elapsed value tracked **its own row**, where an offset would have shown the
> preceding row's figure. **[M]**
>
> 🔑 **Scope it rather than generalise it in either direction.** *"The trap is real and absent here"*
> is the whole statement; **"it's refuted" and "it invalidates everything" are both wrong**, and the
> difference is one query against the actual rows.
>
> ### 🔴 Margins — and the caveat is HERE, not in a later section, on purpose
>
> On `1.036 + 1.731 × d` with `sd = 0.060`. 🔴 **Every number in this table moves with the failure
> figure, and one of the two candidates is unsourced:**
>
> ### ⚠️ First — this band describes ONE failure mode, not failure in general
>
> There are at least two, and **they are caught by different mechanisms:**
>
> | failure | timing | caught by |
> |---|---|---|
> | **camera unreachable / connection refused** | **no elapsed at all** — it aborts before the play | the **error path**, cleanly and with no threshold |
> | **`playaudio` on a missing file** — the CGI runs, nothing decodes | elapsed ≈ **1.17 s** | the **timing discriminator** |
>
> 🔑 **So the timing check has a narrower job than it first appears: it detects
> *parsed-but-not-decoded*, and nothing else.** Everything that fails before the CGI responds is
> already caught for free.
>
> ✅ **Which is mildly reassuring about the thin ack margin below — it only ever affected this one
> failure mode**, and the loudest failures never touch it. **[M]** *(30 h of history contains exactly
> two recorded failures and both are the connection kind — so the ceiling is **not** obtainable from
> existing telemetry, and still needs one deliberate failed play.)*
>
> ✅ **And that measurement is cheaper than it sounds: a failed play makes NO SOUND.** `playaudio` on
> a nonexistent file returns `200 OK` and never reaches the decoder, so sourcing the ceiling is a
> **silent** camera contact. ⚠️ **[I]** It does still take the device lock, so it can contend with a
> live button press — **which makes it schedulable rather than casual**, not because it is loud but
> because it is exclusive. 🔑 *Silent is not the same as harmless on a device with one speaker and
> one lock.*
>
> 🔑 **The publishable artifact here is a SENSITIVITY TABLE, not a verdict.** The ack's verifiability
> is undetermined pending one measurement, and this is precisely how it depends on it:
>
> | failure ceiling | blind region | ack margin | in σ | ack verifiable? |
> |---|---|---|---|---|
> | **1.17 s** ✅ **sourced** | 77 ms | **+0.160** | **+2.7** | ✅ usable |
> | 1.25 s | 124 ms | +0.080 | +1.3 | ⚠️ marginal |
> | **1.30 s** 🔴 **unsourced** | 153 ms | +0.030 | +0.5 | ⚠️ marginal |
> | 1.40 s | 210 ms | −0.070 | −1.2 | 🔴 blind |
>
> ✅ **At the *confirmed* value the ack is comfortably usable. Only the unsourced value threatens it.**
> 🔑 **Stating it this way makes the open question worth closing** — the ceiling stops being an
> academic gap and becomes the thing that decides whether the most-played clip is verifiable at all.
>
> | longer clips, across the whole plausible ceiling range | margin |
> |---|---|
> | prompt 0.864 s | ≈ +1.2 s — **20σ** |
> | reply 2.508 s | ≈ +4.1 s — **68σ** |
>
> ✅ **The speech path was never in question and still isn't.** **The entire sensitivity is confined
> to the ack chime.**
>
> ### ⚠️ Two claims that are easy to merge — and only one of them is fixable
>
> | question | answer | implication |
> |---|---|---|
> | Is the ack **inside** the blind region? | ❌ **No** — 170 ms exceeds every boundary above except the 1.40 s case | *structural* — no clip length would help |
> | Is its margin **enough to discriminate**? | ⚠️ **Not at 0.5σ.** Comfortable at 2.7σ | **noise — fixable** |
>
> 🔑 **Because it is the second, a longer ack chime fixes it outright** — and an earlier draft
> asserting it was *"inside the blind region"* **hid that option by making it look structural.**
>
> | ack length | elapsed | margin vs the *unsourced* 1.30 | extra port-hold |
> |---|---|---|---|
> | 0.17 s | 1.33 | +0.03 = 0.5σ | — |
> | **0.30 s** | 1.56 | **+0.26 = 4.3σ** | **+0.23 s** |
> | 0.40 s | 1.73 | +0.43 = 7.1σ | +0.40 s |
>
> ⚠️ **Recorded as a TRADE, not a recommendation.** A 0.30 s chime is comfortable even against the
> unsourced ceiling — **so it settles the question without waiting for the ceiling to be sourced** —
> but the cost lands exactly where this system is already tight: **port-hold is what the
> ack/prompt serialisation depends on.** That makes it a transport decision, not a documentation one.
>
> ### 🔑 A range is TWO numbers with TWO provenances — and it presents as one fact
>
> `1.17–1.30` was carried through this page, and through several people's analyses, **as a single
> input.** It is not: **one endpoint is measured and the other has never been sourced**, and the
> table above shows the conclusion flipping between them.
>
> ⚠️ **A range hides its own provenance.** It looks like one quantity with an honest uncertainty
> attached; it can equally be **one measurement plus one recollection**, and nothing in the notation
> distinguishes those. **Ask which end was measured** — and if the answer is "one of them", write
> the sourced value and mark the other separately rather than printing a band.
>
> 🔑 **This is a distinct trap from the others on this page** — cross-vantage, mixed populations,
> mixed clips — but the same family: **a composite presented as an atom.**
>
> 🔑 **What holds under either figure: the ack margin roughly HALVED when the span widened**
> (2.3σ → 0.5σ, or 4.4σ → 2.7σ). So the earlier *"the blind region costs nothing operationally"*
> rider is dead either way. ⚠️ **It was an artifact of a floor derived from too narrow a span — and
> it was reassuring in exactly the direction that would have let us skip the work.** A comforting
> conclusion resting on an under-determined parameter is not a conclusion.
>
> ✅ **What survives all of this unchanged:** the failure path does not scale with clip length and a
> success does; **`200` never means "played"**; and **timing must be observed, not predicted.** The
> refutations move the numbers, not the instruction.
>
> ### 🔴 UPDATED 2026-08-10 — a second clip length exists, and the answer is **both**
>
> A 0.170 s clip was measured at **1.43 s** (three samples: 1.43/1.43/1.44). Against the earlier
> 2.088 s → 4.51 s, the two **single-clip "fixed overhead" figures contradict each other**:
>
> | clip | total | implied *fixed* overhead |
> |---|---|---|
> | 0.170 s | 1.43 s | **1.26 s** |
> | 2.088 s | 4.51 s | **2.42 s** |
>
> They differ by **1.16 s**, so **the overhead is not purely fixed** — and a two-point fit gives
> `total ≈ 1.16 + 1.61 × duration`.
>
> ### ⚠️ …but that fit is NOT publishable, and the reason is the same error one level up
>
> **The two points were taken from different vantage points** — the 1.43 s **on-camera** via
> `httpclt` to `127.0.0.1`, the 4.51 s from **Home Assistant across the LAN** via Python. **A fit
> across two measurement paths is not a fit.** **[M]** on provenance.
>
> ✅ **The contradiction survives that objection**, which is what matters: LAN RTT is ~2 ms and the
> client overhead ~10 ms — **tens of milliseconds against a 1.16 s discrepancy.** The vantage point
> cannot explain it.
>
> 🔴 **So this is what is actually established, and it is less than a formula:**
>
> | | |
> |---|---|
> | ✅ **[M]** | **1.43 s is the measured total for a 0.170 s clip, on-device** |
> | ✅ **[M]** | **4.51 s is the measured total for a 2.088 s clip, from HA** |
> | 🔴 **established** | **The two implied "fixed overhead" figures contradict** — so **no single-clip figure is safe**, and **1.43 s is a total-for-that-clip, not a floor** |
> | **[?]** | **The fixed/variable split is UNRESOLVED.** `b ≈ 1.61` — playback at 1.6× realtime — is not obviously physical and is **not** being published as a slope |
>
> 🔑 **A right number resting on a wrong reason is the thing that breaks when someone changes the
> clip.** A floor of 1.43 s is correct *for the 0.170 s ack clip* and for nothing else; justify it
> as *"the measured total for this clip"*, never as *"the fixed overhead."*
>
> ### ✅ The experiment that closes it — three requirements, each found the hard way
>
> | # | Requirement | Why, and what it cost to learn |
> |---|---|---|
> | 1 | **One vantage** — same client, same network path | A fit across two paths is not a fit. Cost: the withdrawn `1.16 + 1.61×d` |
> | 2 | **Include the FAILURE case in the same series** | The failure band was taken from a *different* vantage than the success total, so **the margin is a cross-vantage comparison too** |
> | 3 | **Clip lengths that SPAN widely** — e.g. 0.2 / 1 / 3 / 6 s | Slope error ≈ **2 × noise ÷ span**, demonstrated from both ends below |
>
> 🔴 **Miss any one and the result is another artifact — and one of each kind has already been
> produced.** Same vantage without span gives a slope you cannot trust; span without the failure
> case leaves the margin mixed; either without one vantage gives nothing at all.
>
> **Requirement 3, shown from both directions.** ⚠️ **The denominator is provisional** — if the
> [collision hypothesis](#-the-hypothesis-as-it-stood-the-tail-may-be-the-overlap)
> holds, the pooled `sd = 0.282` is a **mixture of two populations** and the clean figure is nearer
> `0.059`. **So both are given, and the lesson is stated on what does not depend on the choice:**
>
> | span | 2σ with pooled `sd = 0.282` | 2σ with clean `sd = 0.059` |
> |---|---|---|
> | 0.286 s, 2 single points | ± 2.79 → **[−1.42, 4.15]** | ± 0.58 → [0.78, 1.95] |
> | 1.24 s, ×8 + ×2 clusters | ± 0.36 → [1.21, 1.93] | ± 0.075 → [1.49, 1.65] |
> | **ratio, bad ÷ good** | **≈ 7.74** | **≈ 7.74** |
>
> 🔑 **The ratio is identical under both — `sd` cancels analytically, and span alone sets it.**
> *That* is the invariant worth teaching: **the penalty for a narrow span does not depend on how
> noisy your instrument is.**
>
> ⚠️ **That third decimal is deliberate.** Printed as `± 0.08`, the second ratio computes to **7.25**
> — so a reader checking the arithmetic would find the two columns **disagreeing by 6 %** in a row
> asserting they are identical. 🔑 **A document that invites checking must print numbers that
> survive being checked**: rounding chosen for tidiness can conceal the very invariant a table
> exists to show, and the reader it misleads is the careful one.
>
> ⚠️ **Whereas "the interval includes negative slopes" is TRUE only under the pooled sd.** An earlier
> draft printed that as the headline indictment — it is the sharper phrasing, and it is
> **denominator-dependent**, which makes it exactly the wrong thing to lead with while the
> denominator is unsettled. 🔑 **When an input is provisional, lead with the quantity that survives
> every value it might take.**
>
> ⚠️ **Replication is not span.** The ×8 set pins the *noise* and says **nothing about linearity** —
> it has only **two distinct clip lengths**. Requirement 3 survives its own demonstration.
>
> ⚠️ **An earlier draft printed `[1.52, 1.61]` here**, computed from `sd = 0.059` — a figure this
> same page retires forty lines further down. **The document disproved its own table.** 🔑 **When a
> shared input is discredited, find every consumer of it**; a number does not stop being wrong
> because it lives in a different section from its retraction.
>
> 🔴 **And "grep for the value" is not enough — that is the same mistake one level up.** A second
> consumer survived exactly that sweep, because it referred to the discredited number **by name
> rather than by value**: *"within one standard deviation of the replicated cluster."* **No search
> for `0.059` could ever have matched it.**
>
> 🔑 **Consumers reference an input by value, by name, or by implication — and a literal search finds
> only the first.** This is the day's recurring shape in its purest form: **the check was aimed at
> the form that was anticipated, not at the information.** Same as a scrub that replaced an address
> while the octet survived inside an identifier; same as `which` reporting success for a dangling
> symlink. ✅ **Search for the value *and* the phrase, and prefer naming the input once so there is
> a single place to change.**

> ### ✅ The best current numbers — and the experiment had been running all along
>
> 🔑 **The media player logs `media_duration` and elapsed on every play**, so a same-vantage series
> already existed in recorder history. **No rig was needed for the data we spent hours designing a
> rig to collect.** ✅ **Check for telemetry you are already emitting before designing an
> experiment.**
>
> | set | fit | floor |
> |---|---|---|
> | 10 pairs, 2 distinct lengths, span 1.24 s | `≈ 1.19 + 1.57 × d` | **1.19 s** |
> | pooled, **4 distinct lengths**, span 1.93 s | `≈ 1.16 + 1.605 × d` | **1.16 s** |
>
> Pooled residuals: −0.005, −0.007, **+0.065**, −0.052 — **largest |residual| 0.065 s.**
> **[M]** measurements, **[I]** the fit.
> ⚠️ **Stated absolutely on purpose:** measured against the provisional `sd`, that residual is
> comfortably inside `0.282` and **marginally outside `0.059`** — so *"within one sd"* would be a
> claim that flips with the unsettled denominator, which is [how the previous
> version of this sentence became false](#-the-experiment-that-closes-it--three-requirements-each-found-the-hard-way).
>
> ✅ **The two vantages turn out to be commensurable — tested without circularity.** Fitting the
> HA-side points **only** (`1.178 + 1.596 × d`) and then predicting the *excluded* on-camera point
> gives a residual of **−0.020 s**. ~20 ms, the same order as the measured path difference.
> ⚠️ **The obvious version of this test is circular** — quoting the residual from a pooled fit that
> *includes* the point being tested, which pulls the line toward it. **Hold the point out.**
> 🔑 **So the cross-vantage objection was right in principle and immaterial in practice.** Both are
> worth saying: the method was unsound *and* the number it produced was fine.
>
> 🔴 **Overlap: unresolved, leaning yes.** Floor **1.16–1.19 s** against a failure band of
> **1.17–1.30 s** overlaps at short clips — **if the failure band shares that vantage. Its
> provenance is [?] and it is now the entire question.** Not asserted here; one answer settles it.
>
> ⚠️ **Everything above ~2.1 s is extrapolation.** A 6 s clip is predicted near 10.8 s with nothing
> constraining it — which is why the wide-span series still matters even though the span
> requirement is partly met.

> ### ✅ Where the blind region actually lands — and why the honest type costs nothing
>
> The verifier's blind region is real, permanent, and **below everything this system plays:**
>
> | | |
> |---|---|
> | success enters the failure band | **d ≈ 5 ms** |
> | success clears the band ceiling | **d ≈ 86 ms** ⇒ 🔴 **blind region is `d < ~86 ms`** |
>
> | clip | typical elapsed | margin over the failure ceiling |
> |---|---|---|
> | ack chime, 0.170 s | 1.44 s | **+0.13 s** ⚠️ marginal |
> | shortest vendor clip, 0.78 s | 2.41 s | +1.11 s |
> | typical spoken reply, 0.864 s | 2.55 s | +1.25 s |
>
> 🔴 **Margins are given in SECONDS, not in σ — deliberately.** An earlier draft expressed them as
> 2.3σ / 19σ / 21σ using the replicated cluster's `sd = 0.059`. **That standard deviation is not
> trustworthy:** the *same cached clip* has since been observed at **2.55 / 3.51 / 2.58 s**. **[M]**
>
> The 3.51 s value is **16σ against `sd = 0.059`** — and **3.1σ against the pooled `sd = 0.282`.**
> ⚠️ **Quote both, and never the 16σ alone.** *16σ* is the correct way to say **"the old sd is
> wrong"**; it is **not** a property of the data, and a later reader who repeats it as *"we observed
> a 16σ outlier"* will have inherited the discredited denominator along with the number. 🔑 **A σ is
> a ratio — retracting the denominator changes every quantity built on it, including the ones that
> were used to argue the denominator was wrong.**
>
> 🔑 **A σ multiple is only as good as the variance estimate under it, and a tight sd from a small
> sample is exactly how a heavy tail hides.** The absolute margins survive; the confidence
> multipliers do not.
>
> ### ⚠️ The variance has a DIRECTION, and it flips the sign of "safe" per consumer
>
> 🔴 **Retracted in part 2026-08-10:** most of the apparent spread was [clip-mixing, not
> variance](#-corrected-2026-08-10-second-pass--read-before-any-timing-number-below), so *"the
> distribution is heavy-tailed"* does **not** stand. **What remains is one real, unexplained long
> play (≈1 in 13)** — and it is still *upward*. The reasoning below therefore holds for the
> excursion that survives, on a much smaller base of evidence than it was written for.
>
> Every observed excursion is **upward** — the device holds the port *longer* than typical, never
> shorter. **[M]** That is not neutral:
>
> | consumer | effect of an upward excursion |
> |---|---|
> | **Did it play?** (success vs failure band) | ✅ **safer** — a slow success moves *further* from the failure band |
> | **Timeouts, overlap margins, "wait N then speak"** | 🔴 **broken** — the device is still busy long after the predicted time |
>
> ✅ **So the tri-state typing survives this and is if anything better supported**: `unknown` below
> ~86 ms remains right, and everything played here clears the failure band by ≥0.13 s with the
> variance pushing the safe way. **An honest type is not a tax.**
>
> 🔴 **But anything that predicts *when the speaker will be free* is unsafe at any margin** — see
> [the prompt floor](button-and-push-to-talk.md), where a 38 % swing on identical input broke a
> fixed window. **The same measurement is reassuring for one consumer and disqualifying for
> another**, which is the [bound-or-total question](#-the-question-is-not-is-this-number-right--it-is-does-this-consumer-need-a-lower-bound-or-a-total) reappearing on the variance axis rather than the mean.
>
> ✅ **And the fix is not a bigger number — it is to stop predicting.** A margin computed from a mean
> is not *"safe if the model is right"*; it is unsafe regardless, **because the tail is what kills
> it and the tail is exactly what a mean discards.** Key on **observed completion**.

> ### ❌ REFUTED 2026-08-10 — the hypothesis below is kept as a worked example, not as a claim
>
> 🔴 **The excursion was NOT a collision.** It had **403.8 s of idle before it**, and the plays that
> genuinely followed another closely showed **no elevation.** **[M]** The hypothesis is preserved
> because **it was well-constructed and still wrong**, which is worth more than deleting it: it had
> a statistical pattern, a firmware mechanism, and a testable prediction — **and the test refuted
> it in one query, on data already held.**
>
> 🔑 **That is the argument for making a hypothesis predict something.** A story that explains the
> observations but forecasts nothing cannot be killed, and would still be in this document.
> ⚠️ **The semaphore remains real** — a serialisation mechanism that exists. It is **not** the
> explanation for any variance measured here.
>
> ### 💡 The hypothesis as it stood: **the tail may BE the overlap**
>
> **[I]** If a second `playaudio` **blocks** while the device is held — rather than failing — then
> the second call's elapsed time absorbs the remainder of the first hold. That single mechanism
> would explain all three properties of the excursions at once:
>
> | observation | explained? |
> |---|---|
> | every excursion is **upward**, never downward | ✅ a wait can only add time |
> | they are **occasional**, not systematic | ✅ only when two plays land close together |
> | magnitude **~+0.94 s** | ✅ the right order for a leftover hold |
>
> 🔑 **And the firmware supports it independently of the statistics:** `p2pcam` contains
> **`g_playaudio_mSem`** — a semaphore around the play path, found in the **archived** binary and
> **independently confirmed in the live unit's own `p2pcam`** (md5-verified against the running
> image), beside `playAudio %d %d %d %d`. **[S], two units, two extraction paths.**
> **A semaphore serialises;
> it does not reject.** So the *expected* behaviour of a concurrent call is precisely *"block, then
> run late"* — which is what the tail looks like.
>
> ✅ **Cheap test:** check whether the excursions correlate with plays that closely followed another
> play. **If they do, the failure mode is not a *missing* prompt but a *late* one** — better
> (nothing is lost) yet still bad (a person speaks into a delay) — **and it means overlap is already
> happening in production rather than merely being risked.**
>
> ⚠️ **Note what this would do to the numbers above.** If some excursions are collisions, they are
> not samples of *"how long a play takes"* at all, and the pooled `sd = 0.282` is a **mixture of two
> populations**. The fits would need the contaminated points excluded — **which is `RE-SCOPE, DON'T
> BIN` again**: the excursions would stop being noise and become *evidence about concurrency*.
>
> 🔑 **And note the regress this sits in.** `sd = 0.059` was retired for being computed from a sample
> that missed the tail. Its replacement, `0.282`, may be wrong for the opposite reason — computed
> from a sample that **includes a point belonging to a different population.** Same error class,
> third order: ⚠️ **a variance estimate is only as good as the assumption that its samples come from
> ONE population** — which is [gate 1](method.md) reappearing on the *population* axis rather than
> the measurement-path axis.
>
> ✅ **The reassuring part: no decision waits on this.** Both models give the same instruction —
>
> | model | why you still must not predict |
> |---|---|
> | heavy-tailed single population | no computed margin is safe |
> | tight population + collisions | collisions must be prevented **structurally**, not margined around |
>
> **So "key on observed completion" is settled regardless**, and nobody should read the open variance
> question as blocking it.
>
> ✅ **One test answers three things.** The two models predict *different* correlations — a heavy
> tail scatters excursions at random; collisions make them follow closely-spaced plays. So checking
> that correlation **discriminates the mechanism, repairs the variance estimate, and (if collisions
> are confirmed) makes the fits *tighter* rather than looser**, because the contaminated points come
> out. **It needs no camera time** — the timestamps already exist.

> ### ⚠️ A measurement error is not neutral about which mistake it encourages
>
> 🔴 **The dangerous artifact here was the narrow-span one.** A 2-point fit over a 0.286 s span put
> the floor at **1.66 s** and implied a **+0.36 s margin — "no overlap at any clip length."** That
> conclusion says *the verifier works everywhere*, so it invites **shipping a check that is blind
> exactly where it was trusted.** The better-founded fits say the opposite.
>
> ✅ **Whereas the cross-vantage artifact — floor ~1.16 s, bands overlap — pointed the same way the
> good data does**, and would have led to the conservative, correct behaviour.
>
> 🔑 **So sign the error, don't just flag it.** *"This estimate is unreliable"* is half a warning;
> the useful half is **which way it fails, and what it would talk you into.** An artifact that
> argues for caution costs far less than one that argues for confidence — and they are equally
> "uncertain."
>
> ⚠️ **Recorded because the first version of this very paragraph got the sign backwards** — it named
> the cross-vantage artifact as the dangerous one, which was exactly inverted, and it was caught in
> review before it was committed. **A warning about direction is itself a claim with a direction.**

> ### 🔑 Two lessons from getting this wrong, which outlast the numbers
>
> **1. A caution on the wrong axis reads exactly like diligence — which makes it worse than none.**
> The threshold *was* hedged: *"don't trust a 0.13 s gap from three samples, collect more."* That
> guards the **statistical** axis. The error was **systematic** — two measurement paths mixed — and
> **more samples would never have touched it.** 🔴 A visible caution on the wrong axis buys false
> confidence *and* looks like rigour to the next reader. **When hedging, name which axis the hedge
> covers, so the uncovered one stays visible.**
>
> **2. The verification flag was never a boolean-shaped quantity.** Returning `unknown` where the
> bands are too close is not a workaround for an untuned threshold — **it is the correct *type* for
> an instrument that has a blind region.** Once the type is right, `unknown` in that region is
> **permanent and correct**, not provisional; and no amount of calibration is owed. 🔑 **Choosing
> the wrong type turns a known limitation into a bug that can never be closed** — someone will keep
> trying to tune a threshold into a region where no threshold exists.
>
> ### 🔴 CORRECTED 2026-08-10 — the asymmetry is real, and it implies a **floor**, not a ratio
>
> This block previously said a fraction-of-duration bound — `elapsed > max(0.3, duration × 0.5)` —
> was *"safe rather than lucky"* because the failure path does not scale. **The asymmetry is right;
> the conclusion drawn from it was backwards.**
>
> The failure path is **fixed at ~1.17–1.30 s**. `duration × 0.5` **shrinks with the clip**, so it
> drops *below* the failure path for short clips — and the crossover is at **~2.4–2.6 s**:
>
> | clip | threshold | vs failure path (~1.3 s) |
> |---|---|---|
> | 0.5 s | 0.30 s | 🔴 **certifies silence as played** |
> | 1.0 s | 0.50 s | 🔴 **certifies silence as played** |
> | **2.088 s** | **1.04 s** | 🔴 **certifies silence as played** |
> | 3 s | 1.50 s | ✅ correctly rejected |
> | 10 s | 5.00 s | ✅ correctly rejected |
>
> 🔴 **2.088 s is the clip that was actually played.** Had that play failed silently, the one check
> whose entire job is separating *decoded* from *merely parsed* would have **endorsed the silence.**
>
> ✅ **The correct form: a failure signature that does not scale requires an ABSOLUTE FLOOR.** A
> ratio is precisely the shape that has none. Use `elapsed > max(FAILURE_CEILING, duration × 0.5)`
> with the floor set above the **measured** failure time — 2.0 s here, from 1.17/1.30 s rounded up.
> **[M]**
>
> ⚠️ **The failure time was observed twice, so it is a RANGE, not a number** — 1.17 s *and* 1.30 s,
> which is why the crossover above is a band (2.34 s from the first, 2.60 s from the second).
> 🔑 **Design against the upper end.** Anchoring on the lower observation is the same error as the
> one this block corrects, one order smaller: **a bound derived from the optimistic end of a range
> you have not noticed is a range.** Two observations of a "constant" are a sample.
>
> ⚠️ **Honest limit, recorded rather than smoothed:** for clips under ~1 s the signal **cannot
> discriminate at all** under the proportional overhead model — a real play would land near the
> floor and read as failed. **The fix for a short clip is a longer clip, not a lower floor.**
>
> ### 🔴 UPDATED with the second data point — the bands **overlap**, and no floor fixes that
>
> ⚠️ **Softened 2026-08-10 with the fit it rested on.** The numbers below come from
> `total ≈ 1.16 + 1.61 × duration`, which is [not publishable as a
> fit](#️-but-that-fit-is-not-publishable-and-the-reason-is-the-same-error-one-level-up) — so treat
> the table as **[I] illustrative of the shape**, not as measured values. **What survives
> independently is the shape itself**: the failure time does not scale, a success does, so **the
> margin shrinks as the clip shortens and vanishes somewhere.** Where it vanishes is unmeasured.
>
> With that fit, the **success floor would be ~1.16 s** against a **failure band of 1.17–1.30 s**,
> crossing at **≈ 0.089 s**:
>
> | clip | predicted success | margin over the failure ceiling |
> |---|---|---|
> | 0.05 s | 1.24 s | 🔴 **−0.06 s — a success finishes FASTER than a failure** |
> | 0.17 s | 1.43 s | **+0.13 s** — *equal to the failure band's own spread* |
> | 0.5 s | 1.96 s | +0.66 s |
> | 1.0 s | 2.76 s | +1.46 s |
>
> 🔑 **There is a clip length below which no threshold can work** — where a success finishes faster
> than a failure — and just above it the margin equals the noise. **[I]** on the exact boundary
> (~90 ms is from the unpublishable fit); **[M]** on the qualitative claim, because the 0.17 s
> margin of **+0.13 s equals the failure band's own spread**, measured.
>
> **This is not a threshold needing tuning — it is a region where the instrument has no
> resolution.** More failure samples cannot rescue a clip that is too short; only a longer clip can.
>
> ✅ **So the rule has two parts:** a **duration-dependent** threshold, **and a minimum clip length
> below which the verifier returns `unknown` by construction.**
>
> ⚠️ **And the trap that makes this worth a section:** short **ack / chime / beep** clips are exactly
> the ones a system plays most often and most wants to verify — **and exactly the ones this check
> can never verify.** A verifier that reports `false` there sends someone to debug a working
> speaker.
>
> ### 🔑 The question is not "is this number right" — it is **"does this consumer need a lower bound or a total?"**
>
> This is the generalisable lesson and it was learned the expensive way. When this caveat was first
> written it warned against building a brittle **assertion** on the one data point. The assertion
> was already a lower bound and was fine. **The bug was in the *timeout*** — `duration + 8`, which
> is a *total-predictor* — so under the proportional model **any clip beyond ~7 s would be reported
> FAILED while the audio was still playing.** And since the natural response to a failed play is a
> retry, **the real-world symptom is the camera saying it twice.**
>
> 🔴 **Same measurement, two consumers, only one of them safe.** A timeout does not look like an
> assertion, which is exactly why it escaped a review aimed at assertions. **Classify every consumer
> of a one-point measurement as *bound* or *total*, and write which one it is next to the number.**
> Fixed to `3 × duration + 10`, which covers both models.
>
> ### 🔑 …and then a second question, because classifying correctly is not enough
>
> **A bound is not automatically safe.** The check above *was* correctly classified as a bound, the
> genuine total-predictor *was* found and fixed — **and the bound was still broken**, for the reason
> in the correction above. So there are two questions, not one:
>
> 1. **Bound or total?** A total built on one measurement will be wrong at other inputs.
> 2. **Which way does the bound scale, relative to the thing it must exclude?** A threshold
>    proportional to the *expected* value **crosses below a fixed failure signature at small
>    inputs.** Non-scaling failure ⇒ **absolute floor**. Scaling failure ⇒ ratio.
>
> ### ⚠️ And the review lesson, which is the uncomfortable one
>
> 🔴 **The broken bound was wrong in the exact range in use** — the worst place for a confident
> claim to be wrong, because **nothing routine ever exercises the range where it holds.**
>
> It also survived **two** reviews: one aimed at the assertion (which correctly found the timeout),
> and one that checked 10 s clips, where the ratio happens to work. **Both reviewers checked the
> long-clip case; neither checked the short one — because both were imagining the same failure,
> "long clips break."**
>
> 🔑 **Two reviews that share a mental model of the failure are one review.** Independence is not
> about who does the checking, it is about **whether the checks can fail in different directions.**
> When re-checking a threshold, deliberately test the *small* input as well as the large one: the
> boundary you are not imagining is the one that is wrong.
>
> ### 🔴 Why it got past the reviewer: **the wrong inference arrived wearing the reviewer's own argument**
>
> The broken claim was built from the reviewer's *own* observation — *"the failure path does not
> scale"* — handed back with the conclusion inverted. **It read as agreement, so it was published
> without being checked**, by the same person who had checked that source's arithmetic on a
> different claim an hour earlier.
>
> 🔑 **Agreement is the cheapest possible disguise for an error, because it recruits the reviewer's
> own confidence against them.** And note which class slipped: the *numeric* claims got checked; the
> *reasoning* claim did not. **That is backwards.** A wrong number usually looks wrong. A wrong
> inference looks like insight — and a wrong inference that echoes your own point looks like being
> agreed with.
>
> **Operationally:** when a conclusion is drawn *from something you said*, that is a reason to check
> it harder, not a reason to trust it.
>
> **One 6–10 s clip closes this** — it settles fixed-vs-proportional *and* supplies the second point
> the [`Gain(Out)` grading question](#-still-open) needs. Cheapest open measurement on this page.

> ### ⚠️ Recorded honestly: this repo has been wrong about "the speaker made a sound" twice
>
> Two earlier confirmations of audio-out were withdrawn — see the README's audio section. The
> failure mode was never the request; it was **attributing a heard sound to the device under
> test**. What settles it is *source attribution* (ear at the unit) plus a *time anchor* (sound
> falls inside a window in which something was transmitted). The `playaudio` confirmation rests on
> the same standard as the accepted `818` one: JP at the unit. **If you re-verify, re-verify the
> attribution, not the status code.**

### The parameters are not fully mapped

The handler's neighbouring strings are `para`, `name`, `mode`, `file`, `filepath`, plus a log line
`#%s file %s sec %d mode %d` and a separate `/tmp/VOICE/%s` formatter. **[S]**

**[I]** That suggests `file=` (absolute path) is one of several accepted forms, with a `name=`
variant resolved under `/tmp/VOICE/`, and optional `sec` / `mode`. **Only `file=` with an absolute
path is measured.** Do not publish the others until one is exercised — on this firmware family a
`200` means *parsed*, not *honoured*.

---

## 🔴 This refutes the repo's "`:8001` is exactly two endpoints"

[vendor-api.md](vendor-api.md#-retracted-2026-08-09-the-whole-api-is-two-endpoints) carried
**"4826 paths fuzzed, exactly two exist" [M]**. The fuzz result was real; the universal claim drawn from it was not.
**`playaudio` is a third**, and the binary's dispatch string table holds **42 candidate tokens**,
of which exactly **three** are confirmed to work. The corrected table now lives in
[vendor-api.md](vendor-api.md#-retracted-2026-08-09-the-whole-api-is-two-endpoints).

🔑 **The lesson is the useful part: 4826 guessed paths lost to one `cat` of a vendor script.**
`playaudio`, `buleled`, `ircut_only`, `testdualsensor` are not dictionary words and no wordlist
was ever going to contain them. **The device was carrying the endpoint list the whole time** — in
`/bak/auto_test.sh`, and in `p2pcam`'s own `.rodata`. On a platform where you already have the
firmware, **enumerate from the binary, not from SecLists.**

> ### ⚠️ And the counter-lesson, which this same script supplies
>
> `auto_test.sh` also calls **`cgi_cmd 'redled?mode=on'`** — and **`redled` does not exist as a
> string anywhere in `p2pcam`** (exact-match grep, zero hits; `buleled`, `redinfra`,
> `testredled` and `testblueled` all hit). **[S]**
>
> **So the factory script calls at least one endpoint the firmware does not implement.** A vendor
> script is a *lead*, not a contract. Every path mined out of it needs the same treatment
> `playaudio` got: present in the binary **and** confirmed by effect. This page's own method
> contains its own control, which is the only reason the `playaudio` claim is worth more than the
> `redled` one.

---

## ❌ Why a standalone ALSA player cannot work here

**`p2pcam` owns both ALSA devices exclusively** — `pcmC0D0p` (playback) and `pcmC0D0c` (capture)
are held open for the life of the process. A second writer gets a busy device. **[M]** (measured
on the live unit this session; not re-derived from the archive).

Corroborating, from the archive: **[S]**

* `p2pcam` is linked against `libasound` and drives it directly — `snd_pcm_hw_params_set_format`,
  `set_rate_near`, `set_channels`, `snd_pcm_drain`, `snd_pcm_drop`, `snd_pcm_close`.
* 🔑 **And `libasound` is not where a normal program would find it.** It is unpacked at boot to
  **`/tmp/libasound.so.2`** (from `/bak/sensors/libasound.so.2.lzma`) and is **off the loader
  path** — so even an ALSA binary you brought yourself needs `LD_LIBRARY_PATH=/tmp` before it can
  load. **[M]** (This is also what made `amixer` look empty — see the volume section.)
* **busybox on these units has no `aplay`, no `arecord`, no `speaker-test`** — full applet list
  from the flash dump contains none of them.

**So there is exactly one speaker path, and it runs through the process that already owns the
device.** The CGI is not a convenience wrapper over ALSA; it is the *only* door. **[M]**

🔑 This is the same shape as the rest of the platform: **the capability is real, and it is
reachable only through the vendor's own surface.** Compare day/night, AI detection and two-way
talk, all of which are vendor-channel-only.

---

## ❌ No RTSP / ONVIF backchannel — do not plan around one

Already measured and recorded in [onvif.md](onvif.md) and the README: ten ONVIF audio-output
operations decline, the SDP is **`recvonly`**, and the RTSP backchannel `Require` header is
**answered `200` and silently ignored** where RFC 2326 mandates `551`. **[M]**

🔴 **Consequence for Home Assistant: go2rtc / WebRTC two-way audio cannot drive this speaker.**
The "talk" button in a WebRTC card has nothing to connect to. **Use the CGI.** A `200` on the
`Require` probe is the exact trap this firmware family specialises in — it looks like the
backchannel negotiated.

---

## ✅ Microphone — it is the RTSP audio track

```
rtsp://<cam>:554/0/av0     1080p  H.265 + pcm_alaw (G.711 A-law), 8000 Hz, mono, 40 ms ptime
rtsp://<cam>:554/0/av1     640×360 H.265 + THE SAME AUDIO TRACK
```

Always on, no auth, no mute control found. **[M]** The mic needs no vendor channel — it is simply
the second track.

✅ **Use the substream for mic-only work.** `/0/av1` carries an identical `pcm_alaw / 8000 Hz /
mono / 64 kb/s` track alongside 640×360 video — **the same audio at 1/9 the pixels.** **[M]** (both
probed with `-rtsp_transport tcp`). You do **not** need to pull 1080p to get the microphone, and
[the substream is the better stream on these units anyway](../README.md#specifications). See [driving-the-camera.md](driving-the-camera.md) for the vendor-channel audio
frames, which are a *different* source from this track.

---

## 🔑 The audio format the device actually plays

**Measured from the vendor's own clips**, extracted from `/bak/VOICE.tgz` in the flash archive:

```
RIFF (little-endian) WAVE, ITU G.711 A-law, mono, 8000 Hz     — all 11 clips
```

**[M]** (on the archived artifact). This is the same coding as the microphone track and as the
vendor P2P audio channel — **8 kHz mono A-law is the platform's native voice format throughout.**

The player dispatches on **file extension**, with `file_type` / `audioType` selected from: **[S]**

```
.amr    .g711a    .alaw    .g711_alaw
```

⚠️ **`.wav` is not in that list**, yet `.wav` is what the vendor ships and plays. **[I]** `.wav` is
the default branch and the listed extensions select *raw/headerless* alternatives. Decoding runs
through `avcodecPlayAudioFile`, so **[I]** other formats may well decode — **untested, and worth
one experiment before any HA design commits to a transcode.**

**Practical rule until that experiment happens:** render to **RIFF WAVE, G.711 A-law, 8 kHz,
mono**. That is the one format the device is *observed* to play.

---

## ⚠️ `/tmp/VOICE` is a tmpfs — anything you push there dies at reboot

From `/bak/start.sh`: **[S]**

```sh
tar -xvf /bak/VOICE.tgz -C /tmp        # line ~414, every boot
```

So `/tmp/VOICE/` is **unpacked fresh from `/bak/VOICE.tgz` on every boot**. A clip uploaded to
`/tmp/VOICE/` plays fine and is **gone after a power cut** — which on these cameras is not a rare
event.

**The vendor's own persistence path exists and does not require hand-remounting `/bak`:** **[S]**

```sh
if [ -s "/home/VOICE.tgz" ]; then          # start.sh ~line 256
        cp /home/VOICE.tgz /bak/VOICE.tgz   # md5-verified, retried
        rm -f /home/VOICE.tgz
fi
```

Drop a replacement archive at **`/home/VOICE.tgz`** (`/home` is `rw`) and the next boot promotes
it into `/bak` with an md5 check, then deletes the staging copy. **This is the vendor's own
idiom**, the same shape as the `hwcfg.ini` / `image.ini` / `ptz.cfg` patch paths.

> ⚠️ **Untested here.** It is read from `start.sh`, not exercised. It writes to `/bak`, so it is
> a flash write on a device whose firmware-flash trigger lives in `p2pcam`'s **exit** path — read
> [imaging-controls.md](imaging-controls.md) and `notes/` before using it. **For TTS, you do not
> need it at all: render to `/tmp/VOICE/` and accept that it is ephemeral.**

> ### 🔴 RETRACTED 2026-08-10: "`/home` is `rw`, so use it for a persistent clip library"
>
> **`/home` is far too small, and it is not empty space — it is the unit's provisioning state.**
>
> | | |
> |---|---|
> | `/dev/mtdblock4` on `/home` | **384.0 K total, ~156.0 K free** **[M]** |
> | What lives there | `devParam.dat`, `extraParam.dat`, `wpa_supplicant.conf` — **the unit's identity and WiFi config** |
> | 156 K as audio | **~19 seconds** of 8 kHz A-law, total |
> | `VOICE.tgz` itself | **189,121 bytes ≈ 185 K** — 🔴 **larger than the free space** |
>
> 🔑 **So the vendor staging path above may not even fit.** Dropping a replacement `VOICE.tgz` in
> `/home` needs ~185 K free and the measured unit has ~156 K. **Check `df` before trying it**, and
> understand that filling `/home` competes with **the camera's own writes to its provisioning
> files** — on a device this repo already documents as [deleting its own WiFi config](provisioning.md).
>
> ✅ **The 384 K figure is independently corroborated**: the archived flash layout gives mtd4
> (`home`) as `0x60000` = exactly 384 KiB. **[S]** Two units, two methods, same number.
>
> **Use `/tmp` for clips.** It is a tmpfs with ~28.5 M free **[M]**, it self-heals on reboot, and it
> costs no flash wear. ⚠️ tmpfs shares RAM with the running system, **so any cache there needs a
> size cap** — an unbounded TTS cache on a 64 MB device is a slow memory leak.
>
> ⚠️ **And a second reason to stay out of `/home`: the vendor is already writing there.**
> `p2pcam` checkpoints `/home/reboot.time` on a **~20-minute cadence [M]** as part of its
> [self-reboot schedule](#-a-live-gainout-change-is-undone-on-a-schedule--the-camera-reboots-itself).
> That is continuous flash wear on a 384 K partition holding `wpa_supplicant.conf` and
> `devParam.dat` — **none of it ours, none of it stoppable**, but it means **anything we add to
> `/home` competes with a writer we do not control**, on the partition whose loss costs a physical
> visit.

### 🔴 The clip set differs per unit — two units, two disjoint answers

| Unit | What is actually there |
|---|---|
| Archived dump, `VOICE.tgz` **[S]** | **11 clips** — `AddSuccess`, `ConnectFail`, `NoId`, `PasswordError`, `Reset`, `RouterConnect`, `ServerConnect`, `UpgradeSuccess`, `WaitWifiConfig`, `WiredAdd`, `WiredConnect`. ⚠️ **no `alarm.wav`** |
| Live unit, `/tmp/VOICE/` **[M]** | **exactly 2** — `Reset.wav` and 🔴 **`alarm.wav`** (the siren). The 11 above are **not** extracted here |

🔑 **The two sets barely overlap, and the vendor's own example path exists on one and not the other.**
`p2pcam` references far more clip names than any unit ships. **Always `ls /tmp/VOICE/` on the actual
camera before hardcoding a path** — and note that the one clip most likely to be present is the one
you least want to fire. See the siren warning above.

---

## 🔑 The shell surface — check `busybox --list`, never POSIX

Anything that stages a clip runs shell commands on the camera, and **this busybox is missing
applets you will absolutely reach for.**

| Absent | Present |
|---|---|
| 🔴 **`stat`, `wc`, `cut`, `pidof`, `timeout`, `diff`, `setsid`, `nohup`, `dirname`, `basename`** | `ls`, `awk`, `md5sum`, `find`, `sed`, `grep`, `head`, `tail`, `sort`, `tr`, `dd`, `df`, `date`, `touch`, `mkdir`, `xargs`, `seq`, `which`, `lsof`, `top`, `free`, `telnetd` |

✅ **Every entry above verified against the archived applet list, and the absences also observed on
the live unit — two units, agreeing.** **[M]/[S]** So this is a firmware-family property, not a
per-unit quirk.

> 🔴 **`which` LIES here, and that is why this list took ten separate discoveries.** The applets are
> **dangling symlinks into busybox**, and `which` reports success for a symlink that resolves to
> nothing. **[M]** So each missing applet was found the same way — by running it and reading a
> failure — instead of once, by listing them.
>
> 🔑 **Check `busybox --list`, never `which`, and never POSIX.** This is the same *verify the
> instrument* failure as [`amixer` reporting no mixer controls](#-why-bare-amixer-said-there-were-none--a-tool-failure-not-a-device-fact)
> — a tool answering confidently about something it cannot actually see. More toolchain traps of
> this class are collected in `dev/README.md`.

⚠️ **`dirname` and `basename` are both gone**, which is worse than it looks: they are the two
applets a shell script reaches for when handling *paths*, which is exactly what an upload/staging
script does. And `timeout` being absent means **there is no easy way to bound a hung command
on-device** — the wrapper has to live on the calling side.

> ### ⚠️ `stat` is a trap with teeth, and it is the same trap as the mixer one
>
> **`stat -c %s <file>` fails to STDERR while still producing empty stdout.** A caller that reads
> stdout sees `""` and concludes **"file absent"** — so a size-based upload cache **never hits**,
> re-pushes every clip forever, and **every individual operation still reports success.** Nothing
> errors. It just quietly does the slow thing.
>
> 🔑 **This is the `amixer` near-miss again in a different costume**: a *missing tool* and an
> *absent thing* produce the same-looking nothing, and the nothing looks like a fact about the
> device. Use `ls -l` + `awk` for sizes, and **check every remote command against
> `busybox --list` rather than against what POSIX says exists.**

### ⚠️ The SSH access surface is INSTALLED, not stock — scope this carefully

The units this project drives carry hooks JP installed. **Stock firmware does not have them**, and
the archived dump proves the difference: **[S]**

| | Hook-carrying unit **[M]** | Stock archived unit **[S]** |
|---|---|---|
| `/root` | **bind mount of `/bak/root`** (`mount -o bind /bak/root /root`) | ❌ no bind mount anywhere in `start.sh` |
| `/bak/custom_pre_init.sh` | present, carries the hook | ❌ absent — stock has only `custom_init.sh` (GPIO setup) |
| dropbear `:2222` block | **3 copies** (start.sh) + 1 in `custom_pre_init.sh` | **exactly 1 copy** |
| `telnetd :2323` recovery | present | ❌ absent |

**Three consequences, each of which has a sharp edge:**

* 🔴 **`authorized_keys` physically lives on the `ro` jffs2 boot partition** (`/bak/root/.ssh/`),
  because `/root` is a bind mount. **Adding an SSH key is a `/bak` FLASH WRITE** — remount rw,
  write, `sync`, remount ro — on a device whose firmware-flash trigger sits in `p2pcam`'s exit path.
* ✅ **You can rehearse the whole change with ZERO flash writes**: bind-mount a `/tmp` copy over
  `/root`, verify the key works, then commit for real. **This is the pattern to use** — it converts
  an irreversible flash write into a dry run. **[M]**
* ⚠️ **The hook installer is not idempotent.** Three copies of the dropbear block have already
  accumulated where stock has one. It is harmless — later dropbears just fail to bind `:2222` — but
  **a fourth copy is one re-run away**, and "harmless accumulation" is how a file becomes
  unreadable. Fix the installer before running it again.

**Recovery net if SSH is ever lost:** the unauthenticated `busybox telnetd` on **`:2323`** — on
hook-carrying units only. 🔴 That is also an *unauthenticated root shell on the camera VLAN*; it is
a deliberate rescue hatch, not a feature, and it belongs in the [security](security.md) picture.

### 🔑 SSH key type: use **ECDSA (nistp256)**

Dropbear `2016.74` **does accept ECDSA user keys** — measured from OpenSSH 10.3p1. **[M]**

This is worth stating plainly because [root-access.md](root-access.md) correctly records that
**ed25519 user keys are unusable** on this dropbear, which leaves the impression that SHA-1
`ssh-rsa` is the only option. **It is not** — and `ssh-rsa` is a **time bomb**: OpenSSH has disabled
it by default since 8.8 and keeps deprecating it further, so an `ssh-rsa` channel **works today and
dies silently on a client upgrade**, with the failure landing on whatever depends on it.

**Prefer ECDSA for the fleet.** ✅ It is the only choice here that is both accepted by the device
today and not scheduled for removal by the client.

---

## ✅ Volume — SETTLED: it is the ALSA simple mixer, `Gain(Out)`, 0–73

**Speaker volume is an ordinary ALSA simple-mixer control.** **[M]**

| | |
|---|---|
| **The control** | `Gain(Out)`, **range 0–73, 1 dB per step**, observed at **42** |
| **How to see it** | `LD_LIBRARY_PATH=/tmp amixer scontents` — **9 simple controls** appear |
| **Who drives it** | `p2pcam`, via `snd_mixer_selem_set_playback_volume_all`, using the same `/tmp` lib (confirmed in `/proc/<pid>/maps`) |
| **When** | `hwcfg.ini`'s value is applied **once at `p2pcam` start** — but see below: **`p2pcam` does not re-apply it at playback**, so a live change sticks |
| **The scale** | 🔑 **exact and linear: `value = dB + 25`.** So `0` = **−25 dB**, `42` = **+17 dB**, `73` = **+48 dB**. 74 steps of 1 dB **[M]** |
| **HTTP verb?** | ❌ **None.** There is no volume endpoint on `:8001` — ⚠️ *"no live volume"* is therefore wrong; **"no live volume over HTTP"** is right |

### ✅ It IS a live control — measured, and it survives a play

```sh
LD_LIBRARY_PATH=/tmp amixer -c 0 sset 'Gain(Out)' 8      # 42 -> 8
```

* Took effect **immediately**, read back `Playback 8 [11%] [-17.00dB]`. **[M]**
* 🔑 **Still `8` after a real clip decoded** — so `p2pcam` applies its boot-time value at *start*
  and **does not re-apply it per playback**, even though it owns that mixer element. **[M]**
* `p2pcam` was **not** restarted (same pid throughout). **[M]**

> **This upgrades an earlier `[I]` on this page to `[M]`, and corrects a conclusion that was too
> strong.** From *"`hwcfg.ini` is read only at `p2pcam` start"* plus *"no HTTP volume verb"*, the
> natural inference was **"there is no runtime volume control."** There is — it just isn't reachable
> over HTTP. 🔑 **Two true premises, one false conclusion**: both premises were about *the paths
> we had enumerated*, and the mixer was a path nobody had asked about. Same family as the absence
> claims elsewhere on this page.

**The control ladder — and you need BOTH ends of it:**

| | Control | Live? | Durable? | Notes |
|---|---|---|---|---|
| 1 | **`amixer` `Gain(Out)`** | ✅ **yes, 74 steps, no restart** | 🔴 **NO** | **Use for changing the level now.** Needs `LD_LIBRARY_PATH=/tmp` |
| 2 | `voice_volume` in `/bak/hwcfg.ini` | ❌ boot-only | ✅ **yes** | **Use for the level you want to LIVE at.** Costs a flash write |
| 3 | HA-side file gain | ✅ yes | ✅ yes | Unverified here, and [a compressor defeated it on a different platform](#ha-side-amplitude-scaling--now-a-fallback-not-the-plan) |

> ### 🔴 A live `Gain(Out)` change is UNDONE on a schedule — the camera reboots itself
>
> **This firmware reboots itself deliberately, and not rarely.** `p2pcam` contains
> `silent_reboot_time = %u`, `silent_reboot_check_cnt = %d`,
> `ipc silent_reboot_time hout:min= %d:%d`, `wd time[%u] > reboot_time[%u], reboot!` and
> `/home/silent_reboot` — **a scheduled "silent reboot" with an hour:minute target**, checkpointed to
> `/home/reboot.time` so it survives a power cut. **[S]** (corroborated on two units; an unattended
> reboot has been observed in the wild **[M]**). `factory_tool.sh` clears **five** different
> `no_*_reboot_time` keys, and the binary also self-reboots on `%s is down, reboot!` and
> `4g not work. Now reboot!` — **so a scheduled reboot is one of several self-restart paths.**
>
> 🔑 **Consequence for volume: every reboot re-applies `voice_volume` from `/bak/hwcfg.ini`.** So an
> ear-calibrated `amixer` level is **silently reverted on a cycle nobody is watching** — it will
> sound right today and wrong tomorrow, with nothing in any log connecting the two.
>
> ✅ **So the earlier framing on this page — "a slider needs no flash write" — is true but
> incomplete.** It needs no flash write *to take effect*. It needs one **to still be true after the
> camera reboots itself.** ⚠️ **Set the level live to find it; write `voice_volume` to keep it.**
>
> 🔑 **The general shape, worth carrying:** *"boot-only"* sounds like *"rarely applies"* — **but only
> on a device that rarely boots.** This one reboots on a schedule, which quietly turns the
> boot-time value into the value the device actually lives at. **Check how often a device restarts
> before deciding a boot-time setting is the weak one.**

> ### 🔴 The consequence for any UI: **a slider and the hardware silently diverge across a reboot**
>
> A controller that reads the device's gain **when the controller starts** — rather than when the
> *camera* starts — will keep displaying the last value it read. After a self-reboot the hardware
> reverts to `voice_volume` while **the slider still shows the ear-approved number.** **[M]**
>
> 🔴 **The only symptom is "it sounds wrong", next to a control that looks perfectly right.** Nothing
> errors. Nothing logs. The UI is not merely stale — **it is actively asserting a value that is no
> longer true.**
>
> ✅ **The fix, and the principle under it: re-assert INTENT on every reconnect.** The controller —
> not the camera — is the record of what the user *wanted*, and it survives the reboot that clears
> the device. So on every reconnect, **push the intended level back onto the mixer** rather than
> reading the device and believing it.
>
> ⚠️ **Do it unconditionally, not cleverly.** Because [a scheduled reboot is only one of several
> self-restart paths](#-a-live-gainout-change-is-undone-on-a-schedule--the-camera-reboots-itself),
> **you cannot reason about *when* recovery is needed — only that it will be.** Detecting reboots is
> strictly harder than just re-asserting every time, and it fails in the direction of silence.
>
> 🔑 **Two failures that share a trigger should share a recovery.** The reboot takes out the volume
> *and* anything staged in `/tmp` at the same moment. Recovering them as separate concerns means
> fixing one, shipping, and leaving the other — **so make the reconnect one event that restores
> everything the reboot removed.**
>
> ✅ **Rank the steps inside it by failure class, not by order of discovery:** a volume that fails to
> re-assert is a **degradation**; a control path that fails to restore is an **outage**. Best-effort
> the former so it can never block the latter.

⚠️ **Still unestablished: whether the 74 steps are *audibly* graded**, or distinguishable
neighbour-to-neighbour. A dB scale that reads linear is not proof the DAC delivers it linearly.
**Verify by ear before exposing all 74 to a user.**

`voice_volume` / `talk_volume` in `/bak/hwcfg.ini` are the *persisted inputs* to that control, not
a separate mechanism. **`TCI_CMD_SET_VOLUME` is the cloud/vendor channel, not the mechanism** —
it is a way of asking, not the thing that moves the gain. **[M]**

### 🔑 Why bare `amixer` said there were none — a tool failure, not a device fact

**`libasound` is not on the loader path.** It lives at **`/tmp/libasound.so.2`**, unpacked at boot
from `/bak/sensors/libasound.so.2.lzma`. So a bare `amixer` cannot load its own library and
reports nothing — **and "no simple controls" is exactly what a working `amixer` on a device with
no mixer would also print.** One `LD_LIBRARY_PATH=/tmp` turns that nothing into nine controls.
**[M]**

> ⚠️ **This is a `method.md`-class near-miss, and it is why the tension was logged instead of
> resolved.**
>
> **A missing library and an absent capability produce the same-looking nothing.** The earlier
> draft of this page had `[S]` evidence that `p2pcam` calls the simple mixer and `[M]` evidence
> that `amixer` showed no simple controls — and the tempting move was to pick the tidier story and
> conclude the ALSA path was dead code, with `TCI_CMD_SET_VOLUME` as the "real" control. **That
> conclusion would have been wrong, and it would have read as measured.**
>
> 🔑 **Recording it as an unresolved contradiction cost one command to kill.** Publishing it as a
> resolution would have cost however long it took someone to trip over it. **When two sources
> disagree, the disagreement is the finding — the failure mode is resolving it by preference.**
> Related: a tool that reports emptiness is claiming an absence, and [absence claims on this
> platform have a bad record](vendor-api.md#-retracted-2026-08-09-the-whole-api-is-two-endpoints).
> **Verify the instrument before you believe the emptiness.**

### What this means for changing the volume

* 🔴 **A persistent change needs a reboot.** `voice_volume` lives in `/bak`, which is mounted `ro`
  and needs the `mountBakRW` remount to edit; the value is only consumed **at `p2pcam` start**, and
  `p2pcam` is boot-time-only — its exit `umount`s `/p2pcam` and runs the **firmware-flash check**.
  So "restart the service" is not available here. **[S]/[M]**
* ✅ **A live change needs no flash at all — CONFIRMED.** `LD_LIBRARY_PATH=/tmp amixer -c 0 sset
  'Gain(Out)' <n>` takes effect immediately and survives playback. **[M]** **So an HA volume slider
  needs no flash write, no reboot and no `/bak` remount — only a shell.** ✅ **Nobody needs to
  remount `/bak` to change the volume**; do that only to change the *boot default*.
* ⚠️ **The key may be absent entirely.** The archived unit's `/bak/hwcfg.ini` is **nine bytes** —
  `[config]` and nothing else, **no `voice_volume` at all** — so the firmware has a built-in
  default and *absence is not zero*. Anything reading that file to display a volume must handle the
  missing key. **[M]**

### ⚠️ Still open: the `voice_volume` → `Gain(Out)` mapping

The mapping rests on **a single point**: `voice_volume = 6` alongside `Gain(Out) = 42`. **[M]**
**[I]** the simplest fit is `×7` (and `10 × 7 = 70` sits just under the 73 ceiling, which is
suggestive but not evidence).

**One point is a coincidence, not a curve.** The confirming test is a second point: change
`voice_volume`, restart `p2pcam`, and read `Gain(Out)` back — **a reading of `14` confirms** the
linear fit ( **[I]** consistent with `voice_volume = 2` ). Until that runs, **do not publish a
conversion formula**, and do not assume `0` is mute rather than the bottom rung.

⚠️ **`talk_volume = 8` is not mapped at all.** It plausibly drives one of the other eight simple
controls — which one is unknown. Do not assume it is the same ladder.

### HA-side amplitude scaling — now a fallback, not the plan

Rendering the clip quieter still works and touches nothing on the device, but **it is no longer the
obvious route**: there is a real hardware gain control, and it is the one the firmware itself uses.
Prefer `Gain(Out)`. Keep file-side scaling for *relative* trims within a clip.

⚠️ **And one thing to rule out before trusting it, borrowed as a *question*, not as a finding.** On the
[Anyka camera](../anyka3918-gc1084-camera/) — **a different platform, whose behaviour does not
transfer here** — that exact approach failed silently: an always-on look-ahead compressor
normalised a 10.3 dB file-side cut straight back up, inaudibly. **Nothing establishes that this
Augentix part does the same, and nothing establishes that it doesn't.** The transferable item is
the *test*, not the result: **verify by ear, never by the file's dBFS.**

---

## 🔴 Identity: key on the real MAC, never the ONVIF `unique_id`

Anything that registers a camera-shaped device in HA must key on the **per-unit `wlan0` MAC**
(`/sys/class/net/wlan0/address`, or the DHCP reservation / local cloud `/api/devices`).

**Two physically distinct 57.x units report the IDENTICAL ONVIF `unique_id`**, unchanged across a
power-cycle. **HA does not error on a duplicate — the second device silently TAKES OVER the
first.** You add a speaker entity and a camera disappears, with nothing in any log. Full detail in
[home-assistant.md](home-assistant.md) and the README. **[M]**

This applies to a speaker `media_player` exactly as it applies to a camera entity. **A new entity
type is a new chance to make the same mistake.**

> ### ⚠️ Scope note for HA: on a **YAML platform**, `DeviceInfo` is inert
>
> **Measured:** a YAML-platform entity's registry row has **`device_id: None`**. A YAML platform
> has no config entry, and HA only creates a **device** row for an entity whose platform carries
> one — so `DeviceInfo` / `CONNECTION_NETWORK_MAC` on such an entity **does nothing**. **[M]**
>
> ✅ **The safety property still holds**, because `unique_id` is derived from the real MAC and that
> is what HA de-duplicates on. **But "MAC-keyed in the device registry" would be an overclaim** —
> there is no device row to key. **A real device row requires a config flow.**
>
> 🔑 The rule above is unchanged; only the *mechanism* is narrower than it looks. Setting
> `DeviceInfo` and assuming it protects you is exactly the sort of "configured, therefore working"
> reasoning [this repo keeps having to unlearn](method.md).
>
> ⚠️ **Second consequence of the same fact — and this one is a COORDINATION cost.** No config entry
> means nothing to reload: a code change to the component takes effect **only on a FULL HA restart**.
> A YAML reload does not reload custom-component Python. **[M]** — `custom_components/icam365/`
> carries no `config_flow.py`.
>
> 🪤 **The hazard is the label, not the restart.** *"HA-side, no camera window needed"* is **true
> about the camera and false about the interruption** — a restart stops the user's taps exactly as
> restarting the on-camera agent does. 🔑 **"No camera risk" and "no coordination cost" are two
> separate claims, and the first is the one that talks you out of the window.** A label that is
> accurate on one axis lulls you on the other.

---

## Home Assistant integration shape — a **native** icam365 `media_player` **[I]**

**Every element of this design comes from measurements on this page**, and the whole audio path is
native to this platform: **`:8001/playaudio`**, a WAV staged in **`/tmp/VOICE/`**, **`voice_volume`**
in `/bak/hwcfg.ini`, and the **RTSP track** for the microphone.

```
tts.speak  →  media-source:// id  →  resolve to URL  →  fetch
           →  render to RIFF WAVE / G.711 A-law / 8 kHz / mono   (§ the format section)
           →  stage at <cam>:/tmp/VOICE/<hash>.wav                (⚠️ transport unsolved — below)
           →  GET http://<cam>:8001/playaudio?file=/tmp/VOICE/<hash>.wav
```

**Why a `media_player` entity and not a `script`** — this one is a *Home Assistant* constraint, not
a camera one: `tts.speak` and assist pipelines can only target a `media_player`. A `shell_command`
plus a script can already make the camera talk; it just cannot be selected as a TTS target.

Entity shape: `MediaPlayerEntityFeature.PLAY_MEDIA | MEDIA_ANNOUNCE | VOLUME_SET`. **The volume
control is real and identified** — ALSA `Gain(Out)`, 0–73, 1 dB/step. ⚠️ Two caveats before the
slider ships: **setting it live is untested** (`[I]` it should work and need no flash write), and
the `voice_volume` → `Gain(Out)` mapping is a **one-point fit**. Map the slider onto `Gain(Out)`
directly rather than onto `voice_volume`, and it does not depend on that fit at all.

**Design points, each traceable to something measured on *this* platform:**

* **The call blocks for the clip length** **[M]** — so serialise playback and do not fire
  overlapping requests. `g_playaudio_mSem` **[S]** suggests the firmware serialises too, but do not
  rely on its behaviour under concurrency: on this firmware a `200` proves parsing, nothing more.
* **Content-address the rendered clip.** HA already caches the TTS render by content, so naming the
  staged file by hash lets a repeated phrase skip both the transcode and the upload. (Also an HA
  fact, not a camera one.)
* ✅ **Staging transport: SSH.** `cat > /tmp/<dir>/<hash>.wav` over an SSH channel from HA works and
  is the path the integration uses. **[M]** (measured by the HA-side work, not on this page). See
  [root-access.md](root-access.md) for how shell access is obtained, and **use an ECDSA key** — see
  the shell-surface section above.
  ⚠️ **Stage under `/tmp`, not `/home`** — `/home` is 384 K with ~156 K free and holds the unit's
  provisioning state. `/tmp` is a tmpfs with ~28.5 M free, **but cap the cache**: it is RAM.
  ⚠️ **A staged clip is gone after a power cut**, so the uploader must re-push on demand rather than
  assume the file is still there — and **do not size-check it with `stat`**, which is absent.
  🔴 **Do not reach for the `CTP/1.0` `writefile` surface below for this.** It is *not* the
  integration path, and probing it is a write to an unmapped vendor port.
* **One toucher.** A `media_player` polling a camera is another agent touching that device.

> ### 🔴 The speaker rests on an INSTALLED hook, and it fails invisibly
>
> The staging transport is SSH on `:2222` — **which is a boot hook this project installs, not
> firmware.** [Stock units have no dropbear, no `telnetd`, no `/root` bind mount and no
> `custom_pre_init.sh`](#️-the-ssh-access-surface-is-installed-not-stock--scope-this-carefully).
> **[S]**
>
> 🔴 **So if a unit is reflashed, factory-reset or swapped, the speaker dies while everything else
> keeps working.** `:8001/snapshot` still answers, RTSP still streams, **the camera tile in HA looks
> perfectly healthy** — and nothing in any log says "this camera is missing a boot hook." A silent
> partial failure, which is this repo's signature shape.
>
> ✅ **The diagnostic that discriminates it: check the two paths SEPARATELY.** The CGI (`:8001`) and
> the shell (`:2222`) fail independently, so a status check must report them independently.
> **`cgi: true, ssh: false` is the signature of a lost boot hook** — not of a broken camera, and not
> of a broken integration. Any health check that collapses both into one "camera OK" boolean
> **cannot see this failure at all.**
* ⚠️ **`/api/tts_get_url` returns `200` and a plausible URL for a completely broken TTS engine.**
  It does not synthesise — the engine renders **lazily on first fetch** — so a dead engine looks
  healthy right up until something fetches the clip and gets a bare `500`. **[M]** 🔑 **Health-check
  the engine by fetching a clip, never by calling `tts_get_url`.** This is the repo's own
  *"a `200` means parsed, not honoured"* rule reappearing on the Home Assistant side of the wire —
  **verify effects, not statuses, in both directions.**

> ### ⚠️ The Anyka speaker component is NOT a template for this
>
> `~/Projects/ha/custom_components/anyka_speaker/` solves a superficially similar problem, and it is
> worth reading once for how an HA speaker entity is *shaped*. 🔴 **But it is a different device and
> none of its audio path transfers.** It targets an **Anyka AK3918** with its own HTTP API, its own
> auth-token dance, an **FTP** upload path and a `&level=1..6` DAC-patch volume ladder. This is an
> **Augentix HC1703**: no FTP, no token, no level parameter, and a CGI that takes a filesystem path.
>
> **Do not port code across.** This repo already carries the general rule — [a shared category is
> not a shared device](../anyka3918-gc1084-camera/), and conflating two cameras on this VLAN has
> cost the project time before. The only things that legitimately carry over are facts about **Home
> Assistant** (what `tts.speak` can target, how HA caches renders), because those are facts about
> HA, not about a camera.

---

## 🟡 The staging-transport lead: a `CTP/1.0` file-transfer surface in `p2pcam`

**I published "there is no upload path" and it was wrong — this is what a check turned up.** **[S]**

`p2pcam` implements a **second, text-based protocol** with its own verb table, unrelated to the
`:8001` CGI:

```
cfgusr  initsess  setparam  keepalive  stopsess  require  reqiframe
exit    cfgviattr cfgsvr    writefile  readfile  exec
```

Wire format is `CTP/1.0` — `CTP/1.0 200 OK`, `Content-Length: %d`, `NOTIFY login CTP/1.0`, a
`login` verb parsing `%[^:]:%20s` (user:pass) with `-user %s` / `-right %u`, and a library banner
`lib ctp. v20190625`. Handlers: `cmd_writefile_handler`, `cmd_readfile_handler`,
**`cmd_exec_handler`**. Alongside it sits a packetised uploader — `uploadfile get filename %s md5
%s size %d`, `uploadfile get curpack error`, `changedatafile write error!` — plus
`cmd_tool2_get_file_md5` / `md5 get to pctools`, and **`tool2voicecfg`**, which by its name pushes
*voice* configuration from the vendor's PC tool.

**[I] This is very likely how the vendor stages files onto the device** — and `tool2voicecfg`
suggests voice clips are exactly what it was built to carry.

> 🔴 **This is NOT a to-do for audio, and it is not needed for anything.** The staging problem is
> already solved by SSH, above. **Nobody should probe this surface to make a speaker work.**
>
> It is recorded here because `exec` on an unauthenticated-looking vendor channel is a **security
> finding in its own right**, and it is routed as a **separate, deliberate, daylight task on the lab
> unit** — read [security.md](security.md) first. **[S] and unproven; leave it that way** until
> someone owns it as security work.

> ### 🔴 Which channel carries CTP is NOT established. Do not go probing to find out.
>
> * **It is not `:6670`.** That console's framing is `[u32 BE length][u32 BE command id]` binary
>   [as measured in security.md](security.md#-port-6670-is-an-unauthenticated-debug-console) — not
>   text verbs.
> * **It is not `:8001`.** These verbs are absent from that dispatch table.
> * **[I] Two candidates.** The PPCS session (`-sessid %s`, `sesscmd upload_thread`,
>   `sesscmd WriteToFile %s`), or **`:3576`** — which this repo records as *"connects, then clean
>   EOF to everything"*, **exactly how a text protocol behaves when you connect and send nothing it
>   recognises.** That is a hypothesis with an obvious cheap test and zero evidence behind it yet.
>
> ⚠️ 🔴 **`exec` and `writefile` on an unmapped channel is the highest-risk surface in this repo.**
> Probing it means writing to a vendor port, and [a single stray byte to `:20202` has already
> de-provisioned a camera on this network](security.md). **Lab unit only, never `icam365-01`, and
> read `security.md` first.** Note also that if this surface *is* reachable unauthenticated, it is
> a far more serious finding than the credential leak — `exec` exposes the machine.

---

## 🔴 Security: an unauthenticated LAN endpoint that makes the camera speak

`:8001` has **no authentication on anything**. So **anyone on the camera VLAN can make any camera
emit any sound already on its filesystem**, unauthenticated, in one GET. **[M]**

This is not a new hole — it is the same missing auth that already exposes `/snapshot`, `/ptzctrl`
and the [credential disclosure](security.md). It is worth stating separately because **an
audible output is a qualitatively different nuisance from a readable one**, and because it lands
on a VLAN whose isolation is [the only control there is](security.md).

**[I]** `file=` takes an unvalidated absolute path. Feeding it a non-audio file most likely just
fails or produces noise, but the parameter is a raw filesystem path handed to a decoder by an
unauthenticated caller. Not probed — **and not to be probed on a production unit.**

---

## Open questions

### ✅ Resolved 2026-08-09 — the volume trio

| # | Question | Answer |
|---|---|---|
| 1 | `voice_volume` **range and semantics** | **Speaker gain is ALSA `Gain(Out)`, 0–73, 1 dB/step.** `voice_volume` is a persisted *input* to it, not the scale itself **[M]** |
| 2 | **Live-reload vs reboot** | **Not read live.** `hwcfg.ini` is consumed at `p2pcam` start, and `p2pcam` cannot be restarted in place — so a *persistent* change means a **reboot** **[M]**. ✅ But the mixer itself is very likely settable live with no flash write — see 7 |
| 3 | Which volume control is **operative** | **The ALSA simple mixer.** `TCI_CMD_SET_VOLUME` is the cloud channel, not the mechanism. The "no simple controls" reading was a **missing-library artifact**, not a device fact **[M]** |
| 5 | **How to upload a file to `/tmp/VOICE/`** | **SSH — `cat > /tmp/<dir>/<name>.wav`.** In use by the HA integration **[M]**. ⚠️ tmpfs, so it does not survive a reboot. 🔴 The `CTP/1.0` `writefile` surface is **not** this answer and is not to be probed for it |
| 7 (old) | Is **`Gain(Out)` settable live**? | ✅ **Yes — measured.** Immediate, and it **survives a playback**; `p2pcam` does not re-apply its boot value per clip. A volume slider needs **no flash write and no reboot** **[M]** |

### 🟡 Still open

| # | Question | Blocks |
|---|---|---|
| 4 | Does the decoder accept **16-bit PCM**, or is A-law mandatory? *(needs a playback test)* | HA transcode step |
| — | *(the `CTP/1.0` `writefile` surface remains **[S]**/unproven — routed as separate **security** work, not an audio task)* | — |
| 6 | The **`voice_volume` → `Gain(Out)` mapping** — a **one-point fit** (`6` ↔ `42`). *Change it, restart `p2pcam`, read the gain back: a reading of `14` confirms* | a slider driven from `hwcfg.ini` — **not** one driven from `Gain(Out)` |
| 7 | Are the 74 `Gain(Out)` steps **audibly graded** / neighbour-distinguishable? *(a dB scale reading linear is not proof the DAC delivers it linearly)* | how many rungs to expose in a UI |
| 10 (old) | Does `playaudio` blocking prevent **listening while talking**? | ✅ **Settled measured-FALSE** — `capture_survived_playback: true`. Capture is not lost across a playback, so the half-duplex worry does not apply **[M]** |
| 8 | What does **`talk_volume`** drive? Unmapped; plausibly one of the other 8 simple controls | two-way-talk level |
| 9 | `playaudio` **`name` / `sec` / `mode`** parameters | nothing critical — nice to have |
| 10 | Are the other 39 dispatch-table endpoints real? (`redled` was **not**) | see [vendor-api.md](vendor-api.md) |

---

## Provenance

Live-camera measurements — the `playaudio` confirmation, the exclusive ALSA device hold, and the
whole `Gain(Out)` / `LD_LIBRARY_PATH` volume resolution — were taken this session on a single 57.x
unit **by its sole toucher**, one agent at a time throughout.

The filesystem, shell-surface, SSH and RTSP-substream measurements come from the **HA integration
work** on the same live unit, and are marked **[M]** with that attribution rather than re-derived
here.

Everything marked **[S]** was read from an **archived flash dump** (`/bak` jffs2 → `auto_test.sh`,
`start.sh`, `custom_init.sh`, `hwcfg.ini`, `VOICE.tgz`, busybox applet list; `p2pcam.sqfs` →
`p2pcam`), **not** from a live device.

✅ **Where the two agree, it is said so explicitly** — the busybox applet set (20/20 checks) and the
`/home` partition size (384 K by `df`, `0x60000` by flash layout) were each confirmed on **two
different units by two different methods.** That is the strongest evidence class on this page.

⚠️ **The two sources are kept separate on purpose.** The archive is a *different unit* from the one
measured: `hwcfg.ini` there is nine bytes with no `voice_volume` at all, while the live unit has
`voice_volume = 6`. **Do not read a value from one and a behaviour from the other** — that is how
the `unique_id` and "cam #N" attribution errors got into this repo.
