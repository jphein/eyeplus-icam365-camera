# Home Assistant integration

What works, what cannot work, and the traps — several of which were believed and later refuted,
so read the corrections rather than older notes.

> ## ⚠️ CORRECTED 2026-08-07 — this page used to open *"Both cameras are in HA via the ONVIF integration"*
>
> **`icam365-01` was destroyed 2026-08-06** (smoke from the SD-card slot; never to be
> re-energised — see the project memory `carcam-destroyed-archive`). Its two ONVIF config entries
> were **removed 2026-08-07**. The entity list below describes the *shape* of what the ONVIF
> integration produces; it is not an inventory of what is live.
>
> 🔴 **And the reason those entries had to be hunted rather than noticed is the finding:**
>
> ### A dead camera served a frozen cached JPEG — and its tile looked healthier than the working ones
>
> After the camera was physically destroyed, `/api/camera_proxy` kept returning **HTTP 200, a
> correct-looking content length, and byte-identical JPEG data forever.** [M]
>
> Every check that normally establishes a working camera tile passed:
>
> | check | result | what it actually measured |
> |---|---|---|
> | HTTP status | `200` | that something answered |
> | content length | plausible, ~correct | that a JPEG-shaped body existed |
> | image renders | ✅ a real scene | that *a* frame was served |
> | **byte counts differ between fetches** | ❌ **identical every time** | **the only check that caught it** |
>
> **This inverts a rule recorded elsewhere in this repo.** `notes/ha-integration-notes.md`
> verified a live camera with *"byte counts differ on every fetch → genuinely live frames, not a
> cached placeholder."* That reasoning is sound and it is **the only one of these checks that
> survives a dead camera.** Everything else agreed with a device that no longer existed.
>
> > **A cache makes a dead device indistinguishable from a healthy one on every instantaneous
> > check.** Liveness is only observable **across time** — two fetches and a diff. A single
> > successful fetch cannot establish it, no matter what it returns.
>
> Worse for triage: the frozen tile was **more** convincing than the working cameras', because a
> real driveway tile changes and occasionally looks wrong (weather, glare, motion blur) while a
> frozen one is always the same clean frame. **The healthiest-looking tile on the dashboard was
> the dead one.**
>
> This is the same family as [the `200`-means-parsed rule](../README.md#the-one-thing-to-know),
> and it is now recorded in [method.md](method.md#-the-pattern-and-the-habit-that-catches-all-of-it).

---

## 🔑 The fleet architecture — how the 5 cameras are actually wired, and why

**Written as the deliverable's documentation. This is what is built, not what was planned.**
**[M] 2026-08-07** unless marked.

### The rule that shapes everything: the fleet does NOT use the ONVIF integration

**Not a caution — an architectural decision, and the page must say why or someone will "improve" it
back.**

> 🔴 **Two 57.x cameras on the same firmware return a byte-identical ONVIF `unique_id`.** HA keys
> the config entry, the device-registry `identifiers` **and** `connections`, and **every entity
> `unique_id`** on it. **A collision does not error — the second camera silently takes over the
> first.** You add camera five, camera one disappears, and nothing in any log explains it.
> → [the collision section below](#-retracted-2026-08-06-deterministic-per-device-value--there-is-no-collision)
>
> ✅ **So cameras are added as `generic` config entries**, whose `unique_id` is a random ULID minted
> by the config flow. **Collision is structurally impossible at any fleet size.**

⚠️ **Scope:** this is a **57.x** defect. **47.x reports a real per-unit MAC and does not collide** —
so *"never use ONVIF here"* is a 57.x rule, and applied fleet-wide it would push a working
integration off a platform that never had the problem.

### Per-camera capability is NOT uniform — the dashboard must not assume it is

| | 57.x (`.223`, `.228`, `.230`) | **47.x (`.224`)** |
|---|---|---|
| JPEG snapshot | ✅ `:8001/snapshot` | 🔴 **HTTP 501 — deliberately unimplemented** |
| Live view | JPEG tile, no decode anywhere | ⚠️ **RTSP only** — `webrtc-camera`, or no picture |
| RTSP paths | `/0/av0`, `/0/av1` | **`/H264`, `/H264/sub`** |
| Main resolution | 1080p | **720p** |
| Can carry an HA label | ✅ registry entity | ❌ **YAML ffmpeg — no registry entry, so no label** |

🔴 **A generator that assumes `:8001/snapshot` produces a broken tile for `.224`** — and **a broken
tile still renders**, so the generator reports success.

### How a camera reaches the dashboard — and the step the whole thing hangs on

`custom:auto-entities` matches by **entity-id glob** and **label**. Onboarding therefore must:

1. create a `generic` config entry **through the real config-flow API**, then
2. 🔴 **rename** `camera.10_0_10_<n>` → `camera.icam365_<n>`, and
3. **apply the `icam365` label.**

> ⚠️ **HA derives a `generic` entry's entity_id from the HOST**, so an un-renamed camera lands as
> `camera.10_0_10_<n>` and **matches no dashboard rule. It registers, the script exits 0, the
> dashboard renders — and the camera is invisible.**
>
> 🔴 **So the "dynamic" property is closed by a script step, not by a property of the system.**
> Record it as a **known conditional, not as done.**

✅ **Verified end-to-end 2026-08-07** — the exact path a new camera takes, run reversibly on a live
unit: entry created → **entity landed as `camera.10_0_10_223`** → labelled (`['icam365']`,
confirmed by re-read) → renamed to `camera.icam365_<slug>` (confirmed by re-read) →
`label_entities('icam365')` includes it → entry deleted, count restored. **[M]**

> ⚠️ **The invisible shape was *observed*, not predicted.** `camera.10_0_10_223` existed on screen
> before the rename. That is the difference between a hazard someone agreed with and one someone
> saw.

### 🔴 KNOWN LIMITATION — the 47.x tile renders BLACK, indefinitely [M]

**`cloudcam_01` (the only 47.x unit) never displays in the browser**, while all four 57.x units
render fine. JP confirmed it stays black rather than filling in late. Deprioritised 2026-08-07 —
one camera, one platform.

**What is measured, so nobody re-derives it:**

| check | result |
|---|---|
| camera RTSP | ✅ `hevc 640×360` on demand, every attempt |
| go2rtc stream `cloudcam_01` | ✅ loaded, correct source |
| go2rtc MSE endpoint | ✅ HTTP 200 |
| **time to first frame** | 🔴 **5.84 s** vs ~2.0 s for all four 57.x units |
| tile in browser | 🔴 **black, permanently** |

⚠️ **The 5.84 s is NOT the cause.** It was the obvious suspect — the camera stalls ~5 s after
`PLAY` before sending a byte (RTSP negotiation itself takes 30 ms) — but a slow stream fills in
late. **This one never fills in**, so the stall is a separate, real, and *insufficient* fact.

🔑 **The stall is camera-side and deterministic. Four hypotheses were tested and refuted** — a
keyframe wait (GOP is 3.2 s max and would vary; the measurement is constant), and ffmpeg probe
tuning (`analyzeduration`/`probesize`/`nobuffer`/`low_delay` made it marginally *slower*). **No
client-side option fixes it, so that whole direction is empty.**

**Where to look next, untested [?]:**
- **Browser-side decode.** 47.x has **no fallback**: `:8001/snapshot` returns **501 by design**, so
  where a 57.x tile degrades to a JPEG, this one has nothing. If MSE cannot negotiate its HEVC
  variant the tile is simply empty — which is exactly the observed symptom.
- Whether its SPS/profile differs from the 57.x units in a way a browser rejects. Both report
  `hevc 640×360`, so **the codec string is not the discriminator** and something finer is.
- A go2rtc `#video=h264` transcode would sidestep decode entirely and is the cheapest test of
  whether the problem is decode or transport.

⚠️ **Do not conclude the camera is faulty.** Every layer up to the browser is measured working.

### 🔴 Refresh rate — do NOT tune this up

**Two cameras died under ~1 Hz snapshot polling.** 3–5 s produced identical results with no
failures. **A JPEG tile IS a poll**, and a dashboard is the thing most likely to poll continuously
and unattended. **[M]**

> ⚠️ **The failure signature misleads toward the wrong fix.** A killed camera answers **HTTP 502** —
> web server alive, imaging backend dead. **It still pings, port 80 still answers, and only the tile
> stops updating**, so the natural diagnosis is *"dashboard bug"* and the natural fix is to refresh
> **harder**.
>
> 🔴 **A blank tile on a pingable camera means back OFF.**

⚠️ **And the floor is not a fleet constant.** The 47.x unit takes **~6 s** to produce a frame —
*longer than the floor* — so polling it at 5 s overlaps requests and queues them.

> ✅ **The safe form: the interval must exceed that camera's own response time.** Onboarding derives
> it: `INTERVAL = max(5, ceil(measured_response × 4))`.

🔑 **Live streams sidestep this entirely.** A persistent `go2rtc` stream pays the startup cost
**once**, not per fetch — on the 47.x unit that cost is ~5 s of camera-side stall after `PLAY`.

> ## ⚠️ This warning was stranded, and the stranding is worth recording
>
> It lived only on the dashboard as a markdown card. When the dashboard was tidied, the card was
> removed on the stated basis that *"the knowledge isn't lost, it's in the repo."*
>
> 🔴 **It was not in the repo.** Measured after the fact: **zero** occurrences in `docs/` or
> `README.md`, by hazard language or by status code. **The only surviving copies were a git commit
> message and the card that had just been deleted.**
>
> **A stranded *retraction* leaves the next reader with an error. A stranded *hazard warning*
> leaves them with nothing where a warning should be** — and this one is about a failure that has
> already cost two cameras. **Verify the destination exists before removing the source.**

### 🔴 Rename at onboarding only — and never key on the name

Renaming is safe **only on an entity with no references yet.** Renaming an established entity breaks
whatever points at it.

> **Name it well; never key on it.** The dashboard keys on the **label**; identity keys on the
> **real MAC**. The *name* is for humans and for one glob, and it is the one thing that may change.
> **Conflating "name it usefully" with "key on the name" is what produced the card-type bug.**

### ⚠️ Two `auto-entities` branches are dead — and they are dead for OPPOSITE reasons

Measured: `label:icam365` → 3 entities ✅ live · `label:icam365_rtsp` → none ❌ ·
`integration:icam365` → 0 entities ❌

| branch | why dead | keep? |
|---|---|---|
| `integration: icam365` | **forward-wiring** — the custom component is not deployed yet. It is what will let discovery land **with no dashboard edit** | ✅ **keep** |
| `label: icam365_rtsp` | 47.x is a **YAML ffmpeg camera with no registry entry**, so it *cannot* carry a label | ✅ **keep** |

> ## 🔑 A fossil and a forward-wire are both dead branches, and they are opposite things.
>
> **A fossil is evidence a mechanism already failed.** **A forward-wire is a mechanism not yet
> switched on.** Identical from the outside — **and the reader cannot tell them apart, which is the
> entire problem.**
>
> **The fix is not deletion. It is that each says which it is.** Deleting a forward-wire trades a
> documented intention for a future edit; leaving either unlabelled invites the next reader to
> assume a redundancy that isn't there — **which is exactly how a hardcoded per-camera exception
> came to exist here in the first place.**

*(A third branch — a hardcoded `entity_id` for one camera — **was** a true fossil and has been
removed, replaced by a comment. It had outlived its condition within hours of being written.)*

> ✅ **And it is now *provably* safe to have removed, which is stronger than "looks dead".** It was
> dead once when that camera was renamed; it is dead again because onboarding now **renames every
> new camera away from that shape by construction.** **[M]**
>
> 🔑 **"Nothing currently matches it" and "nothing can match it" are different claims** — the first
> is a fact about today's inventory, the second about the mechanism. **Only the second justifies
> deletion**, and it is the first thing all day to make that move.

## Entities

Per camera, from the ONVIF integration:

```
camera.icam365_0N_mainstream      1080p H.265
camera.icam365_0N_substream       640x360 H.265   (arrives disabled_by: integration)
button.icam365_0N_reboot          ⚠️ ineffective — SystemReboot is a no-op
button.icam365_0N_set_system_date_and_time
switch.icam365_0N_autofocus
switch.icam365_0N_ir_lamp
switch.icam365_0N_wiper           ⚠️ this camera has no wiper
```

**No PTZ entities, and no motion binary sensors.** Neither is a fault:

* **PTZ is service-only in HA's ONVIF integration** — it never creates PTZ entities for *any*
  camera. Absence of PTZ entities was once read as evidence this camera lacked PTZ; it is not
  evidence of anything. PTZ [works fine](ptz.md#from-home-assistant-use-onvifptz).
* **Motion sensors are structurally impossible here** — see
  [ai-and-events.md](ai-and-events.md#why-home-assistant-will-never-show-motion-sensors-for-this-camera).

The substream arrives `disabled_by: integration`; enable it with
`config/entity_registry/update {"disabled_by": null}` plus a config-entry reload —
`require_restart: false`, no HA restart needed.

## PTZ

Use the native service. [Full detail and the raw-SOAP alternative in ptz.md](ptz.md#from-home-assistant-use-onvifptz).

```yaml
service: onvif.ptz
target: {entity_id: camera.icam365_02_mainstream}
data: {pan: RIGHT, move_mode: ContinuousMove, continuous_duration: 1}
```

> ⚠️ **Read the [PTZ destructiveness warning](ptz.md) before wiring buttons a person can press.**
> There is no absolute positioning: any press permanently changes the camera's aim, and nothing
> can restore it in software.

### How to tell whether `onvif.ptz` will work, without moving the camera

Useful when the camera is one you cannot afford to re-aim. HA gates `ContinuousMove` on exactly
one thing: [M, read from source]

```python
if not profile.ptz or not profile.ptz.continuous:      # -> warns and returns, sends nothing
```

and `profile.ptz.continuous` is set **only** from `GetProfiles` →
`PTZConfiguration.DefaultContinuousPanTiltVelocitySpace is not None`. So a read-only
`GetProfiles` against the camera tells you whether the service will reach it.

Two things that look like evidence and are not:

* **`capabilities.ptz` proves nothing.** It comes from `self.device.get_definition("ptz")` — a
  **local WSDL lookup that never contacts the camera** — so it is effectively always true. Its
  presence is not support and its absence is not a diagnosis.
* **`move_mode: Stop` is useless as a probe.** `Stop` is `ActionNotSupported` on this firmware,
  so it cannot move the camera — but the call returns HTTP 200 and logs **nothing at any level**
  on a camera whose PTZ works perfectly. It distinguishes nothing.

> Also worth knowing when hunting for HA-side evidence: **`/api/error_log` is 404 on HA
> 2026.7.4**, and this install writes no `home-assistant.log`. The websocket
> `system_log/list` is the only view, and it holds **WARNING and above only**.

## Availability monitoring

`binary_sensor.icam365_0N_online` and `sensor.icam365_0N_health`, driven by a helper that
TCP-connects to ports 80, 554 and 8001.

> ⚠️ **The helper must always `exit 0`.** A `command_line` sensor that exits non-zero reads as
> *unavailable* in HA, which **hides the outage it exists to report**. Put the status in the JSON
> payload instead. (Verified: the helper returns exit 0 even when all three probes fail.)

This is the same pattern proven on the other camera project on this network.

## Live view in a Linux browser

**Recommendation: `/snapshot` tiles. Do not transcode on the HA host.**

The problem: both streams are **H.265 only** — there is no H.264 stream to fall back to — and
Chrome and Firefox on Linux have **no HEVC decoder**, so `camera_view: "live"` renders a black
tile.

| Option | Verdict |
|---|---|
| **[`:8001/snapshot`](vendor-api.md#snapshot-is-the-most-useful-thing-on-these-cameras) tile** | ✅ **~70 ms, ~9.8 KB, plain JPEG, no decode anywhere.** Works in any browser. Still image, not motion. |
| `camera_view: "auto"` on the substream | Works — server-side ffmpeg via `/api/camera_proxy`. Cheaper at 640×360 than at 1080p. |
| go2rtc transcode on the HA host | ❌ **Not affordable.** See below. |
| Restream from the Frigate host | ✅ For genuine live video — keeps HEVC cost off the HA host |

**Why not transcode on the HA host:** measured load average **3.23 on 4 cores** before adding
anything. A 1080p HEVC→H.264 transcode costs roughly a full core *per viewer*, so two open tiles
would saturate it. [M] on the load figure; **[I]** on the per-viewer core estimate, which is a
rule of thumb rather than a measurement taken here.

If a dashboard card uses `camera_view: "auto"` deliberately, **put a markdown card next to it
saying why** — otherwise the obvious tidy-up is to "fix" it back to `live` and reintroduce the
black tile.

## Traps

### 🔑 The codec lie is load-bearing — it is the only reason any camera entity exists

HA's ONVIF integration builds camera entities **only** for profiles that report H.264. From
`homeassistant/components/onvif/device.py`, `async_get_profiles`: [M, read from source]

```python
# Only add H264 profiles
if (not onvif_profile.VideoEncoderConfiguration
        or onvif_profile.VideoEncoderConfiguration.Encoding != "H264"):
    continue
```

These cameras **stream H.265 and report `H264`** — one of the
[five documented self-report lies](../README.md#the-one-thing-to-know).

> **If the firmware ever told the truth about its codec, HA would skip every profile and create
> no camera entities at all** — no cameras, no PTZ service target, no dashboard, nothing. The
> integration would appear simply to stop working, with no error explaining why.

So a firmware update that *fixes* the codec reporting is a **breaking** update here. If these
entities ever vanish after an update, check `GetProfiles` for `Encoding` before assuming the
integration or the camera has failed.

This is the same shape as the
[load-bearing dead path](../README.md#the-sibling-rule-learned-on-the-anyka-camera-a-broken-thing-may-be-load-bearing)
found on the Anyka the same day: **twice, on unrelated devices, a bug was the only reason
something worked.**

### ⚠️ The ONVIF integration cannot be reconfigured in place

`supports_reconfigure` is **`false`** for the `onvif` domain — confirmed twice, once from the
config entry and again verbatim in the `create_entry` result for a new entry. [M]

The host lives in the config entry's `data`, which the options flow cannot reach, and
hand-editing `.storage` on a running HA is silently overwritten by the in-memory cache.

> **So the address a camera is added on is permanent** unless you delete and re-add. Get the
> camera onto its **reserved** address *before* adding it — adding it on a temporary pool lease
> guarantees breakage at the next renewal.

### ✅ RETRACTED: "the fake MAC changes between additions"

This repo previously carried a prominent warning that the ONVIF `unique_id` **changes between
additions**, so deleting and re-adding a camera would orphan its entity IDs permanently. **That
was a misattribution and it is now refuted.** [M]

What actually happened: two values were compared that came from **two different cameras**, and
the difference was read as one camera drifting over time.

Measured:

| Camera | `unique_id` | Stability |
|---|---|---|
| `icam365-01` | `3a80ec:3a80ed:3a80ee:3a80ef:3a80f0:3a80f1` | stable over repeated calls |
| `icam365-02` | `3ab284:3ab285:3ab286:3ab287:3ab288:3ab289` | stable over repeated calls, **and byte-identical across a reboot plus a network change 35 minutes apart** |

### ❌ RETRACTED 2026-08-06: "deterministic per-device value … there is no collision"

This section concluded **"the id is a deterministic per-device value"** and therefore **"the two
cameras have different values, so there is no collision"**. The first half is right; **the second
is false, and acting on it would break a fleet.**

The claim rested on a **two-unit sample whose firmware also differed** (`57.0.8.0` vs `57.0.2.0`)
— two variables, one conclusion. A third unit separated them: **[M]**

| unit | real MAC (DHCP) | firmware | `unique_id` |
|---|---|---|---|
| `icam365-02` | `…:f7:bf:6d` | `57.0.2.0` | `3ab284:…:3ab289` |
| `icam365-wall` | `…:df:ac:2e` | `57.0.2.0` | **identical** |
| `icam365-01` | `…:df:d6:3f` | `57.0.8.0` | `3a80ec:…:3a80f1` |

> ### ⚠️ Read the third row carefully — it invites an inference the evidence does not support
>
> `icam365-01` on `57.0.8.0` reports a *different* id, and the tempting conclusion is **"different
> firmware ⇒ different id, so a mixed-firmware fleet is safe."** **That is one unit and one build.
> It is `[I]`, not `[M]`.**
>
> **The safe statement for a fleet: same build ⇒ collides (measured). Different build ⇒ unknown.**
> 🔴 **Nobody should rely on a firmware difference to keep two cameras apart.**
>
> *(Per-row review again: rows 1 and 2 carry the measurement; row 3 carries a temptation.)*

### ✅ Confirmed independently, and both halves are now measured

`nebula-shellhunt` measured `.223` at **uptime 1814 s — i.e. after a power cycle** — roughly four
hours after this repo's earlier reading of the *same unit*. Byte-identical. **[M]**

| property | status |
|---|---|
| **identical across two distinct devices** (same build) | ✅ **[M]** |
| **unchanged across a reboot** on one device | ✅ **[M]** |

> 🔑 **Neither half settles it alone, and that is worth stating.** A value that varied per boot
> would collide only by coincidence; a value stable per boot could still have been per-device.
> **"Per-build constant" needs both, and now has both.**

### ✅ Which platforms are actually affected — 47.x does **not** collide

**On xmedia 47.x, ONVIF `GetNetworkInterfaces` returns a real, well-formed, per-unit MAC**, not a
formatted pointer — and the serial is `cloudCam-<mac>`, embedding the same value. **[M]**, measured
on `.224` on 2026-08-06 (`GetNetworkInterfaces` read directly), with the serial half independently
confirmed by `lucid-camprobe` on 2026-08-07.

| platform | ONVIF `HwAddress` | collides in HA? |
|---|---|---|
| **Augentix 57.x** | formatted pointer, **per build** | 🔴 **yes — measured on two units** |
| **xmedia 47.x** | **a real per-unit MAC** | ✅ **no** — safe to add via the ONVIF integration |

> ⚠️ **So "never use the ONVIF integration for these cameras" is a 57.x rule.** Applied fleet-wide
> it would push a working integration off a platform that never had the defect. **[I]** for 47.x
> beyond `.224` — one unit, one build; the *mechanism* (a real MAC, not a pointer) is what makes it
> likely to generalise, but that is reasoning, not measurement.

### ✅ The fix, not just the hazard — key on the **real** MAC

**The device does carry a per-unit identifier. ONVIF simply does not report it.** **[M]** That
reframes this from *"these cameras have no usable identity"* to **"a reporting defect with an
available workaround"** — a much better sentence for anyone deciding whether to deploy a fleet.

The real `wlan0` MAC is distinct per unit, stable, and readable three ways:

* the **DHCP reservation** on the gateway, or `fleet.yaml` — already the identity-of-record;
* the **AP association list**;
* **on the device itself: `/sys/class/net/wlan0/address`** — which reports it correctly even though
  ONVIF does not. **The camera knows who it is; only the ONVIF layer is lying.**

**Two physically distinct cameras on the same firmware return byte-identical ids.** It is
deterministic *per build*, not per device — consistent with
[the value being a formatted pointer rather than a MAC](../README.md#-retracted-2026-08-06-identify-these-cameras-by-unique_id).
`GetDeviceInformation` corroborates: `SerialNumber` and `HardwareId` are identical across units
too, and an unrelated owner's `EYEPLUS_DEV` reports the same serial `12345679890` on a different
firmware major. **[R]** These are firmware-family constants.

### 🔴 What a collision actually does: a silent takeover, not a rejection

**This is the operationally dangerous part, and it is the opposite of what "already configured"
sounds like.** From the HA ONVIF integration source: **[M]**

```python
await self.async_set_unique_id(self.device_id, raise_on_progress=False)
self._abort_if_unique_id_configured(
    updates={CONF_HOST, CONF_PORT, CONF_NAME, CONF_USERNAME, CONF_PASSWORD})
```

Core's `_abort_if_unique_id_configured` **applies `updates` to the existing entry, schedules a
reload, and only then raises `already_configured`.** The stored entry data is exactly those five
fields — so `updates=` overwrites **every field the entry has.**

> **Adding a second camera on the same firmware overwrites the first camera's entry with the new
> camera's address and credentials, reloads it against the new camera, and reports "already
> configured".** The old entity IDs survive and now stream the **wrong camera**.

* The takeover happens **before** the H264-profile check, so the codec gate never protects you.
* The collision is at **three** levels: config-entry `unique_id`, device-registry `identifiers`
  **and** `connections`, and every entity `unique_id`. Only the first has any override path.
* `unique_id` falls back to **`SerialNumber`** when `HwAddress` is empty — and that is
  `12345679890` on every unit, so an empty HwAddress collides *everything* unconditionally.
* Sole visible symptom: the **device renames itself while entity IDs do not**. Name/entity
  disagreement is the fingerprint.

> **Same shape as `200 OK` and `DrwAck`, one layer up: `already_configured` means "a matching
> unique_id existed", not "nothing was changed."**

🔴 **Do not add another camera through the ONVIF integration.** For a fleet, key on
user-supplied config instead — a generic camera / go2rtc stream plus raw-SOAP `ContinuousMove`
for PTZ, which is already measured working. That cannot collide at any fleet size, and it takes
[the codec lie](../README.md#-and-it-already-applies-here-the-codec-lie-is-load-bearing) off the
critical path (keep the warning documented anyway). What is lost is the `onvif.*` entity services:
`reboot` (**[M]** ineffective here), `wiper` (**[M]** none fitted), `set_date_time`, `autofocus`,
and `ir_lamp` — **the last is the only plausible real loss; test it on a spare first.**

* ⚠️ **Delete-and-re-add is NOT safe on a fleet.** On a single camera it restores the same entity
  IDs; with two same-firmware units in play it is the exact mechanism above.
* 🔑 **But "the address is permanent" is also wrong** — `updates={CONF_HOST, …}` *is* an in-place
  host update, so re-running the config flow against **the same camera** at a new address moves it
  and preserves entity IDs. One mechanism, two faces: it repairs a moved camera and hijacks a
  second one.
* **DHCP address-recovery is dead here [M]:** `async_step_dhcp` matches on the *real* MAC, and the
  registry holds the pointer value instead.

**What has *not* been tested:** nobody has actually performed a delete-and-re-add. The
cross-reboot stability makes the old claim unlikely, but the direct test has not been run.

### The pseudo-MAC shape is still real

The value genuinely is not a MAC: **six sequential six-character values**, where a real MAC is
six groups of **two**. It is a pointer or buffer address formatted to look like a MAC. Worth
recognising — but it is stable, which is the part that matters.

Related: the config entry's own `unique_id` is `None`, and entity unique_ids are
`<pseudo-MAC>_<suffix>`.

### ⚠️ A package can be silently ignored in its entirety — cause unknown

**The symptom is real, nasty, and worth being able to recognise. The cause is not known.**

Observed: a package file was **deployed to the correct path, md5-verified intact, parsed with
the expected keys**, `check_config` returned `{"result":"valid"}`, **nothing was logged at any
level** — and **not one entity from any domain in that file existed.** Not just the scripts:
`rest_command:` and `command_line:` were missing too.

> **Symptom to recognise:** package deployed, config valid, no errors anywhere, and *none* of its
> entities exist. Do not go looking for a YAML error; there isn't one.

> ⚠️ **A cause was proposed here and has been retracted.** This section previously stated that
> declaring a top-level `script:` in a package conflicts with `configuration.yaml`'s
> `script: !include scripts.yaml` and causes HA to skip the file. **That is refuted** — another
> package on the same system declares a top-level `script:` and loads fine alongside exactly that
> include.
>
> The failing package had some *other* defect, and **the mechanism is undetermined**. The
> decisive experiment — re-add the block and bisect — has not been run.
>
> It is recorded as unexplained on purpose: **a plausible-but-wrong cause is worse than none**,
> because it sends the next person down a confident wrong path. This project has already lost
> hours to exactly that.

**Practical response while the cause is unknown:** if a package vanishes this way, bisect it —
halve the file, redeploy, see which half disappears. That finds the offending key without needing
a theory about why.

> **Diagnostic note:** `states('nonexistent.entity')` returns `unknown` — exactly like a real
> sensor that has not run yet. So "is it `unknown`?" **cannot** tell you whether an entity
> exists. Enumerate `states | map(attribute='entity_id')` instead.

### Renaming entity IDs is safe; it does not touch `unique_id`

A new config entry generated inconsistent entity ids (a stray location prefix, a missing
separator — cause not determined). Renaming them via `config/entity_registry/update` changes
**only** the `entity_id` and **not** the `unique_id`, so it does not interact with the
delete/re-add question at all.

### 🔴 `/api/tts_get_url` returns `200` for a **completely dead** TTS engine

Relevant the moment anyone wires speech to these cameras — see [audio-media.md](audio-media.md).

**The call does not synthesise.** It returns a plausible URL in ~0.1 s and the engine renders
**lazily, on first fetch**. So a broken engine — wrong host, unresolvable name, dead container —
**looks perfectly healthy** right up until something fetches the clip and receives a bare `500`.
**[M]**

| | |
|---|---|
| ❌ Health-check that lies | call `/api/tts_get_url`, get `200`, conclude TTS works |
| ✅ Health-check that works | **fetch the URL** and confirm audio bytes come back |

🔑 **This is the repo's own rule — [a `200` means *parsed*, not *honoured*](../README.md) — landing
on the Home Assistant side of the wire.** The cameras taught it; HA does it too. **Verify effects,
not statuses, in both directions.** A timing tell: a call that returns far too fast for speech
synthesis has not synthesised anything.

⚠️ **Corollary for latency work:** timing `tts_get_url` alone makes TTS look free and sends you
optimising the wrong layer. The synthesis cost shows up on the fetch.

## See also

* [audio-media.md](audio-media.md) — the speaker, the mic, and `:8001/playaudio`
* [ptz.md](ptz.md) — PTZ, and why testing it is destructive
* [ai-and-events.md](ai-and-events.md) — why there are no motion sensors, and what to do instead
* [security.md](security.md) — these cameras are unauthenticated
