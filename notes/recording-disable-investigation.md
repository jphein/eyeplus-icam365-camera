# Disabling SD motion recording at the source — investigation (47.x xmedia)

Session note, 2026-08-08. Kept in `notes/` (session history) deliberately — the
practical answer is in `scripts/card/agent-boot-hook.sh` (the janitor); this
records *why* the cleaner routes were tried and rejected, so nobody re-treads it.

## Question
Stop the vendor app writing motion clips (`YYYYMMDD-HHMMSSM.mp4`) to the SD card
at `/mnt/mmc01/0/<date>/`, without the phone app.

## What was measured (from the `ipc` binary + a live unit)
- **The config is `/home/rec.ini`**, section header literal **`[rec]`**, keys
  case-insensitive `key=value`. Keys: `enabled`, `sizelmt`, `timelmt`,
  `alrmtrgrec` (alarm/motion-triggered recording), `vstrm`, `record_audio`, plus
  `tsN=` schedule sections. A partial file is safe (unknown keys ignored, missing
  keys keep defaults).
- **The file did not exist** on the unit — the app runs on built-in defaults.
- 🔴 **`enabled=0` and `alrmtrgrec=0` are ALREADY the running defaults** (found in
  the defaults initialiser, not from strings). The camera records motion clips
  *with those values in effect*, so a `rec.ini` setting them changes nothing.
  The obvious "off switch" is a no-op.
- **`tsN=` schedule syntax** (decoded): `<flag><id>;<mask>;<start>-<end>[,...]`,
  flag `_`=0 / `+`=1, times `%d:%d:%d`, max 10 sections. The one code path that
  *provably* declines to record is the schedule gate (`stop recording due to not
  scheduled...`).

## What was TRIED and REFUTED by effect
**File B** — an active never-matching schedule, the best-reasoned hypothesis:
```
[rec]
enabled=1
alrmtrgrec=0
ts0=+1;0x7f;00:00:00-00:00:00
```
Written to `/home/rec.ini`, rebooted, verified by effect: **a new `…M.mp4`
appeared within ~2 min of boot — recording continued.** File B did not work.
`rec.ini` was reverted (`rm`); absence is the known-good default state.

**Conclusion:** the motion clips are not gated by the `rec.ini` struct in the
running state. They are driven by another path — `SDRecordMode` /
`TCI_CMD_SETRECORD_REQ` / `RemoteRecordConfig` (runtime/cloud-set) or
`sdRecordTask` / `doSdRecMode`. A true disable would need to follow *that* path,
which is deeper RE for marginal gain over the janitor.

## Also refuted (don't re-check)
- **`devParam.dat`** holds no recording/schedule config — zero hits for
  record/schedule/motion/alarm; it is ONVIF profile + credential material.
- **ONVIF recording service does not exist** on this firmware — `media2` is
  encoder-config only; no `CreateRecording`/`RecordingJob`/`SetRecordingJobMode`.
- **`umount`/mount tricks won't work** — `start.sh` umounts `/mnt` and the app
  mounts its own point, so it controls its own card mount.

## The working answer
The **boot-hook janitor** (`scripts/card/agent-boot-hook.sh`, block 2) — deletes
the vendor date-dirs on a timer, preserving `/agent`. It does not stop the app
recording; it keeps the card clear, which is the practical goal.

⚠️ If a durable *source* disable is ever needed: the lever to chase is
`SDRecordMode` / `setSdRecordMode mode->%d`, not `rec.ini`. And note the app can
rewrite `rec.ini` from a cloud push (`RemoteRecordConfig`,
`device/record/config_update_report`), so even a working file edit could be
clobbered — re-check its md5 after any such fix.
