# Imaging controls — native image flip, and the control-command surface (57.x)

Reverse-engineered from `/bak/p2pcam.sqfs` + the decompiled app, verified by effect
on icam365-02 (57.x Augentix, SC1346 sensor). **[M]** measured, **[S]** from strings/
disasm, **[I]** inferred.

## 🔑 Native image flip — the right layer, fixes every consumer

The orientation is `sensor_position` in **`/bak/hwcfg.ini`** (corroborated by
`<SensorPosition>` in `hardinfo.bin`). It is read by `p2pcam` and applied in the
ISP/sensor path **before encode**, so RTSP (`/0/av0`,`/0/av1`), `:8001/snapshot`,
recordings, and anything downstream (HA, Frigate) all see the corrected image. It
is NOT a viewer-side transform. **[M]**

**Verified value mapping (this board, A-B tested):** for an **upside-down mount**,
`sensor_position = 0` yields an upright image. Confirmed by effect, not eyeball:
the OSD timestamp is composited AFTER the flip so it is upright either way — the
test compares a fresh frame to the 180°-rotated baseline (MAD 7.7 vs rotated vs
88.8 same-orientation = decisively flipped). **[M]** The full 0/1/2/3 semantics
were not exhaustively mapped; settle any other value the same way.

### Applying it (reversible)

```sh
# backup first (both already on-device: /home/hwcfg_bak.ini, /home/hwcfg.ini.preflip)
mount -o rw,remount /bak
sed -i 's/^sensor_position = .*/sensor_position = <value>/' /bak/hwcfg.ini
sync && mount -o ro,remount /bak
```

- 🔴 **`/bak` is jffs2 mounted READ-ONLY** — remount rw first (the vendor's own
  `mountBakRW` idiom), and put it back ro. `/home` is the rw partition.
- 🔴 **`p2pcam` reads this only at boot — a reboot is required** (no service
  restart). And `p2pcam`'s **exit path runs the flash check**, so confirm **no
  `firmware.bin`** exists anywhere before rebooting (the delayed-brick hazard).
- Vendor-sanctioned editor: `/bak/DF_CfgTool` (appends `key = value`).
- ❌ Dead end: the `*_sensor_position` marker files are per-sensor and none match
  this board's SC1346 — they grep beautifully and do nothing.

## Control-command surface (from the decompiled app + p2pcam strings)

The camera does far more than its ONVIF surface admits. Command inventory:

| control | get / set | notes |
|---|---|---|
| `AiDetect` | 814 / 812 | `(mask, flags)` bitfield — per-class detection |
| `MotionTrack` | 32800 / 32802 | auto-tracking ("AI frame" follow) |
| `MotionDetect` | 806 / 804 | |
| `EventDetect` | 798 / 796 | |
| `Ptz` | 4096/4097 get, 1032/1034 set | stepper; `motor_pins 23,22,66,67,14,15,26,27` |
| `df_set_flip` / `df_isp_daynight` / `df_set_fps` | — | vendor ISP command table |
| `setMiPiSwitchChannel` | — | sensor channel switch (dual sensor) |
| Preset, Cruise, Alarm, NightVision, Led, Speaker, Microphone, WiFi, Storage, Recording, Osd | — | get/set exist |

## 🔴 57.x GPIO map (from THIS unit's hardinfo.bin) — and the rule that does NOT transfer

| function | GPIO | | function | GPIO |
|---|---|---|---|---|
| IrCut1B | **80** | | SpeakerCtrl | 64 |
| IrCut2B | **79** | | BoardReset | 6 |
| IrCtrl | 77 | | CallKey + SmokeAlarm | 17 (shared) |
| WhiteLight | 12 | | **WifiCtrl** | **-1 (not fitted)** |
| AlarmLight | 10 | | | |

> 🔴 **On 57.x the IR-cut H-bridge is 79/80. GPIO 14/15 are PTZ MOTOR pins here.**
> The repo's "never drive 14/15" is a 47.x/Anyka rule — on this board it would
> guard the wrong pins and leave the real H-bridge unprotected. Always read the
> pair from *this* unit's `hardinfo.bin`.
>
> ✅ **`WifiCtrl = -1`** — no shared 4G/WiFi control pin on this board, so the
> "sever your own network" hazard from the 47.x sibling does not exist here.

Source: morpheus RE session 2026-08-08; scratch RESULT.md archived separately.
