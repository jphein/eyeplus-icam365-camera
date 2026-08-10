# Audio and media on 57.x — the speaker, the microphone, and the CGI that drives them

> ## 🔴 PLATFORM SCOPE: **Augentix 57.x only.** [M]
>
> Everything here is measured on 57.x units or read out of a 57.x `/bak` partition
> (`p2pcam.sqfs`, kernel `3.18.31`). **47.x xmedia is a different platform** with a different
> vendor binary (`/p2pcam/ipc`, not `/p2pcam/p2pcam`) and a `:8001` that already differs on
> `/snapshot`. **Nothing on this page may be assumed to hold there.** See
> [vendor-api.md](vendor-api.md) for the platform split.

**[M]** measured · **[S]** read from the vendor binary/scripts · **[I]** inferred.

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
rtsp://<cam>:554/0/av0     H.265 video + pcm_alaw (G.711 A-law), 8000 Hz, mono, 40 ms ptime
```

Always on, no auth, no mute control found. **[M]** The mic needs no vendor channel — it is simply
the second track. See [driving-the-camera.md](driving-the-camera.md) for the vendor-channel audio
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

⚠️ **Do not assume `/tmp/VOICE/alarm.wav` exists.** The factory script's example path names a clip
that is **not in this unit's `VOICE.tgz`** (11 clips: `AddSuccess`, `ConnectFail`, `NoId`,
`PasswordError`, `Reset`, `RouterConnect`, `ServerConnect`, `UpgradeSuccess`, `WaitWifiConfig`,
`WiredAdd`, `WiredConnect` — no `alarm.wav`). `p2pcam` references many more clip names than any
one unit ships. **List `/tmp/VOICE/` on the actual camera before hardcoding a path.** **[M]**

---

## ✅ Volume — SETTLED: it is the ALSA simple mixer, `Gain(Out)`, 0–73

**Speaker volume is an ordinary ALSA simple-mixer control.** **[M]**

| | |
|---|---|
| **The control** | `Gain(Out)`, **range 0–73, 1 dB per step**, observed at **42** |
| **How to see it** | `LD_LIBRARY_PATH=/tmp amixer scontents` — **9 simple controls** appear |
| **Who drives it** | `p2pcam`, via `snd_mixer_selem_set_playback_volume_all`, using the same `/tmp` lib (confirmed in `/proc/<pid>/maps`) |
| **When** | **Applied once at `p2pcam` start. It is NOT re-read live** |
| **HTTP verb?** | ❌ **None.** There is no volume endpoint on `:8001` |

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
* ✅ **[I] A live change should not need flash at all.** `Gain(Out)` is a hardware mixer control;
  setting it directly (`LD_LIBRARY_PATH=/tmp amixer sset 'Gain(Out)' <n>`) ought to take effect
  immediately and survive until the next boot, since `p2pcam` does not re-read it. **Untested** —
  but if it holds, an HA volume slider needs **no flash write and no reboot**, only a shell. **That
  is the experiment worth running before anyone remounts `/bak`.**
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
* ✅ **Staging transport: SSH.** `cat > /tmp/VOICE/<hash>.wav` over an SSH channel from HA works and
  is the path the integration uses. **[M]** (measured by the HA-side work, not on this page). See
  [root-access.md](root-access.md) for how shell access is obtained.
  ⚠️ **Remember `/tmp/VOICE` is a tmpfs** — a staged clip is gone after a power cut, so the uploader
  must be able to re-push on demand rather than assuming a clip is still there.
  🔴 **Do not reach for the `CTP/1.0` `writefile` surface below for this.** It is *not* the
  integration path, and probing it is a write to an unmapped vendor port.
* **One toucher.** A `media_player` polling a camera is another agent touching that device.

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
| 5 | **How to upload a file to `/tmp/VOICE/`** | **SSH — `cat > /tmp/VOICE/<name>.wav`.** In use by the HA integration **[M]**. ⚠️ tmpfs, so it does not survive a reboot. 🔴 The `CTP/1.0` `writefile` surface is **not** this answer and is not to be probed for it |

### 🟡 Still open

| # | Question | Blocks |
|---|---|---|
| 4 | Does the decoder accept **16-bit PCM**, or is A-law mandatory? *(needs a playback test)* | HA transcode step |
| — | *(the `CTP/1.0` `writefile` surface remains **[S]**/unproven — routed as separate **security** work, not an audio task)* | — |
| 6 | The **`voice_volume` → `Gain(Out)` mapping** — a **one-point fit** (`6` ↔ `42`). *Change it, restart `p2pcam`, read the gain back: a reading of `14` confirms* | a slider driven from `hwcfg.ini` — **not** one driven from `Gain(Out)` |
| 7 | Is **`Gain(Out)` settable live**, and does it stick until reboot? *(one `amixer sset` answers it)* | whether a volume slider needs flash at all |
| 8 | What does **`talk_volume`** drive? Unmapped; plausibly one of the other 8 simple controls | two-way-talk level |
| 9 | `playaudio` **`name` / `sec` / `mode`** parameters | nothing critical — nice to have |
| 10 | Are the other 39 dispatch-table endpoints real? (`redled` was **not**) | see [vendor-api.md](vendor-api.md) |

---

## Provenance

Live-camera measurements — the `playaudio` confirmation, the exclusive ALSA device hold, and the
whole `Gain(Out)` / `LD_LIBRARY_PATH` volume resolution — were taken this session on a single 57.x
unit **by its sole toucher**, one agent at a time throughout.

Everything marked **[S]** was read from an **archived flash dump** (`/bak` jffs2 → `auto_test.sh`,
`start.sh`, `hwcfg.ini`, `VOICE.tgz`; `p2pcam.sqfs` → `p2pcam`), **not** from a live device.

⚠️ **The two sources are kept separate on purpose.** The archive is a *different unit* from the one
measured: `hwcfg.ini` there is nine bytes with no `voice_volume` at all, while the live unit has
`voice_volume = 6`. **Do not read a value from one and a behaviour from the other** — that is how
the `unique_id` and "cam #N" attribution errors got into this repo.
