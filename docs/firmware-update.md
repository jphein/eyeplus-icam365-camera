# The firmware update path — read this before triggering one

**Recovered 2026-08-07 entirely from flash dumps we already held.** No camera was
put at risk to learn any of it, and none needs to be to learn the rest.

> 🔴 **The one thing to know.** The download and the flash are **separate events,
> separated by a reboot.** A camera that has downloaded an update has *not* yet
> modified a single byte of flash. That gap is where the whole risk profile lives —
> see [§4](#4-how-to-capture-one-without-flashing-anything).

---

## 1. Where it comes from

| | |
|---|---|
| OTA service | `http://ihome-ota-service.tange365.com/` **[M]** |
| staging variant | `http://ihome-ota-service.test.tange365.com/` **[M]** |
| transport | **plain HTTP** — like every other part of this cloud |
| trigger | socket.io event **`version_update`** **[M]** |
| handler | `_ExtractUpgradeInfoAndStartUpgradeThread` → `HttpFirmwareUpgrade` **[M]** |

The camera **never polls for updates.** It announces what it is in the socket.io
handshake and waits to be told:

```
%s?uuid=%s&transport=websocket&target=device&firmware_id=%s&current_version=%s&sdkver=%d
```

That format string is lifted verbatim from `p2pcam`. **The cloud decides**, by
comparing `current_version` against whatever it holds — `uuid:%s, last_version:%s,
_dev_info.firmware_ver:%s` is the log line where that decision lands.

**Where the reported version comes from:** `/home/otaversion.conf`, an 8-byte file
holding the bare version string (e.g. an `57000200`-shaped value). `firmware_id`
comes from `<FirmwareIdent>` in `/bak/hardinfo.bin`. Both are **[M]** — read off a
dump, and the value matches what the handshake was observed sending.

> ⚠️ **47.x xmedia units have no `/home/otaversion.conf` at all** — checked on a live
> one. Everything on this page is the **Augentix 57.x** path unless stated. Do not
> assume it transfers; this repo has been bitten by exactly that assumption twice.

## 2. The payload shape — and why it is already familiar

The `version_update` payload carries the same keys as the AI-model delivery we
already reverse-engineered: **`filename`, `filesize`, `md5`, `desc`**, and the app
reaches `app/device/fileinfo` for it. **[M]**

**This is the same file-delivery mechanism, reused.** Which has a large consequence:
anything that can serve `fileinfo` can serve firmware. Our local cloud already
implements that endpoint for the model file — **it is one payload away from being
able to flash these cameras.** Treat that as a loaded weapon, not a feature.

## 3. What actually writes flash

Two paths, and **neither writes flash at download time.**

**Network OTA** — downloads to `/home/firmware.bin`, verifies, reboots. The write
happens on the *next boot*, in `/bak/start.sh`:

```sh
BOARD_ID=$(getHwInfo BoardType)

#upgrade flash firmware
if [ -f /home/firmware.bin ]; then
	mountBakRW
	sdc_tool -d $BOARD_ID -c /home/model.ini /home/firmware.bin
	rm -f /home/firmware.bin
	mountBakRO
fi
```

**SD card** — the same tool, from `/mnt/firmware.bin`, distinguished by a marker:

```sh
if [ -f /mnt/firmware.bin ]; then
	mountBakRW
	sdc_tool -d $BOARD_ID -c /home/model.ini /mnt/firmware.bin
	if [ -f /mnt/OTA ]; then          # OTA: consume the image
		rm /mnt/firmware.bin -f
		rm /mnt/OTA -f
	else                              # factory test: leave it, flag it
		touch /opt/upgrading
	fi
	mountBakRO
fi
```

Three things worth pulling out:

* **`sdc_tool -d $BOARD_ID`** — the flash is **board-type gated** (`<BoardType>` from
  `hardinfo.bin`). A wrong-board image is *expected* to be rejected. **[I]** — the gate
  is visible in the invocation; that it actually refuses has **not** been tested, and
  is not something to test on a camera you want back.
* **`/home/model.ini` is a second required input.** An OTA that delivers only
  `firmware.bin` is incomplete. Do not hand-place one file and reboot.
* **The SD path needs no cloud, no account and no network.** It is the *most* dangerous
  path in this project and the easiest to trigger by accident — a stray `firmware.bin`
  at the card root flashes on the next boot with no prompt and no confirmation.

**Verification does exist:** `md5s:%s, ota->md5:%s`, `firmware file verify failed`,
`Invalid firmware`, `Unsupported Firmware Media Type!`. On success:
`Device upgrade successful, rebooting in 5 seconds! !` **[M]**

There is also an ONVIF-side path — `/onvif/upgrade`, `onvif://www.onvif.org/firmware/%s`
— **[M]** as strings, **[I]** as a working route. Unprobed. It would be a LAN-only flash
with no cloud involved.

## 4. How to capture one without flashing anything

**The download is plain HTTP.** So the image can be lifted straight off the wire, the
way the AI model was:

```
tshark -r capture.pcap --export-objects http,outdir
```

🔑 **Do not hand-roll TCP reassembly for this.** It has already produced a plausible
firmware-sized file with a wrong hash in this project — 19,492 bytes short, and only
the vendor's own advertised md5 caught it. The payload carries `md5`; **check the
extracted file against it before believing you have the image.**

Three options, in increasing risk:

1. **Fetch it ourselves.** Once a `version_update` payload is seen, the `url` in it is
   an ordinary HTTP URL. It can be fetched from a workstation with `curl`. **No camera
   is involved and nothing is flashed.** This is the preferred route.
2. **Capture the camera's own download, then delete it.** Open a scoped WAN window for
   **one** address, capture, and remove `/home/firmware.bin` before the reboot
   completes. ⚠️ **The advertised window is 5 seconds** — assume you will lose the race,
   and only do this on a unit you are willing to have flash.
3. **Let it flash.** Only on a camera JP has designated expendable.

> **Options 1 and 2 both need one `version_update` to be observed first**, which needs a
> real update to exist for this `firmware_id`/`current_version` pair. If the vendor has
> nothing newer, **no window will produce anything** — and that silence must not be read
> as "the mechanism doesn't work."

## 4a. What the vendor actually offers right now — **nothing**, measured

**2026-08-07.** Both firmware families were asked directly, from a workstation, by
connecting to the vendor's socket.io endpoint in the device role with each device's
**true** `uuid` and **true** `current_version`. **[M]**

| firmware_id | current_version | `version_update` pushed? |
|---|---|---|
| `aj_ipc_hc2_001` (Augentix 57.x) | `57000200` | **no** |
| `aj_ipc_pip_002` (xmedia 47.x) | `47000200` | **no** |

**Both are already on the newest image the vendor serves.** That is why no firmware
was downloaded: not because the request failed, but because there was nothing to get.

> 🔑 **This is an armed negative, not a silent one.** Each session received four other
> pushes on the same channel — `timezone`, `bind`, `service`, `oss_token_update`. The
> push path demonstrably worked, so a `version_update` would have been seen. Compare
> the [armed-instrument rule](method.md#-an-instrument-that-is-switched-off-looks-exactly-like-a-negative-result):
> without those four events this result would have been worthless.

**Deliberate choice worth keeping:** the query sent each device's *real* version rather
than a falsified older one. A spoofed low version would very likely have produced a
firmware URL immediately — **and written a wrong version state for a camera we own**,
which that camera would later inherit. The honest query answers the same question and
leaves nothing behind. **If a spoofed query is ever run, do it with a `uuid` that
belongs to no physical device.**

**No camera was involved in any of this** — no WAN window, no firewall change, no
device traffic. The only host that talked to the vendor was the workstation.

**Re-run it when either version changes**, or when a unit reports a `firmware_id` not
in the table above.

## 5. Hazards

* 🔴 **`firmware.bin` at an SD card root flashes on next boot.** No prompt. This is the
  one action here that bricks rather than inconveniences. Keep the fleet card clean.
* 🔴 **Never point a camera at an OTA service you do not control the contents of** —
  including our own local cloud, which now demonstrably *could* serve one.
* ⚠️ **A downloaded update survives a power cut.** `/home` is persistent. A camera that
  downloaded and lost power will flash when it comes back, whenever that is.
* ⚠️ **`/opt/upgrading` is left behind by the factory-test path**, not the OTA path.
  Its presence says which route was taken.

## 6. Incidental finds from `hardinfo.bin`

The GPIO map is **declared in XML on the device**, not hardcoded:

| field | value |
|---|---|
| `IrCtrl` | GPIO 77 |
| `IrCut1B` / `IrCut2B` | GPIO 80 / 79 |
| `WhiteLight` | GPIO 12 |
| `ALarmLight` | GPIO 10 |
| `SpeakerCtrl` | GPIO 64 |
| `BoardReset` | GPIO 6 |
| `CallKey` **and** `SmokeAlarm` | **both GPIO 17** |

⚠️ **`CallKey` and `SmokeAlarm` are the same pin.** Whatever that means physically, code
that treats them as independent is wrong on this board. **[M]** from the XML; the
physical consequence is **[I]** and untested.

> This map is **per-board**, read at boot via `getHwInfo`. It is **not** the pin set
> named in the sibling Anyka unit's IR-cut trap — do not carry pin numbers between
> devices. Read `hardinfo.bin` on the unit in front of you.

## See also

* [`method.md`](method.md) — why the md5 check above is not optional
* [`root-access.md`](root-access.md) — the SD-card boot path that `start.sh` also serves
* [`provisioning.md`](provisioning.md) — the socket.io handshake this rides on
