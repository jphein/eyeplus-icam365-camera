# Fleet onboarding — adding a voice unit to the fleet

> ## 🔴 SCOPE — READ BEFORE FOLLOWING ANYTHING HERE
>
> **Every step on this page was measured on Augentix `57.x`** (HC1703, the `.230`-class
> unit). The stack is a platform-twin transfer, not a fleet capability:
>
> | | |
> |---|---|
> | ✅ **[M]** the reference unit works end to end | tap → chime → *"Yes?"* → speak → spoken reply |
> | ✅ **[M]** a second 57.x unit is a genuine twin | same SoC, same firmware family, same CGI, same GPIO |
> | 🔴 **UNMEASURED on 47.x** | different snapshot behaviour, different provisioning routes, `cloudCam-<mac>` serials. **Do not run this page against a 47.x unit.** |
>
> ⚠️ **Nothing here is verified on a unit until [the harness](#the-verify-by-effect-harness)
> says so about *that* unit.** A platform twin justifies *trying*; it does not justify
> recording a result.

This page is the end-to-end path for turning a bare camera into a voice unit. Read
[`security.md`](security.md) first — these cameras disclose their admin password to
anyone who asks, unauthenticated, and VLAN isolation is the only control.

---

## The shape of it, in one table

**FIELD** = a human physically near the camera. **KATANA** = the workstation.
**HA-VM** = the Home Assistant VM. The column that matters most is the last one: what
it looks like when the stage silently did not work.

| # | stage | where | tool | 🔴 silent-failure shape |
|---|---|---|---|---|
| 0 | inventory | KATANA | DHCP reservations | wrong MAC ⇒ a unit that installs cleanly and never responds |
| 1 | provision WiFi | **FIELD** | `activate-icam365.sh` | camera joins once, then loses the config on the next boot |
| 2 | bind (optional) | KATANA + WAN window | `bind-camera.sh` | unbound boots take ~210 s **or never join at all** |
| 3 | enroll in HA | KATANA | `enroll-camera.sh` | ONVIF instead of Generic ⇒ a second unit **silently replaces** the first |
| 4 | go2rtc stream | **HA-VM** | `gen_icam365_unit.py --go2rtc` | mic URL resolves to nothing; STT hears silence |
| 5 | broker identity | ⚠️ **nothing today** — deferred by JP | (`lib/broker-user.sh`, staged for later) | a user that **looks** scoped and is a superuser |
| 6 | camera-side deploy | KATANA→HA-VM | `deploy-camera.sh` | agent staged and never started; watchdog logs success over a corpse |
| 7 | HA package | KATANA | `gen_icam365_unit.py` | package deployed, entity ids off by a label |
| 8 | **helper patches** | HA-VM | two patches, §8 | 🔴 **the unit listens in its own room and answers out of `.230`** |
| 9 | verify | KATANA | `verify-unit.py` | — this is the stage that exists to catch 0–8 |

🔑 **Stage 8 is a hard gate, not a polish step.** Until both patches are deployed, a
second unit's conversation is captured on the camera that was tapped and spoken by a
different camera. Every status, exit code and log line is identical to a correct run.
**Do not enable a second unit's automation before stage 8.**

---

## Stage 0 — inventory

You need four values, and exactly one of them is an identity:

| value | where it comes from | why |
|---|---|---|
| `MAC` | DHCP reservation, or the device's own `/sys/class/net/wlan0/address` | 🔴 **the only per-unit identity these cameras expose** |
| `MACFLAT` | the MAC without separators, lowercase | every MQTT topic and `unique_id` |
| `IP` | the DHCP reservation | ssh, CGI, RTSP |
| `SLUG` | you choose it — short, `[a-z0-9_]` | every entity_id; **also the agent's label** |

🔴 **Never identify a 57.x unit by ONVIF.** Two physically distinct units report the
**identical** ONVIF `unique_id`, unchanged across a power cycle, and the serial is a
shared placeholder. HA does not error on a duplicate `unique_id` — the second device
**silently takes over** the first. You add camera five and camera one disappears, with
nothing in any log to explain it. (On `47.x` the serial is `cloudCam-<mac>` and does
embed the real MAC — that is a 47.x fact and does not transfer.)

⚠️ **Pick the slug once and use it everywhere.** It is not decoration: HA derives
entity_ids from the agent's device name, so the slug and the agent's `[label]` argv
**must be the same string**. See stage 6.

---

## Stage 1 — provision WiFi · 🔴 FIELD, cannot be done over the network

`scripts/activate-icam365.sh`, run from a machine with WiFi near the camera (the
surveyor tablet carries it). An unprovisioned camera broadcasts an open AP and accepts
one JSON POST — see [`provisioning.md`](provisioning.md) for the recipe and its scope
banner.

Three facts that decide whether this stage is a five-minute job or a mystery:

1. 🔴 **`/setwifi` is honoured in AP mode and silently ignored in station mode.** Every
   "it just works" note predates that discovery. A camera already on WiFi returns
   `200 OK` and does nothing at all.
2. 🔴 **The firmware deliberately deletes the WiFi config** while the camera is still
   running, so the loss is invisible until the next boot. The fix survives the wipe
   rather than preventing it, and it lives in a vendor hook that **does not exist on
   stock units**.
3. ⚠️ **An unbound camera boots to AP mode and waits ~3.5 min to be adopted, and on
   many boots never joins at all.** So "it did not come back" after a power cut is the
   documented behaviour of an unbound unit, not necessarily a broken one.

**Do not retire the legacy SSID.** Both existing cameras are still on it and can only
be re-provisioned from their own setup AP — retiring it costs a physical visit per unit.

---

## Stage 2 — bind · optional, and it buys boot reliability

`scripts/bind-camera.sh`. A bound unit joins in ~26 s; an unbound one takes ~210 s or
never joins. That is the whole reason to do it.

⚠️ **Any WAN exception is scoped to the single lab unit's address**, never the camera
VLAN and never the production unit. The VLAN is default-deny to WAN by JP's explicit
decision. A previous scoped window was approved, used, closed and verified — match that
discipline or do not open one (`scripts/wan-window.sh`).

---

## Stage 3 — enroll in HA · the collision is neutralised here

`scripts/enroll-camera.sh` creates the DHCP reservation (keyed on the real MAC) and the
HA camera entity **via Generic Camera, not ONVIF**.

🔑 **That choice is the entire mitigation for the shared-identity takeover.** A
`generic` config entry's `unique_id` is a random ULID, so it *cannot* collide — where
an ONVIF entry would share the placeholder and let unit two evict unit one. It also
means the existing `camera.icam365_<slug>` on a re-onboarded unit should be **left
alone**: replacing it to satisfy the letter of the "key on the MAC" rule would rename
the entity, ghost every dashboard card, and reduce no risk.

---

## Stage 4 — the go2rtc stream · 🔴 the one file with no deploy path

```
grep -q '^  icam365_<slug>:' /config/go2rtc.yaml \
  || <ha-repo>/tools/gen_icam365_unit.py --slug <slug> --mac <mac> --ip <ip> --go2rtc
```

The generator **prints** the stanza and never writes it, because `/config/go2rtc.yaml`
is **not mirrored in the HA repo**: unlike `packages/`, it has no checksum-and-back-up
deploy path and no reviewable diff. Editing it means editing the running instance
directly, so a human does it and sees what changed.

Why the stream and not a direct RTSP session: **one camera connection regardless of how
many consumers.** 🔴 Sustained polling has already driven two of these units
unresponsive. The stanza points at the `/0/av1` substream, which carries the **same**
`pcm_alaw 8 kHz mono` audio as the mainstream at a ninth of the pixels — the mic *is*
that audio track, and the mainstream drops whole GOPs.

⚠️ The stream name is the **slug**, not the MAC. Identity is MAC-keyed where it matters
(`unique_id`s, MQTT topics); a stream name is a string a human types.

---

## Stage 5 — broker identity · 🔴 read this before writing "scoped ✓" anywhere

> ### ⚠️ WHAT ACTUALLY SHIPS TODAY (JP's decision, 2026-08-11): **no scoped user**
>
> Containment is **DEFERRED**. A unit deployed today authenticates as the shared
> `homeassistant` account, which is why stage 6 requires an explicit
> `--accept-shared-cred` consent flag. **This stage creates nothing right now** — read it
> for the exposure you are accepting and for what changes the answer later.
>
> 🔑 **The deferral is coherent, and the measurement below is why**: a scoped user would
> not have bought containment on this broker anyway, so deferring a control that does not
> exist costs nothing *in containment terms*. What it does defer is the **identity** prize
> — getting HA's own service account off a device that leaks its storage — and that cost
> is real and currently unpaid.
>
> ⚠️ **The condition, written next to the decision** (because nothing re-examines a
> decision when its premise moves): this holds **while broker authorisation does not
> exist**. If authorisation is fixed, or a side broker appears, a scoped user starts
> buying real containment and the shared credential should stop being used. That is the
> expiry, not a vague "revisit later".

`scripts/lib/broker-user.sh <slug> <macflat> --broker-host <host>` — **emit-only, it
applies nothing.** It stages the credential, an add-on `logins:` entry, an ACL fragment
and a bridge fragment, for whenever the condition above expires.

> 🔴 **MEASURED: the Home Assistant Mosquitto add-on has authentication and NO
> authorisation.** Its auth plugin runs an HTTP backend whose `/superuser` and `/acl`
> endpoints return `200` unconditionally, and a grant from any backend wins. The
> generated files-ACL contains three `user` lines and **zero `topic` lines** — and
> everything works, which is only possible if the ACL is never the deciding vote.
> Proven by effect: an existing low-privilege user subscribed to `#` and received
> another device's live traffic.

Consequences, stated plainly because the comfortable reading is wrong:

- **A per-camera user is today scoped in NAME ONLY.** Flash credentials on a camera
  still imply broker-wide read and write.
- **The natural check passes either way.** "Can the scoped user reach its own topics?"
  succeeds whether or not the ACL works. 🔴 **Only a DENY test discriminates** — subscribe
  to `#` and see whether you are refused. Today you will not be. **Record what you saw.**
- **It is still worth doing, eventually.** A distinct user gets *HA's own
  `homeassistant` service account* off a device that leaks its storage unauthenticated —
  the worst single item on the board — and gives an independently revocable, attributable
  identity. ⚠️ **That benefit is independent of the ACL question**, so the deferral above
  postpones something worth having; it does not make it worthless.
- ✅ **The premise of JP's earlier "scoped user first" ruling moved, and it went back to
  him rather than being executed as briefed.** He chose it to obtain containment via ACL;
  containment via ACL is not available on this broker. **Outcome: he re-decided —
  defer.** Recorded here as a closed loop rather than an open worry, because "the premise
  moved" is only half a story until someone says what happened next.
- 🔴 **Not scriptable from the agents' side**: the Supervisor API returns 401 without a
  token, so the `logins:` entry needs JP in the HA UI, plus an add-on restart (which
  briefly drops every MQTT client). When restarting, verify the **unrelated** consumers
  first — the shared `jp` user is the battery bridge's credential, and losing it has
  physical consequences.

Real containment, if wanted, is a **dedicated side broker, bridged** — a pattern already
running on this same VM for exactly this limitation. It needs no Supervisor access and
leaves the production broker untouched.

---

## Stage 6 — camera-side deploy

```
deploy-camera.sh <name> <ip> [--label <slug>] [--commit]   # DRY RUN by default
deploy-camera.sh <name> <ip> --verify-run                   # prove persistence, no reboot
deploy-camera.sh <name> <ip> --revert --commit
deploy-camera.sh <name> <ip> --accept-shared-cred            # REQUIRED today — see below
ICAM_VIA=<ha-host>    # hop through the HA VM, which holds the authorised key
```

🔴 **`--accept-shared-cred` is required for every unit deployed today, and the usage
line above is incomplete without it.** JP's 2026-08-11 decision ships the shared
`homeassistant` credential, and the script **refuses shared accounts by name** — so
following this stage verbatim without the flag ends in `exit 1`. The refusal names the
flag, so you can discover it by hitting it; this line saves you the round trip.

**It is a consent gate, not an obstacle — do not "fix" the refusal.** Taking the flag
prints the full exposure, the condition JP accepted it under, and the condition's
**expiry** (*if broker authorisation is fixed, or a side broker appears, a scoped user
starts buying real containment and this override should stop being used*).

⚠️ **The override is scoped to `homeassistant` ONLY** — the one account the decision
covers. `jp`, `admin` and `mqtt` are refused *even with the flag*, because JP's decision
never covered them and `jp` in particular is the Battery-Emulator / BMW-pack credential.
🔑 It did not always behave that way: **measured 2026-08-11, the flag waved `jp` through
with `exit 0` while printing "you are outside the recorded decision"** — a boundary that
announced itself and then stepped over it, which reads as a gate to everyone downstream.
Widening the decision now means editing `DECIDED_SHARED_ACCOUNT` — a diff someone
reviews, rather than a flag someone types at 2am.

🔴 **Pass `--label <slug>`.** Unlabelled, the device is named after its MAC and HA
derives `icam365_<macflat>_*` entity_ids — so the HA package, the dashboard and the
staleness automation all reference entities that do not exist. The unlabelled default is
the MAC *on purpose*: an unnamed second unit must look unnamed rather than inherit the
first unit's slugs. **This applies to re-launching `.230` too** — its old name was
hardcoded, so it must now be launched with `.230` as its label.

**Four artefacts, not three.** The agent *renders* the chime from a source file at the
retained volume percentage, so the source must be staged as well — the version that
staged three left the agent unable to open the source, returning `-1` and skipping its
retained publish. One missing asset once killed both the volume slider and its state.

⚠️ **The asset manifest is keyed on md5, not filename.** The file *named* like the ack
clip is the **old loud beep**, ~22 dB above the chime JP tuned over three rounds.
Picking by name-plausibility hands him back exactly what he tuned away.

What the script refuses to do, each refusal at the point of action: a shared or
high-privilege broker user (`homeassistant`, `jp`, `admin`, `mqtt`) by name; editing a
boot hook it cannot prove the vendor chain calls; a statically-linked agent (static
loses `select`/`clock_gettime` on this uClibc); a fragment referencing applets this
busybox lacks. It md5-verifies both ends with `awk` rather than `cut` — 🔑 `cut` is
absent here, yields an empty string, and **empty == empty passes**.

### 🔴 The ssh channel varies PER UNIT — measured on the second unit, the hard way

**MEASURED 2026-08-11, first time two units were compared:** the new unit offered an
**rsa-only host key**, while the reference unit offers **ecdsa + rsa**. The audio helper's
`ssh_argv` is a fixed argv list with `StrictHostKeyChecking=accept-new` but, at the time,
no `HostKeyAlgorithms=+ssh-rsa` — so on the reference unit OpenSSH picked ecdsa and
everything worked, and on the new unit there was no mutually acceptable host key type and
it **failed fast**.

The component calls that helper for **both** the startup gain read **and** playback, so
one missing option killed both. Visible symptom: the `media_player`'s own `gain` attribute
stuck at `null` while the MQTT gain entity read a healthy `35` — **two channels reporting
the same quantity, only one of them working.** Everything else looked perfect.

🔑 **The masking lesson, which is the transferable part: a hand-run ssh test with sensible
options PASSED.** "HA Core reaches the camera" was *true* and *irrelevant* — the question
was whether **this program's invocation** reaches it. So the rule that ssh claims must name
*which client* sharpens: **name which INVOCATION.** A human's `ssh` and a program's
hardcoded argv are two different clients living in the same container, and the human's is
the more capable one — so the manual check is biased toward passing.

⚠️ **Two different things are called `ssh-rsa` here, and conflating them retires a good
decision.** The **user key** is ECDSA on purpose: dropbear's `ssh-rsa` *user* keys are
SHA-1 and OpenSSH keeps deprecating them, so that choice stands untouched. What varies per
unit is the **host key**. Only the host-key claim was falsified.

⇒ **For the next unit: check the host key, do not assume it.** A channel that "does not
carry a time bomb" was a measurement on one camera stated as a property of the channel —
this repo's signature failure mode, and it cost a dead playback leg that presented as a
healthy camera.

### Open, and honest about it

- 🔴 **Persistence is BLOCKED** on the broker question in stage 5, and the measurement
  there makes the block *more* justified than when it was imposed, not less. Without it,
  a camera reboot (these units reboot on their own schedule) wipes `/tmp`, the agent is
  gone, the button is dead, and `Gain(Out)` returns to a value the team raised — so the
  unit **comes back wrong and loud, silently**. Recovery is a re-deploy of four
  artefacts, not a restart.
- ⚠️ **The hook path is unresolved in this repo** (`/bak` vs `/home`). The script refuses
  to guess and needs one confirmed observation on a live unit — installing to the
  uncalled path is persistence that silently never runs.
- ⚠️ `--verify-run` has never run against real hardware; it is loopback-proven only.

---

## Stage 7 — the HA package

```
<ha-repo>/tools/gen_icam365_unit.py --slug <slug> --mac <mac> --ip <ip>
<ha-repo>/../homeassistant/tools/deploy-ha.sh icam365_<slug>
```

Emits the speaker `media_player`, three `shell_command`s, the speaker-test `script` and
the tap automation. It refuses a MAC already claimed by another package (a duplicate
`unique_id` is a takeover, not an error), a slug that does not survive HA's slugify (a
dangling entity reference is never logged), and overwriting any file it did not generate.

**Which entities come from where** — three owners, and hand-writing one that another tier
owns produces a duplicate or a silent substitution:

| entity | owner | keyed on |
|---|---|---|
| `event.icam365_<slug>_talk_button` | 🔴 **MQTT discovery — do not hand-write** | `icam365_<macflat>_button` |
| `number.icam365_<slug>_speaker_gain` | 🔴 MQTT discovery | `icam365_<macflat>_gain` |
| `number.icam365_<slug>_chime_volume` | 🔴 MQTT discovery | `icam365_<macflat>_chime` |
| `binary_sensor.icam365_<slug>_capture_alive` | 🔴 MQTT discovery | `icam365_<macflat>_capture` |
| `sensor.icam365_<slug>_uptime` | 🔴 MQTT discovery | `icam365_<macflat>_uptime` |
| `media_player.icam365_<slug>_speaker` | the HA package (custom component) | `icam365_<macflat>_speaker` |
| `camera.icam365_<slug>` | Generic Camera, from stage 3 | random ULID |
| go2rtc `icam365_<slug>` | `/config/go2rtc.yaml`, stage 4 | — |
| PTZ | already fleet-generic — `host` is a runtime **field** | — |

The MQTT tier arrives as one retained device payload. It appears on its own; there is
nothing to write and nothing to wait for beyond the agent connecting.

---

## Stage 8 — the two helper patches · 🔴 HARD GATE

One copy of each helper serves the whole fleet, which is correct — a per-unit copy would
fork the files that hold every measured ordering fix. But it means each `.230`-shaped
constant inside them is a cross-unit defect:

| patch | without it |
|---|---|
| `vm_icam365_ptt.py` — `ICAM_SPEAKER` + per-unit lock and result paths | the unit **listens in its own room and answers out of `.230`**; and one fleet-wide single-flight lock makes a tap on unit B during a conversation on unit A take the "already in progress" branch, **which exits 0 after the chime has already fired** — the human sees a button that worked and an assistant that ignored them |
| `vm_icam365_audio.py` — `DeviceLock(host)` | one global lock serialises plays **across cameras**: up to a 90 s wait, then a raise reported as a failed play, with nothing in the symptom pointing at a lock |

⚠️ Deploy the audio helper **while idle**: a process started before the change holds the
old lock path, so the swap has a one-time window where two plays could overlap on one
camera.

🔑 Both patches were verified by loading the patched module rather than by reading it:
with the env unset the reference unit's paths are byte-identical, and with a second
unit's speaker set they move. Back-compat proven, not assumed.

---

## The verify-by-effect harness

```
HA_TOKEN=… scripts/verify-unit.py --slug <slug> --macflat <macflat> --ip <ip> \
    --ha-ws wss://<ha-host>:8123/api/websocket
```

Read-only: it sends no camera command, publishes no MQTT, plays no audio. The only thing
it asks a human to do is press the button.

| stage | what it proves | how it says the bad thing |
|---|---|---|
| **A** registry | all six entities exist, every `unique_id` under **this** MAC, every `entity_id` under **this** slug | missing / wrong owner / disabled / a `_2` suffix nobody typed — the collision tell |
| **B** control plane | the agent is **alive** | uptime frozen across a window longer than the 60 s heartbeat |
| **C** speaker entity | loaded, pointed at this camera | absent, unavailable, or a `host` attribute that disagrees with the deployed IP |
| **D** tap automation | present and **enabled** | `off` — which is the shape of a YAML error, since HA *disables* a rejected automation rather than degrading it |
| **E** error ring | HA's own errors for this unit | reports ERROR entries; **refuses to claim clean** when the ring is saturated |
| **F** tap | the press reached HA and the automation fired | timestamp never advances (never arrived) or advances while the automation does not (arrived and was **rejected** by the tap guard) |
| **H** command round trip | ⚠️ *opt-in, `--roundtrip`* — the **HA → camera** direction | no echo: the command path is dead and **neither side reports it** |
| **G** ear | 🔴 **emission** | a human says no |

### 🔴 The governing rule: evidence comes from the SUBSCRIBER side

**MEASURED (task #8): a denied or dropped MQTT publish is invisible to the publisher.**
These topics are QoS 0, so there is no acknowledgement to withhold — the broker simply
does not deliver and the client's send succeeds.

⇒ **The camera agent cannot detect its own broker or ACL misconfiguration.** It
publishes, exits 0, logs *"published"*, and reports healthy while HA receives nothing.
So none of the following is admissible evidence that a unit works, and the harness uses
none of them:

```
✗ the agent's exit code          ✗ ps showing the agent alive
✗ the agent's own stderr/log     ✗ "published OK" from anywhere on-camera
✗ a retained value that may predate the current process
```

This holds *today*, while the agent still authenticates as HA's own account and every
grant succeeds — because it describes what a future broker or ACL change would look
like: silent, on the side that reports success. It is the repo's verify-effects law in
MQTT form.

🔑 **The invisibility is bidirectional, and that is the part worth building for.** HA's
publishes to the camera's `.../set` topics are *also* QoS 0, so `number.set_value`
returns success whether or not the camera ever receives the command. For that direction
**the subscriber is the camera**, whose only observable is the value it echoes back.
Neither end can see the failure from its own side.

⇒ the atom of verification here is not a publish and not a read but a **round trip** —
stage `H`, `--roundtrip`. It writes the gain value **already in force** (one `amixer`
call to the same value: no loudness change, nothing rendered, nothing stored) and waits
for the agent's echo, exercising HA → broker → camera → mixer → broker → HA.

⚠️ **Opt-in, because it writes.** A verifier that mutates by default is one nobody dares
run on a working unit, and on this camera the loudness knob has a siren at the top of
it. It refuses rather than writes when the gain reads `unknown` (no safe no-op exists —
and an `unknown` gain is itself the documented post-reboot state), and **fails loudly**
when the reported gain is *above* the agent's ceiling, because there the "no-op" would
be clamped and would silently change the loudness. That case is not a skip; it is what a
camera looks like after a reboot has reset the mixer.

⚠️ Note stage `B` can PASS while `H` fails: publishing and subscribing are **separate
grants**, so an agent can be visibly alive and deaf.

### 🔴 Three more traps built into the harness on purpose

**1. Availability is not aliveness.** The agent's `online` is published **retained**, and
a Last Will is armed only by a CONNECT — so a dead agent leaves `online` behind and an
agent that never connected never armed a will to clear it. The entity reads *available*
over a corpse. Stage B therefore keys on the uptime counter **moving**, sampled across a
window wider than the heartbeat. Only the **sign** of the delta is meaningful: the value
is quantised to 60 s and the reads land at unknown offsets, so a 70 s wait legitimately
shows `+60` or `+120`. Do not "tighten" that into a tolerance check — it would fail
correct units at random, and a flaky verifier teaches everyone to re-run it until it
passes.

**2. 🔴 Never read `home-assistant.log`.** MEASURED on this instance:

```
/config/home-assistant.log        DOES NOT EXIST
/config/home-assistant.log.1      174 MB, last written 29 Nov 2025
/config/home-assistant.log.fault  0 bytes, recreated at each HA start
```

A `grep` of the bare name finds no file and reports **zero errors**, which reads exactly
like a clean run — passing by measuring nothing. The natural fix, globbing `*.log*`, is
worse: it returns real, plausible, timestamped errors from **nine months ago** and dates
them today. And `.log.fault` is present, freshly dated, and empty unless the process died
hard — "no faults" from a file nothing writes to. The live instrument is the WebSocket
command `system_log/list`, and stage E states its own limits: the ring is **capped**
(measured: 50 entries) so a chatty neighbour can evict this unit's error, and entries are
**deduplicated** — `count` reaches the hundreds and `timestamp` is the *latest*
occurrence, so a months-old recurring warning looks brand new.

**3. The reader is armed, not frozen.** Stage F reads the button event's timestamp
*before* prompting and refuses anything that has not advanced. A frozen reference would
let a press from hours ago certify today's deploy — that near-miss has already happened
here, with a previous run's number one step from being reported as this run's measurement.

**4. Stage C reads the component's OWN attribute — it does not test ssh itself.** ✅ This
earned its keep on the first real unit (2026-08-11): the `media_player`'s `gain` attribute
sat at `null` because the helper's fixed ssh invocation could not negotiate that unit's
rsa-only host key, and **a hand-run ssh test with sensible options passed at the same
moment.** Had the harness shelled out to `ssh` itself — the obvious way to "test the
channel" — it would have supplied working options, reported success, and inherited exactly
the blind spot of the manual check it exists to cross-examine.

🔑 **The general form: to check whether a program's channel works, read the effect the
program produced — never reconstruct the channel yourself.** A reconstruction is a
different client with different options, and it is biased toward passing, because whoever
writes it knows which options are needed.

**5. 🔴 Never use a PROXIED transport as a reachability probe — and check whether yours
is one.** On this workstation `HTTPS_PROXY` is set and internal hosts are **not** in
`NO_PROXY`, so anything that honours proxy environment silently routes through a local
proxy. An HTTP `502` or timeout then means *"the proxy could not reach the target"*, which
is equally consistent with **the target being down** and **the proxy being broken** — the
response cannot separate them. It has already produced a wrong-looking reading on a camera
CGI, where a `502` was read as one data point for "the camera is down"; it happened to be
right, but only because ARP and ping from two vantages had already settled it.

⚠️ **This harness was itself affected, which is why the note is here rather than in
someone else's file.** `websockets` ≥ 14 defaults to `proxy=True`, so **every verification
run before 2026-08-11 went through the proxy.** That corrupted no `PASS` — a proxy
relaying real HA JSON relays the truth, and the values were internally consistent — but it
made every possible *failure* uninterpretable, and a verifier whose failures cannot be
read has lost the half that matters. It now pins `proxy=None` and **prints the transport
it pinned**, because an unstated transport is precisely what made the ssh defect above
invisible: the check and the program under test were using different clients, and nothing
said so.

⇒ **Pin your transport; do not inherit one.** For genuine reachability, use the unproxied
primitives in increasing strength: **ARP presence → ping → ssh `:2222`**. 🔴 And never
`echo > /dev/tcp/host/port` against a vendor port — that connects *and writes a newline*,
which has already de-provisioned a device on this network.

### What the harness cannot settle

🔴 **Emission.** Whether sound left the speaker is decidable only by an ear in the room.
Delivery can be logged; emission cannot, and every attempt in this project to infer the
second from the first has eventually been retracted. Stage G asks, records the answer as
the answer, and derives nothing.

⚠️ **A long reply produces no record even on success.** `shell_command` has a fixed 60 s
ceiling that cannot be set per command; a run killed there never writes its result, so
the successful runs are precisely the ones that can go undocumented. Ask for a **short**
reply on the first confirming tap.

⚠️ **A tap during HA's multi-minute startup is silently dropped** — triggers are held
until HA finishes booting. It chimes and does nothing, indistinguishable from a fault.

### Exit codes — the third one is the point

```
0  every stage PASSED
1  a stage FAILED — something measured is wrong
2  usage / auth / transport — nothing was measured
3  INCONCLUSIVE — a stage obtained no evidence either way. NOT a pass.
```

🔑 **The harness was validated against both controls before being trusted**: run against
a unit that is *not* deployed, every stage reports the bad thing; run against the working
reference unit, every stage passes. A verifier that has only ever been pointed at working
hardware has demonstrated nothing.

⚠️ **One path is UNRUN and says so here rather than being discovered later: stage H's
happy path.** Its refusal branch is exercised (against a unit with no gain entity, where
it declines without writing) and its service-call shape is verified against live HA on an
inert target — but no echo has ever been observed by this tool, because observing one
requires writing to a real camera. Exercise it in the first apply window, on a unit
already confirmed working by the other stages, and treat a `FAIL` there as *possibly the
stage's own bug* until it has succeeded once.

---

## Rollback, per stage

| stage | undo |
|---|---|
| 7 HA package | delete `packages/icam365_<slug>.yaml`, redeploy. Entities vanish; MQTT-discovered ones stay (they are the agent's). |
| 6 camera-side | `deploy-camera.sh <name> <ip> --revert --commit` — restores the vendor hook byte-identically and removes the store |
| 5 broker user | remove the `logins:` entry in the HA UI, restart the add-on; ⚠️ verify the *other* consumers reconnect |
| 4 go2rtc | delete the stanza; the camera tile keeps working (it uses the snapshot URL, not the stream) |
| 3 enroll | remove the Generic Camera entry and the DHCP reservation |
| 1–2 provision/bind | ⚠️ **not remotely undoable.** Re-provisioning needs the setup AP, i.e. a physical visit. |

🔑 **The rollback ladder is safe going down and expensive at the bottom.** Everything
HA-side is reversible from a keyboard; everything camera-side above the WiFi config is
reversible over ssh; the WiFi config itself is a field trip. Sequence the risky work
accordingly — HA-side first, camera-side second, and never re-run `/setwifi` on a unit
that is working.

---

## What is still not solved

| item | state |
|---|---|
| **Reboot persistence** | 🔴 blocked on the broker question. Camera reboots wipe `/tmp`; the unit returns **wrong and loud, silently** |
| **Broker containment** | 🔴 unavailable on this broker, and **deferred by JP (2026-08-11)** — units ship on the shared `homeassistant` credential behind an explicit consent flag. Honest label: *shared identity, unscoped authority*. Expires if broker authorisation is fixed or a side broker appears |
| **Hook path `/bak` vs `/home`** | ⚠️ unresolved; needs one observation on a live unit |
| **`--verify-run` on real hardware** | ⚠️ loopback-proven only |
| **Emission** | ⚠️ per unit, by ear, once. Not transferable between units |
| **Gain level per room** | ⚠️ the approved level is a *reference-unit* measurement. The **ceiling** transfers (it keeps every reachable level clear of the siren); the *taste* does not |

---

## Related

* [`security.md`](security.md) — read first; the unauthenticated password disclosure
* [`provisioning.md`](provisioning.md) — the AP-mode recipe, its scope banner, and the
  WiFi-config deletion
* [`button-and-push-to-talk.md`](button-and-push-to-talk.md) — the GPIO button, the
  tap-vs-hold rule, and the assist chain
* [`audio-media.md`](audio-media.md) — `playaudio`, the A-law format, the gain ladder and
  the siren
* [`home-assistant.md`](home-assistant.md) — the HA-side integration and the codec lie
* [`method.md`](method.md) — checks that pass while measuring the wrong thing. This page
  is an application of it; read it before designing a new stage
