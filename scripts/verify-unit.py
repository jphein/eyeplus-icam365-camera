#!/usr/bin/env python3
"""Verify one deployed iCam365 voice unit BY EFFECT, over Home Assistant's
WebSocket API.

    HA_TOKEN=... scripts/verify-unit.py --slug <slug> --macflat <macflat> \
        --ha-ws wss://<ha-host>:8123/api/websocket

Read-only. It sends no camera command, publishes no MQTT, plays no audio and
changes no state. The only thing it asks a human to do is press the button.

═══════════════════════════════════════════════════════════════════════════════
🔴 THE ONE RULE THIS TOOL EXISTS TO ENFORCE: A CHECK MUST BE ABLE TO FAIL
═══════════════════════════════════════════════════════════════════════════════

Every stage below is annotated with **how it says the bad thing**. That is not
decoration — this project's recurring defect is the check that passes while
measuring the wrong thing, and a verification harness is the single easiest place
to build one. If you add a stage, add its failure mode in the same commit, and
convince yourself the stage can produce it.

🔴 NEVER READ `home-assistant.log` FROM THIS TOOL. MEASURED on this instance
   (2026-08-11), and it is worse than the obvious version of the trap:

       /config/home-assistant.log        DOES NOT EXIST
       /config/home-assistant.log.1      174 MB, last written 29 Nov 2025
       /config/home-assistant.log.fault  0 bytes, recreated at each HA start

   * `grep home-assistant.log` → no such file → a shell pipeline reports zero
     errors, which reads exactly like a clean run. **Passing by measuring
     nothing.**
   * The natural fix — glob it, `home-assistant.log*` — is worse still: it finds
     a 174 MB file of real, plausible, timestamped WARNING and ERROR lines from
     **nine months ago**, and reports them as today's. A verifier that invents
     failures is no better than one that invents successes.
   * `.log.fault` is the third face of it: present, freshly dated, and empty
     unless the process died hard. "No faults" from a file nothing writes to.

   The live instrument is the WebSocket command `system_log/list`, which reads
   HA's in-memory ring. Stage E uses it, with its own limits stated.

═══════════════════════════════════════════════════════════════════════════════
🔴 EVIDENCE MUST COME FROM THE SUBSCRIBER SIDE — MQTT QoS 0 HAS NO ACK
═══════════════════════════════════════════════════════════════════════════════

Measured during the broker investigation (task #8): **a denied or dropped publish is
invisible to the publisher.** These topics are QoS 0, so there is no acknowledgement
to withhold — the broker simply does not deliver, and the client's `send()` succeeds.

⇒ **The camera agent cannot detect its own broker or ACL misconfiguration.** It
  publishes, exits 0, logs "published", and reports healthy while HA receives
  nothing. So the following are FORBIDDEN as evidence in this file, and none of them
  is used:

      ✗ the agent's exit code            ✗ `ps` showing the agent alive
      ✗ the agent's own stderr/log       ✗ "published OK" from anywhere on-camera
      ✗ a retained value that may predate the current process

  Every stage below reads what **HA actually received** instead. This is the repo's
  verify-effects law in MQTT form, and it holds even while the agent still uses HA's
  own broker account: any future ACL or broker change would fail exactly this way —
  silently, on the side that reports success.

🔑 **AND THE INVISIBILITY IS BIDIRECTIONAL, which is the part worth building for.**
  The mirror of Lucid's finding: HA's publishes to the camera's `.../set` topics are
  *also* QoS 0, so `number.set_value` returns success whether or not the camera ever
  receives the command. For that direction the subscriber IS the camera, and its only
  observable is the state it echoes back. So the atom of verification here is not a
  publish and not a read — it is a **round trip**, which is stage H.

═══════════════════════════════════════════════════════════════════════════════
WHAT THIS CAN AND CANNOT SETTLE
═══════════════════════════════════════════════════════════════════════════════

It can settle: the entities exist and belong to THIS unit; the control plane is
live rather than merely remembered; the tap reached HA; the reply was rendered
and dispatched.

🔴 It cannot settle EMISSION. Whether sound left the speaker is decidable only by
   an ear in the room. "Delivered" and "played" have been distinguishable in this
   project only by a human, and every attempt to infer the second from the first
   has eventually been retracted. Stage F therefore asks, records the answer as
   the answer, and never derives it.

Exit codes, and the third one is the point:

    0  every stage PASSED
    1  a stage FAILED — something measured is wrong
    2  usage / auth / transport problem — nothing was measured
    3  INCONCLUSIVE — a stage could not obtain evidence either way. NOT a pass.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import re
import sys
import time

try:
    import websockets
except ImportError:                                            # pragma: no cover
    print("verify-unit: needs the `websockets` module (pip install websockets)",
          file=sys.stderr)
    raise SystemExit(2)

# The five entities the on-camera agent publishes over MQTT discovery, as
# (registry suffix, unique_id suffix). BOTH halves are checked on purpose:
#   * the unique_id carries the MAC  -> proves the entity belongs to THIS camera
#   * the entity_id carries the slug -> proves the agent was launched with the
#     right label
# A unit whose agent was relaunched unlabelled passes the first and fails the
# second, and nothing else in the system reports that.
MQTT_ENTITIES = [
    ("event.icam365_{slug}_talk_button", "icam365_{macflat}_button"),
    ("number.icam365_{slug}_speaker_gain", "icam365_{macflat}_gain"),
    ("number.icam365_{slug}_chime_volume", "icam365_{macflat}_chime"),
    ("binary_sensor.icam365_{slug}_capture_alive", "icam365_{macflat}_capture"),
    ("sensor.icam365_{slug}_uptime", "icam365_{macflat}_uptime"),
]

# Emitted by the HA package generator, not by the agent.
PACKAGE_ENTITIES = [
    ("media_player.icam365_{slug}_speaker", "icam365_{macflat}_speaker"),
]

# The agent's heartbeat is 60 s (HEARTBEAT_MS in icam365_mqtt_agent.c, and
# confirmed by effect: `sensor.*_uptime` last_updated advances about once a
# minute). Sample twice with margin, or a live agent reads as a dead one.
HEARTBEAT_S = 60.0
DEFAULT_SETTLE_S = 75.0

_MACFLAT = re.compile(r"^[0-9a-f]{12}$")
_SLUG = re.compile(r"^[a-z0-9][a-z0-9_]*$")

PASS, FAIL, INCONCLUSIVE = "PASS", "FAIL", "INCONCLUSIVE"


class Report:
    """Accumulates stage verdicts. INCONCLUSIVE is tracked separately from FAIL
    because collapsing them is how a harness starts lying in the safe-looking
    direction."""

    def __init__(self) -> None:
        self.rows: list[dict] = []

    def add(self, stage: str, verdict: str, detail: str,
            evidence: object = None) -> None:
        self.rows.append({"stage": stage, "verdict": verdict, "detail": detail,
                          "evidence": evidence})
        mark = {PASS: "✅", FAIL: "🔴", INCONCLUSIVE: "⚠️ "}[verdict]
        print(f"{mark} {stage:<28} {verdict:<12} {detail}", flush=True)

    def exit_code(self) -> int:
        if any(r["verdict"] == FAIL for r in self.rows):
            return 1
        if any(r["verdict"] == INCONCLUSIVE for r in self.rows):
            return 3
        return 0


class HA:
    """Minimal HA WebSocket client. One connection, sequential ids."""

    def __init__(self, url: str, token: str) -> None:
        self.url, self.token, self._id, self.ws = url, token, 0, None

    async def __aenter__(self) -> "HA":
        # 🔴 `proxy=None` — DIRECT, DELIBERATELY, IGNORING AMBIENT PROXY ENV.
        #
        # `websockets` >= 14 defaults to `proxy=True`, i.e. "obey HTTPS_PROXY". On the
        # workstation this is run from, HTTPS_PROXY IS set and the HA host is NOT in
        # NO_PROXY — so by default every connection here goes through a local proxy.
        # MEASURED 2026-08-11: every verification run of this harness before this
        # change did exactly that.
        #
        # It did not corrupt any PASS — a proxy that returns real HA JSON is relaying
        # the truth, and the values were internally consistent. The damage is to the
        # FAILURES: a proxied transport failure is equally consistent with "HA is
        # down" and "the proxy is broken", and the response alone cannot separate
        # them. A verification tool whose failures are uninterpretable has lost
        # exactly the half that matters.
        #
        # 🔑 Same lesson as the ssh host-key defect, one layer up: it is not enough to
        # know which CLIENT talks to the target — the client's own configuration is
        # part of the measurement. So this tool pins its transport instead of
        # inheriting one, and prints what it pinned.
        self.ws = await websockets.connect(self.url, max_size=None, proxy=None)
        await self.ws.recv()                                   # auth_required
        await self.ws.send(json.dumps({"type": "auth",
                                       "access_token": self.token}))
        if json.loads(await self.ws.recv()).get("type") != "auth_ok":
            raise RuntimeError("HA websocket auth failed — check HA_TOKEN")
        return self

    async def __aexit__(self, *_exc) -> None:
        if self.ws:
            await self.ws.close()

    async def cmd(self, payload: dict) -> object:
        self._id += 1
        await self.ws.send(json.dumps({"id": self._id, **payload}))
        while True:
            msg = json.loads(await asyncio.wait_for(self.ws.recv(), timeout=30))
            if msg.get("id") != self._id or msg.get("type") != "result":
                continue
            if not msg.get("success", False):
                raise RuntimeError(
                    f"{payload['type']} failed: "
                    f"{json.dumps(msg.get('error', {}))[:200]}")
            return msg.get("result")


async def stage_a_registry(ha: HA, rep: Report, slug: str, macflat: str) -> None:
    """A — the entities exist, and they belong to THIS camera.

    Says the bad thing when: an entity is missing (agent never published, or
    published under a different label), a unique_id belongs to another MAC, or a
    `_2` suffix exists — the tell for the shared-identity takeover, where HA
    silently renames rather than erroring.
    """
    entries = await ha.cmd({"type": "config/entity_registry/list"})
    by_eid = {e["entity_id"]: e for e in entries}
    missing, wrong, disabled = [], [], []

    for eid_t, uid_t in MQTT_ENTITIES + PACKAGE_ENTITIES:
        eid, uid = eid_t.format(slug=slug), uid_t.format(macflat=macflat)
        entry = by_eid.get(eid)
        if entry is None:
            missing.append(eid)
            continue
        if entry.get("unique_id") != uid:
            wrong.append(f"{eid} has unique_id {entry.get('unique_id')!r}, "
                         f"expected {uid!r}")
        if entry.get("disabled_by"):
            disabled.append(f"{eid} disabled_by={entry['disabled_by']}")

    # 🔴 The takeover tell. Two devices sharing a unique_id do not error — HA
    #    hands the second one a `_2` entity_id, or silently adopts the first's.
    #    Either way the symptom is a suffix nobody typed.
    suffixed = [e["entity_id"] for e in entries
                if re.search(rf"icam365_{re.escape(slug)}_.*_\d+$",
                             e["entity_id"] or "")]

    problems = []
    if missing:
        problems.append(f"MISSING {len(missing)}: {', '.join(missing)}")
    if wrong:
        problems.append("WRONG OWNER: " + "; ".join(wrong))
    if disabled:
        problems.append("DISABLED: " + "; ".join(disabled))
    if suffixed:
        problems.append(f"SUFFIXED (identity collision tell): {suffixed}")

    if problems:
        hint = ""
        if missing and not wrong:
            hint = ("  ← if ALL are missing, the agent is not publishing; if the "
                    "unique_ids exist under different entity_ids, the agent was "
                    "launched with the wrong label")
        rep.add("A registry", FAIL, " | ".join(problems) + hint,
                {"missing": missing, "wrong": wrong, "suffixed": suffixed})
    else:
        rep.add("A registry", PASS,
                f"all {len(MQTT_ENTITIES) + len(PACKAGE_ENTITIES)} entities "
                f"present, unique_ids all under {macflat}")


async def _state(ha: HA, entity_id: str) -> dict | None:
    for s in await ha.cmd({"type": "get_states"}):
        if s["entity_id"] == entity_id:
            return s
    return None


async def stage_b_control_plane(ha: HA, rep: Report, slug: str,
                                settle_s: float) -> None:
    """B — the agent is ALIVE, not merely remembered.

    🔴 AVAILABILITY IS NOT ALIVENESS, and this is the check's whole reason for
       existing. The agent's `online` is published RETAINED, and a Last Will is
       armed by a CONNECT — so an agent that dies leaves `online` retained on the
       broker, and an agent that never connects never arms a will to clear it.
       The entity therefore reads available over a dead camera. Three cheerful
       self-reports over one corpse has already happened in this project.

    The discriminating instrument is the uptime counter MOVING. Says the bad
    thing when: the sensor is unavailable/unknown, or the value does not increase
    across a window longer than the 60 s heartbeat.

    🔴 THIS IS A SUBSCRIBER-SIDE CHECK ON PURPOSE — do not "strengthen" it with an
       ssh `ps` or the agent's own log. QoS 0 has no ack, so a live agent whose
       publishes are being dropped by the broker looks perfectly healthy from the
       camera and delivers nothing to HA. A process check would turn this stage
       from the one thing that detects that into a check that hides it.
    """
    eid = f"sensor.icam365_{slug}_uptime"
    first = await _state(ha, eid)
    if first is None or first["state"] in ("unknown", "unavailable", ""):
        rep.add("B control plane", FAIL,
                f"{eid} is {first['state'] if first else 'absent'} — no heartbeat "
                f"at all")
        return

    try:
        v1 = int(float(first["state"]))
    except ValueError:
        rep.add("B control plane", FAIL, f"{eid} = {first['state']!r}, not numeric")
        return

    print(f"   … uptime {v1}s; waiting {settle_s:.0f}s for the next heartbeat "
          f"(agent publishes every 60s)", flush=True)
    await asyncio.sleep(settle_s)

    second = await _state(ha, eid)
    if second is None or second["state"] in ("unknown", "unavailable", ""):
        rep.add("B control plane", FAIL,
                f"{eid} went {second['state'] if second else 'absent'} during the "
                f"window — the agent stopped while we watched")
        return
    v2 = int(float(second["state"]))

    if v2 > v1:
        # ⚠️ ONLY THE SIGN OF THE DELTA MEANS ANYTHING. Do not "tighten" this into
        #    `abs(delta - settle) < tolerance`. The value is quantised to the 60 s
        #    heartbeat and our two reads land at unknown offsets inside those
        #    windows, so a 70 s wait legitimately shows +60 or +120 (measured:
        #    16514 → 16634 across 70 s, straddling two publishes). A tolerance
        #    check would fail correct units at random — a flaky verifier, which is
        #    worse than no verifier because it teaches everyone to re-run it.
        rep.add("B control plane", PASS,
                f"uptime {v1}s → {v2}s (+{v2 - v1}s) — the agent is publishing NOW, "
                f"not leaving a retained corpse")
    elif v2 < v1:
        # Not a failure of the check — a real event, and a specific one.
        rep.add("B control plane", FAIL,
                f"uptime went BACKWARDS {v1}s → {v2}s — the camera rebooted or the "
                f"agent restarted inside the window. On this hardware a reboot also "
                f"wipes /tmp and resets Gain(Out); re-check the deploy.")
    elif settle_s < HEARTBEAT_S + 5:
        # 🔴 A CHECK THAT CAN *ONLY* FAIL IS AS BROKEN AS ONE THAT CAN ONLY PASS, and
        #    this branch exists because the harness caught itself doing it. Smoke-
        #    tested with `--settle 3`, stage B printed a confident FAIL with a
        #    specific wrong story — "the agent is NOT publishing ... available, and
        #    dead" — about an agent that was publishing perfectly, because 3 s cannot
        #    contain a 60 s heartbeat. Every short window produces that, so below the
        #    heartbeat the frozen reading carries no information and must not be
        #    dressed as a verdict.
        rep.add("B control plane", INCONCLUSIVE,
                f"uptime unchanged at {v1}s, but the window was only {settle_s:.0f}s "
                f"and the heartbeat is {HEARTBEAT_S:.0f}s — this proves NOTHING either "
                f"way. Short --settle is for smoke-testing the harness, never for "
                f"judging a unit. Re-run with --settle {DEFAULT_SETTLE_S:.0f} or more.")
    else:
        rep.add("B control plane", FAIL,
                f"uptime frozen at {v1}s across {settle_s:.0f}s (heartbeat is "
                f"{HEARTBEAT_S:.0f}s) — the entity exists and the agent is NOT "
                f"publishing. This is exactly the retained-online case: available, "
                f"and dead.")


async def stage_c_speaker(ha: HA, rep: Report, slug: str, ip: str | None) -> None:
    """C — the speaker entity is loaded and pointed at the right camera.

    Says the bad thing when: the entity is absent/unavailable, or its `host`
    attribute disagrees with the address this unit was deployed at (a package
    copied from another unit and half-edited).

    ⚠️ It does NOT prove the ssh push channel works — that needs a real play, and
       a real play makes a sound. The channel check is
       `icam365_audio.py status --host <ip>` inside HA Core, which reports ssh
       separately from the CGI; it is in the runbook, deliberately not automated
       here, because "verify" should not be a thing that can wake the house.

    ✅ BUT `gain` IS A REAL SIGNAL ABOUT THAT CHANNEL, and it earned its keep on the
       first second unit (2026-08-11). `gain` is set only when the component's own
       helper call SUCCEEDS, so `None` means that channel has never once worked.
       On the wall it sat at `None` while the MQTT gain entity read a healthy 35 —
       two channels reporting the same quantity, one of them dead. Cause was the
       unit's rsa-only host key against a fixed `ssh_argv` that lacked
       `HostKeyAlgorithms=+ssh-rsa`; the component calls that helper for both the
       gain read AND playback, so the tap would have been chime-then-silence.

    🔑 SO: READ THE COMPONENT'S OWN ATTRIBUTE — NEVER RECONSTRUCT THE CHANNEL HERE.
       At that same moment a hand-run ssh test WITH sensible options passed. Any
       `ssh` this file shelled out to would have supplied working options too,
       reported success, and inherited the exact blind spot of the manual check it
       exists to cross-examine. To check whether a program's channel works, read
       the effect the program produced; a reconstruction is a different client, and
       it is biased toward passing because its author knows which options are
       needed.
    """
    eid = f"media_player.icam365_{slug}_speaker"
    st = await _state(ha, eid)
    if st is None:
        rep.add("C speaker entity", FAIL, f"{eid} absent — package not deployed, "
                                          f"or the platform refused to load")
        return
    if st["state"] == "unavailable":
        rep.add("C speaker entity", FAIL, f"{eid} unavailable")
        return
    host = st["attributes"].get("host")
    gain = st["attributes"].get("gain")
    if ip and host != ip:
        rep.add("C speaker entity", FAIL,
                f"{eid} points at host {host!r} but this unit is {ip!r} — the "
                f"package was copied and not fully re-pointed")
        return
    rep.add("C speaker entity", PASS,
            f"{eid} state={st['state']} host={host} gain={gain} "
            f"(gain None = never read the device yet)")


async def stage_d_automation(ha: HA, rep: Report, slug: str) -> None:
    """D — the tap automation exists and is ENABLED.

    Says the bad thing when: absent (package not deployed / rejected) or `off`.
    ⚠️ An automation with an invalid key does not degrade — HA rejects and
       DISABLES it, so `off` here is the shape of a YAML error, not of someone
       toggling a switch.
    """
    for s in await ha.cmd({"type": "get_states"}):
        if (s["entity_id"].startswith("automation.")
                and s["attributes"].get("id") == f"icam365_{slug}_ptt"):
            if s["state"] != "on":
                rep.add("D tap automation", FAIL,
                        f"{s['entity_id']} is {s['state']} — a rejected automation "
                        f"is DISABLED, not degraded; check the config for an "
                        f"invalid key")
                return
            rep.add("D tap automation", PASS,
                    f"{s['entity_id']} on, last_triggered="
                    f"{s['attributes'].get('last_triggered')}")
            return
    rep.add("D tap automation", FAIL,
            f"no automation with id icam365_{slug}_ptt — package not deployed, or "
            f"HA rejected it")


async def stage_e_errors(ha: HA, rep: Report, slug: str, since: float) -> None:
    """E — HA's own error ring, filtered to this unit.

    🔴 THE INSTRUMENT IS `system_log/list`, NOT A LOG FILE. See the module
       docstring: the file that a grep would read is either absent or nine months
       stale on this instance.

    ⚠️ TWO LIMITS OF THE RING, BOTH ABLE TO PRODUCE A FALSE CLEAN:
       1. It is CAPPED (measured: 50 entries, HA's default `max_entries`). A
          chatty unrelated integration can push this unit's error off the end, so
          "nothing found" is reported together with how full the ring was — a
          saturated ring means the absence proves less.
       2. Entries are DEDUPLICATED: `count` can be in the hundreds and
          `timestamp` is the LATEST occurrence, not the first. A months-old
          recurring warning therefore looks brand new, and a genuinely new error
          looks identical to it. `first_occurred` is reported for exactly this.
    """
    entries = await ha.cmd({"type": "system_log/list"}) or []
    needles = ("icam365", slug, "shell_command")
    hits = []
    for e in entries:
        blob = (json.dumps(e.get("source", "")) + (e.get("name") or "")
                + " ".join(e.get("message") or [])).lower()
        if any(n in blob for n in needles) and (e.get("timestamp") or 0) >= since:
            hits.append({
                "level": e.get("level"), "name": e.get("name"),
                "message": (e.get("message") or [""])[0][:160],
                "count": e.get("count"),
                "first_occurred": e.get("first_occurred"),
                "last": e.get("timestamp"),
            })

    saturated = len(entries) >= 50
    if hits:
        for h in hits:
            print(f"     {h['level']} {h['name']}: {h['message']} "
                  f"(x{h['count']}, first {time.strftime('%H:%M:%S', time.localtime(h['first_occurred'] or 0))})",
                  flush=True)
        errs = [h for h in hits if h["level"] in ("ERROR", "CRITICAL")]
        rep.add("E error ring", FAIL if errs else INCONCLUSIVE,
                f"{len(hits)} matching entries ({len(errs)} ERROR+) since the "
                f"window opened", hits)
        return

    rep.add("E error ring", PASS if not saturated else INCONCLUSIVE,
            "no icam365 entries in the ring since the window opened"
            + ("" if not saturated
               else f" — BUT the ring is FULL ({len(entries)} entries), so an "
                    f"error may have been evicted. Absence proves less here."))


async def stage_f_tap(ha: HA, rep: Report, slug: str, timeout_s: float) -> None:
    """F — the physical tap, with an ARMED reader.

    🔑 The reader is armed rather than frozen: the button event entity's STATE is
       the ISO timestamp of the last press, so it is read BEFORE the tap and the
       stage refuses to accept anything that has not ADVANCED. A frozen reference
       would let a press from hours ago certify today's deploy — that near-miss
       has already happened on this project with a stale result file, where a
       previous run's number was one step from being reported as this run's
       measurement.

    Says the bad thing when: the event timestamp never advances (the tap never
    reached HA), or it advances while the automation's `last_triggered` does not
    (it arrived and was REJECTED — the tap guard saw a hold, or HA was starting).
    """
    ev_eid = f"event.icam365_{slug}_talk_button"
    ev0 = await _state(ha, ev_eid)
    if ev0 is None:
        rep.add("F tap", FAIL, f"{ev_eid} absent — cannot arm the reader")
        return

    auto = None
    for s in await ha.cmd({"type": "get_states"}):
        if (s["entity_id"].startswith("automation.")
                and s["attributes"].get("id") == f"icam365_{slug}_ptt"):
            auto = s
    trig0 = (auto or {}).get("attributes", {}).get("last_triggered")

    print("\n   ────────────────────────────────────────────────────────────")
    print("   TAP THE PEG BUTTON ONCE. Never hold it — a hold is the factory")
    print("   reset gesture and costs a physical visit.")
    print(f"   Armed at: last press {ev0['state']}")
    print(f"             last trigger {trig0}")
    print(f"   Waiting up to {timeout_s:.0f}s …")
    print("   ────────────────────────────────────────────────────────────\n",
          flush=True)

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        await asyncio.sleep(3)
        ev1 = await _state(ha, ev_eid)
        if ev1 and ev1["state"] != ev0["state"]:
            await asyncio.sleep(2)                 # let the automation run
            trig1 = None
            for s in await ha.cmd({"type": "get_states"}):
                if (s["entity_id"].startswith("automation.")
                        and s["attributes"].get("id") == f"icam365_{slug}_ptt"):
                    trig1 = s["attributes"].get("last_triggered")
            if trig1 and trig1 != trig0:
                rep.add("F tap", PASS,
                        f"press at {ev1['state']} → automation fired at {trig1}")
            else:
                rep.add("F tap", FAIL,
                        f"press ARRIVED at {ev1['state']} but the automation did "
                        f"NOT fire — the tap guard rejected it (held ≥800ms, or "
                        f"<100ms), or HA was still starting. The chime still "
                        f"sounded, so this is invisible from the button.")
            return

    rep.add("F tap", INCONCLUSIVE,
            f"no press seen in {timeout_s:.0f}s. NOT a failure by itself — nobody "
            f"may have tapped. If someone did and the chime sounded, the MQTT leg "
            f"is the suspect, not the button.")


async def stage_h_roundtrip(ha: HA, rep: Report, slug: str,
                            timeout_s: float = 20.0) -> None:
    """H — the COMMAND path, proven by round trip. Opt-in: this stage WRITES.

    🔴 THE ONLY CHECK THAT CAN DETECT A DEAD COMMAND PATH. HA's publish to
       `icam365/<mac>/gain/set` is QoS 0, so `number.set_value` reports success
       whether or not the camera ever receives it — the mirror of the finding that
       the camera cannot detect its own dropped publishes. Neither end can see the
       failure from its own side; only the echo crosses it.

    The agent echoes the APPLIED value on the state topic after every `/set`
    (unconditionally for gain — the chime echo is skipped when its source clip is
    missing, which is why gain is the probe). So a write of the value the entity
    ALREADY HOLDS is a no-op at the hardware and still exercises the whole loop:
    HA → broker → camera → mixer → broker → HA.

    ⚠️ WHY OPT-IN RATHER THAN DEFAULT: it is a write. One `amixer` call to the
       value already in force — no loudness change, nothing rendered, nothing
       stored — but a verifier that mutates by default is a verifier nobody dares
       run on a working unit, and on this camera the loudness knob is the one with
       a siren at the top of it.

    Says the bad thing when: the echo never arrives (command path dead in a way
    neither side reports), or the reported gain is above the agent's own ceiling —
    in which case writing it back would be silently CLAMPED, i.e. the "no-op"
    would change the loudness. That case is a real finding, not a skip: it is what
    a camera looks like after a reboot has reset the mixer.
    """
    eid = f"number.icam365_{slug}_speaker_gain"
    st = await _state(ha, eid)
    if st is None or st["state"] in ("unknown", "unavailable", ""):
        rep.add("H command round trip", INCONCLUSIVE,
                f"{eid} is {st['state'] if st else 'absent'} — no current value, so "
                f"there is no safe no-op to write. (An `unknown` gain is itself the "
                f"documented post-reboot state: the entity cannot report a value the "
                f"agent never published.)")
        return
    try:
        value = int(float(st["state"]))
    except ValueError:
        rep.add("H command round trip", INCONCLUSIVE,
                f"{eid} = {st['state']!r}, not numeric")
        return

    ceiling = st["attributes"].get("max")
    if isinstance(ceiling, (int, float)) and value > ceiling:
        rep.add("H command round trip", FAIL,
                f"{eid} reports {value}, ABOVE the agent's ceiling {ceiling:.0f} — "
                f"writing it back would be clamped, so the 'no-op' would change the "
                f"loudness. This is the post-reboot mixer state; fix the gain first, "
                f"then re-run.")
        return

    before = st["last_updated"]
    await ha.cmd({"type": "call_service", "domain": "number",
                  "service": "set_value", "target": {"entity_id": eid},
                  "service_data": {"value": value}})
    print(f"   … wrote gain {value} (the value already in force) — waiting for the "
          f"camera's echo", flush=True)

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        await asyncio.sleep(2)
        now = await _state(ha, eid)
        if now and now["last_updated"] != before:
            rep.add("H command round trip", PASS,
                    f"echo received ({now['state']}) — HA → broker → camera → mixer "
                    f"→ broker → HA is live in BOTH directions")
            return

    rep.add("H command round trip", FAIL,
            f"no echo in {timeout_s:.0f}s. HA accepted the publish (QoS 0 always "
            f"succeeds) and the camera never answered: the command path is dead and "
            f"NEITHER side reports it. Suspects, in order — the agent's subscribe was "
            f"denied or never issued; the broker dropped the publish; the agent is "
            f"alive but wedged. Note stage B can PASS while this fails: publishing "
            f"and subscribing are separate grants.")


def stage_g_ear(rep: Report, assume_no_human: bool,
                relayed: str | None = None) -> None:
    """G — the only instrument that can decide EMISSION.

    🔴 No log line, no elapsed time and no entity attribute distinguishes "the
       device was occupied" from "sound came out of the speaker". Every attempt
       in this project to infer the second from the first has been retracted. So
       this stage does not compute anything: it asks, and records the answer.
    """
    # 🔑 A RELAYED VERDICT IS STILL THE HUMAN'S VERDICT, and this path exists because
    #    of how the tool is actually operated: an agent runs the harness while the
    #    human stands at the camera and answers through someone else. Without this
    #    the only ways to record his answer were a tty the runner does not have, or
    #    prose in a report — and a verdict that lives only in prose is the one that
    #    later gets summarised into "verified".
    #
    #    ⚠️ It records WHOSE evidence it is. What it must never become is a flag the
    #    runner sets from an inference ("the log shows a reply, so: yes"). The value
    #    is a transcription of something a person said about what they heard.
    if relayed:
        verdict = {"yes": PASS, "no": FAIL, "partial": FAIL}[relayed]
        rep.add("G ear (emission)", verdict,
                f"RELAYED human verdict: {relayed!r}. Emission is decided by the ear "
                f"in the room; this stage transcribes that answer, it does not derive "
                f"it." + ("" if verdict is PASS else
                          "  ← check the ssh push channel first: "
                          "`icam365_audio.py status --host <ip>` reports ssh "
                          "separately from the CGI, and RTSP/snapshots keep working "
                          "while the speaker is dead."))
        return

    if assume_no_human:
        rep.add("G ear (emission)", INCONCLUSIVE,
                "--no-human: emission NOT verified. Delivery can be logged; "
                "emission cannot. Do not record this unit as working. "
                "(Pass --ear-verdict yes|no|partial to record a relayed answer.)")
        return

    if not sys.stdin.isatty():
        # 🔴 FAIL SHUT ON THE INSTRUMENT'S OWN LIMITATION rather than crashing.
        #    `input()` on a closed stdin raises EOFError, and an unhandled traceback
        #    HERE — after the tap, at the one stage no log can replace — would lose a
        #    real human answer to a plumbing detail. Measured need, not hypothetical:
        #    this harness is run by an agent from a non-interactive shell.
        rep.add("G ear (emission)", INCONCLUSIVE,
                "no tty, so the ear question could not be asked. Emission UNVERIFIED. "
                "Re-run interactively, or pass --ear-verdict yes|no|partial to record "
                "what the person at the camera actually reported.")
        return

    print("\n   ────────────────────────────────────────────────────────────")
    print("   WAIT-FOR-A-VOICE PROTOCOL — speak ONLY if you hear the camera.")
    print("     1. chime?      a soft music-box ding, immediately")
    print("     2. \"Yes?\"      spoken, a second or two later")
    print("     3. then say something SHORT (\"what time is it?\")")
    print("     4. a spoken reply out of the camera")
    print("   ⚠️  Ask for a SHORT reply on the first confirming tap: a long one")
    print("      blows the fixed 60s shell_command ceiling and the run is killed")
    print("      before it can write its result — a SUCCESS with no record.")
    print("   ────────────────────────────────────────────────────────────")
    ans = input("   Did you hear all four, in that order? [y/N/partial] ").strip().lower()
    if ans.startswith("y"):
        rep.add("G ear (emission)", PASS,
                "human heard chime → \"Yes?\" → reply. This is the [M] that no "
                "amount of logging could have produced.")
    elif ans.startswith("p"):
        note = input("   What was missing? ").strip()
        rep.add("G ear (emission)", FAIL, f"partial: {note}")
    else:
        rep.add("G ear (emission)", FAIL,
                "no audio confirmed — check the ssh push channel first "
                "(icam365_audio.py status --host <ip>): RTSP and snapshots keep "
                "working while the speaker is dead, so the camera tile looks fine.")


def load_token(explicit: str | None) -> str:
    """HA_TOKEN, or a file path. Deliberately no vault lookup and no default path:
    this repo is public, and a credential location committed here is a map."""
    if explicit:
        with open(explicit, encoding="utf-8") as fh:
            return fh.read().strip()
    tok = os.environ.get("HA_TOKEN", "").strip()
    if not tok:
        print("verify-unit: no HA_TOKEN in the environment and no --token-file.",
              file=sys.stderr)
        raise SystemExit(2)
    return tok


async def main_async(args: argparse.Namespace) -> int:
    rep = Report()
    window_opened = time.time()
    try:
        async with HA(args.ha_ws, load_token(args.token_file)) as ha:
            # State the transport, because an unstated one is the thing that made
            # today's ssh defect invisible: the check and the program under test were
            # using different clients and nobody said so.
            proxied = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy")
            print(f"\nverifying icam365 unit {args.slug!r} "
                  f"(mac {args.macflat}) — read-only")
            print(f"transport: DIRECT websocket, proxy bypassed"
                  + (f" (ignoring HTTPS_PROXY={proxied})" if proxied else "")
                  + "\n")
            await stage_a_registry(ha, rep, args.slug, args.macflat)
            await stage_c_speaker(ha, rep, args.slug, args.ip)
            await stage_d_automation(ha, rep, args.slug)
            await stage_b_control_plane(ha, rep, args.slug, args.settle)
            if args.roundtrip:
                await stage_h_roundtrip(ha, rep, args.slug)
            if not args.no_tap:
                await stage_f_tap(ha, rep, args.slug, args.tap_timeout)
            await stage_e_errors(ha, rep, args.slug, window_opened)
    except OSError as exc:
        print(f"verify-unit: cannot reach {args.ha_ws}: {exc}", file=sys.stderr)
        return 2
    except RuntimeError as exc:
        print(f"verify-unit: {exc}", file=sys.stderr)
        return 2

    # An `--ear-verdict` is recorded even with --no-tap: the tap and the report of
    # what was heard often arrive in separate runs, because the person at the camera
    # and the person running this are not the same person.
    if not args.no_tap or args.ear_verdict:
        stage_g_ear(rep, args.no_human, args.ear_verdict)

    code = rep.exit_code()
    print("\n" + "─" * 72)
    verdict = {0: "✅ PASS — every stage measured, every stage good",
               1: "🔴 FAIL — something measured is wrong",
               3: "⚠️  INCONCLUSIVE — a stage obtained no evidence. NOT a pass; "
                  "do not record this unit as working"}[code]
    print(verdict)
    print("─" * 72)
    if args.json:
        print(json.dumps({"slug": args.slug, "macflat": args.macflat,
                          "exit": code, "stages": rep.rows}, indent=2))
    return code


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Verify one deployed iCam365 voice unit by effect (read-only).")
    ap.add_argument("--slug", required=True,
                    help="the unit's slug — MUST match the agent's label argv")
    ap.add_argument("--macflat", required=True,
                    help="12 hex digits, no separators, from the DHCP reservation "
                         "or /sys/class/net/wlan0/address (never from ONVIF)")
    ap.add_argument("--ha-ws", default=os.environ.get("ICAM365_HA_WS"),
                    help="HA websocket URL, or env ICAM365_HA_WS. No default: this "
                         "repo is public and carries no addresses.")
    ap.add_argument("--ip", default=None,
                    help="the camera's address; cross-checked against the speaker "
                         "entity's host attribute")
    ap.add_argument("--token-file", default=None,
                    help="file holding a long-lived token (else env HA_TOKEN)")
    ap.add_argument("--settle", type=float, default=DEFAULT_SETTLE_S,
                    help=f"seconds to watch the heartbeat (default "
                         f"{DEFAULT_SETTLE_S:.0f}; the agent publishes every 60)")
    ap.add_argument("--tap-timeout", type=float, default=120.0)
    ap.add_argument("--roundtrip", action="store_true",
                    help="add stage H: prove the COMMAND path by writing the gain "
                         "value already in force and waiting for the camera's echo. "
                         "⚠️ This WRITES (one amixer call to the same value, no "
                         "loudness change) — it is the only check that can detect a "
                         "dead HA→camera path, because that publish is QoS 0 and "
                         "reports success either way.")
    ap.add_argument("--no-tap", action="store_true",
                    help="skip the physical-tap stages (F and G). ⚠️ The result is "
                         "then INCONCLUSIVE about the thing the unit is FOR.")
    ap.add_argument("--no-human", action="store_true",
                    help="run the tap stage but do not prompt for the ear check. "
                         "Emission is then unverified, and says so.")
    ap.add_argument("--ear-verdict", choices=("yes", "no", "partial"), default=None,
                    help="record what the person AT THE CAMERA reported hearing, when "
                         "they cannot answer this process directly. 🔴 A transcription "
                         "of a human answer — never set it from a log line or an "
                         "inference. Honoured even with --no-tap, because the tap and "
                         "the report often arrive in separate runs.")
    ap.add_argument("--json", action="store_true", help="also dump a JSON report")
    args = ap.parse_args()

    if not args.ha_ws:
        print("verify-unit: --ha-ws (or ICAM365_HA_WS) is required.", file=sys.stderr)
        return 2
    if not _SLUG.match(args.slug):
        print(f"verify-unit: --slug {args.slug!r} must be [a-z0-9_].", file=sys.stderr)
        return 2
    args.macflat = args.macflat.replace(":", "").replace("-", "").lower()
    if not _MACFLAT.match(args.macflat):
        print(f"verify-unit: --macflat must be 12 hex digits.", file=sys.stderr)
        return 2

    return asyncio.run(main_async(args))


if __name__ == "__main__":
    raise SystemExit(main())
