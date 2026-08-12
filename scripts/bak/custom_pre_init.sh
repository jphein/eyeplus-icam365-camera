#!/bin/sh
# custom_pre_init.sh — the supervised boot hook for icam365_mqtt_agent.
#
# THIS FILE IS NOT RUN DIRECTLY AS-IS. Everything between the BEGIN/END sentinels
# below is the payload; `scripts/deploy-camera.sh` extracts exactly that range and
# appends it to the vendor boot hook on the camera. The sentinels are also the
# idempotency key and the revert handle — do not reword them.
#
# Starts and SUPERVISES the agent across reboots AND crashes. Modelled on
# scripts/card/agent-boot-hook.sh, which earned its shape the hard way: a bare
# process has no supervisor, and a mid-run death left a camera dark for HOURS with
# every vendor service looking fine (2026-08-09). So this is a watchdog, not a
# launcher.
#
# ⚠️ WHY custom_pre_init.sh AND NOT start.sh: start.sh has a `.orig` beside it and is
#    replaced on firmware upgrade. A hook installed there disappears at the least
#    convenient moment and looks like the agent broke.
#
# 🔴 CREDENTIALS ARE NOT IN THIS FILE. They live in $CRED (mode 0600) so this script
#    can be published. See docs/security.md: these cameras disclose their admin
#    password unauthenticated, so on-device storage is readable by anyone on the
#    VLAN — the containment is the broker-side ACL (write only icam365/<mac>/# and
#    this camera's own discovery node), NOT the file mode.
#    ⚠️ AND NOTE: the agent takes the password as argv, so it is visible in `ps` to
#    anyone who can run it. File mode 0600 does not hide it. Passing it on stdin
#    instead is a small code change and strictly better; until then the ACL is the
#    only real control. Do not talk yourself into believing 0600 is protection here.
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 THREE DEFECTS FIXED 2026-08-11. All three were in the staged, undeployed
#    version, and all three would have failed in the same direction: SILENTLY.
# ═══════════════════════════════════════════════════════════════════════════════
#
# 1. `nohup` DOES NOT EXIST ON THIS FIRMWARE. The old launcher line called it.
#    dev/README.md retracted nohup on 2026-08-10 ("nohup: applet not found",
#    confirmed against `busybox --list`) — and this file, written to be the durable
#    fix, still carried the retracted idiom. Replaced with the double-subshell form
#    that is MEASURED working on this unit.
#
# 2. 🔴 THE WATCHDOG LOG LIED, AND WOULD HAVE LIED FOREVER. The old block echoed
#    "(re)started icam365_mqtt_agent" unconditionally, right after the launch line.
#    With defect 1 that means: every 30 s, forever, a log entry claiming a restart
#    that never happened. Worse in company — a Last Will is armed by a CONNECT, so
#    an agent that never connects never arms one, and the RETAINED "online" from the
#    previous session persists. HA would show the device available, the watchdog log
#    would show it being restarted, and the agent would be dead. Three independent
#    self-reports, all cheerful, all wrong. The log line is now written AFTER
#    confirming the process exists, and says so plainly when it does not.
#
# 3. IT STAGED THE WRONG SET OF CLIPS. The agent RENDERS /tmp/ha-tts/ack.wav from
#    /tmp/ha-tts/ack_full.wav at the retained chime percentage; ack_full is the
#    source, not an output. The old block restored ack.wav and nope.wav and NOT
#    ack_full.wav — so after every reboot chime_apply() would fopen() a missing file,
#    return -1, and skip the retained publish. That is the exact already-diagnosed
#    bug where "ONE missing asset caused both the dead slider AND the blank state",
#    reintroduced on a timer. FOUR artefacts are restored now, not three.
#
# 🔑 What these have in common is the thing to carry forward: the file whose whole
#    purpose was to end the silent-death problem had three separate silent failures
#    in it, and one of them was a log line that would have reported success over
#    every one of them.
#
# GAIN: deliberately not touched here. The agent applies GAIN_ON_START itself, which
# subsumes the reboot-returns-to-42 problem (42 is the siren rung) without this hook
# needing to know about the mixer or about /bak/hwcfg.ini's voice_volume.

# 🔑 ONE RESTORE BODY, TWO CALLERS. The body below is a FUNCTION, the boot path
#    loops it, and `ICAM_ONESHOT=1 sh <this fragment>` runs it exactly once. That
#    shape exists for a specific reason: the only way to test a boot-only path
#    without rebooting is to recreate the post-reboot state and re-run the restore —
#    and if the validation ran a COPY of the restore logic, it would verify a copy.
#    All three defects fixed above lived in this body; none lived in `sleep 30`.
#    ⚠️ It also removes a trap in the obvious alternative. "Kill the agent and wait
#    for the supervisor to bring it back" assumes a supervisor is resident — which
#    is false immediately after an install, because nothing has rebooted yet. That
#    test would kill the agent and nothing would restore it, leaving the button
#    dead until someone noticed. One-shot needs no resident loop.

# --- BEGIN icam365 agent supervisor (managed by scripts/deploy-camera.sh) ---
ICAM_BAK=/bak/icam365
icam_supervise_body() {
  ICAM_CRED="$ICAM_BAK/mqtt.cred"     # sets MQTT_HOST MQTT_PORT MQTT_USER MQTT_PASS
  ICAM_LOG=/tmp/icam365-agent.log
  ICAM_WD=/tmp/icam365-watchdog.log

  # 🔴 DELIBERATELY NOT `pidof`. Dozens of /usr/bin entries on this firmware are
  #    DANGLING busybox symlinks — `which nc` prints a path and `nc` then fails at
  #    runtime with "applet not found". If `pidof` is one of them, `! pidof agent`
  #    is TRUE FOREVER and this loop starts a new agent every 30 seconds: two MQTT
  #    sessions sharing one client-id flap against each other, and two GPIO pollers
  #    double every tap. A missing applet must fail SAFE, not fail open, so this
  #    uses `ps | grep`, which the agent itself already relies on for p2pcam
  #    detection and is therefore proven present on this device.
  # 🔑 The bracket in '[i]cam365' stops the pattern matching its own grep. This
  #    project has been bitten by self-matching patterns THREE times.
  # 🔴 AND THE PATTERN IS TRUNCATED ON PURPOSE. `icam365_mqtt_agent` is 18
  #    characters, but /proc/<pid>/comm holds only 15 (TASK_COMM_LEN-1), so it
  #    appears as `icam365_mqtt_ag`. Any busybox `ps` build reporting comm rather
  #    than the full cmdline would NEVER match the full name — and this guard would
  #    fail OPEN, the precise disaster it exists to prevent. VERIFIED both ways:
  #    the full name does not match the truncated comm; `icam365_mqtt` (12 chars)
  #    matches BOTH. I wrote this guard to fail safe and it still had a fail-open
  #    path through name length — checking it was not optional.
  icam_running() { ps 2>/dev/null | grep -q '[i]cam365_mqtt'; }

    if [ -d "$ICAM_BAK" ]; then
      mkdir -p /tmp/ha-tts 2>/dev/null
      # FOUR artefacts. ack_full.wav is the chime RESCALER SOURCE — the agent
      # derives ack.wav from it at the retained percentage. ack.wav is still staged
      # as a fallback so the local beep works even if a rescale ever fails: a tap
      # with no sound reads to the person standing there as a DEAD BUTTON, which
      # has already cost this project a session.
      for f in ack_full.wav ack.wav nope.wav; do
        if [ -f "$ICAM_BAK/$f" ] && [ ! -f "/tmp/ha-tts/$f" ]; then
          cp "$ICAM_BAK/$f" "/tmp/ha-tts/$f" 2>/dev/null
        fi
      done
      if [ -f "$ICAM_BAK/icam365_mqtt_agent" ] && [ -f "$ICAM_CRED" ]; then
        if ! icam_running; then
          cp "$ICAM_BAK/icam365_mqtt_agent" /tmp/icam365_mqtt_agent 2>/dev/null
          chmod +x /tmp/icam365_mqtt_agent 2>/dev/null
          # Sourced per (re)start so a credential rotation is picked up without a
          # reboot. Never echoed.
          . "$ICAM_CRED" 2>/dev/null
          # Optional human label -> HA device name "iCam365 <label>", from which HA
          # derives entity_ids. Plain file, NOT in the cred file: it is not a secret
          # and must be editable without touching the 0600 credentials. Absent or
          # empty is safe — the agent then names itself by MAC rather than
          # inheriting another unit's entity slugs.
          ICAM_LABEL=""
          [ -f "$ICAM_BAK/label" ] && ICAM_LABEL=$(cat "$ICAM_BAK/label" 2>/dev/null)
          # 🔴 NOT `nohup` AND NOT `setsid` — NEITHER IS COMPILED INTO THIS BUSYBOX.
          #    Both fail with "applet not found" and the agent never starts. This
          #    double-subshell form is the one measured working on this unit.
          if [ -n "$ICAM_LABEL" ]; then
            ( /tmp/icam365_mqtt_agent "$MQTT_HOST" "$MQTT_PORT" \
              "$MQTT_USER" "$MQTT_PASS" "$ICAM_LABEL" \
              </dev/null >>"$ICAM_LOG" 2>&1 & )
          else
            ( /tmp/icam365_mqtt_agent "$MQTT_HOST" "$MQTT_PORT" \
              "$MQTT_USER" "$MQTT_PASS" \
              </dev/null >>"$ICAM_LOG" 2>&1 & )
          fi
          # 🔴 VERIFY THE EFFECT BEFORE CLAIMING IT. See defect 2 in the header: an
          #    unconditional success line here is how a dead agent gets a log full
          #    of restarts. 2 s is enough for exec-time failure (missing applet,
          #    wrong interpreter, non-executable) to have already happened; it is
          #    NOT a claim the agent connected to the broker, and this line must
          #    never be reworded to suggest otherwise.
          sleep 2
          if icam_running; then
            echo "$(date): agent process started (broker state unknown)" >> "$ICAM_WD"
          else
            echo "$(date): START FAILED — binary present, no process. See $ICAM_LOG" >> "$ICAM_WD"
          fi
        fi
      fi
    fi
}

if [ -n "${ICAM_ONESHOT:-}" ]; then
  # Validation path: run the restore exactly once and exit. Used by
  # `deploy-camera.sh --verify-run` to prove persistence WITHOUT a reboot.
  icam_supervise_body
  # 🔴 EXIT HERE, LOCALLY, even though the terminator below also catches this path.
  #    The comment two lines up promises "exactly once AND EXIT" and the exit used to
  #    live ~35 lines away, past the fi — true, but not where the claim was made. A
  #    reader checking the branch could only conclude it falls through, which is
  #    exactly what happened: it was reported as a live bug off a correct reading of
  #    the branch alone.
  # 🔑 And on the WALL AS DEPLOYED it IS live — that unit runs a pre-terminator build,
  #    END marker at 101 and the first exit at 277, so ~176 lines of vendor pre-init
  #    execute after the restore returns. Harmless while the verify only CALLED the
  #    function; armed the moment the verify started EXECING the file. The redeploy is
  #    what fixes that unit, not this line.
  # ⇒ Belt and braces on purpose: the validation path must not depend on a terminator
  #    that a later edit could move, and the promise should be enforced where it is
  #    written.
  exit 0
else
  # Boot path. Backgrounded (`&`) because start.sh WAITS for this hook — a
  # foreground loop stalls boot.
  (
    while true; do
      icam_supervise_body
      # 30 s: same cadence as the card hook. The agent's own MQTT reconnect uses
      # exponential backoff to 60 s, so this only ever handles process DEATH,
      # never transient broker loss — do not shorten it to "fix" connectivity.
      sleep 30
    done
  ) &
fi

# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 TERMINATOR. THIS FILE HAS NEVER EXECUTED, AND MAKING IT EXECUTABLE MUST NOT
#    BE THE MOMENT THE VENDOR'S DEAD CODE COMES ALIVE.
# ═══════════════════════════════════════════════════════════════════════════════
# MEASURED 2026-08-12 on the wall: /bak/custom_pre_init.sh was mode 644 and
# start.sh:67 invokes it as a BARE PATH — it execs, it does not source. So the
# exec fails "Permission denied" and start.sh carries on. The proof is not the
# mode: our supervisor block sits at LINE 2, before any vendor exit, and after a
# real reboot it left ZERO trace — no watchdog line, no /tmp/ha-tts, nothing. The
# file did not run at all. Which means every vendor line below has ALSO never run,
# on this unit, for its whole life. (It explains the unreachable code past the
# vendor's own `exit 0` that nobody ever noticed: nothing in here was reachable.)
#
# 🔴 So `chmod +x` — the fix for the missing execute bit — would ALSO switch on
#    vendor code that has never executed, including `mount -o bind /home/root
#    /root` and a dropbear start. Per scripts/card/agent-boot-hook.sh those lines
#    bear directly on whether SSH pubkey auth survives a reboot. Enabling them
#    blind, on a camera that lives up a ladder, to fix a permission bit, is a
#    trade nobody would take if it were stated out loud. So it is stated, and
#    declined.
#
# This `exit 0` keeps the vendor tail exactly as dead as it has always been. Our
# block runs; nothing else changes. The vendor content stays in the file, intact,
# for whoever needs to read it.
#
# 🔑 It also makes the executability test SAFE, which is why the two fixes belong
#    together: `ICAM_ONESHOT=1 /bak/custom_pre_init.sh` can now exec the REAL
#    installed file by bare path — proving the execute bit, the shebang and the
#    filesystem's exec permission on the actual artifact — and stop here, without
#    starting a second supervisor and without running a line of vendor boot code.
#    Verifying the real file became safe only because this line exists.
#
# ⚠️ REMOVING THIS LINE ENABLES VENDOR CODE THAT HAS NEVER RUN. That may one day
#    be the right call. It is not a cleanup.
exit 0
# --- END icam365 agent supervisor ---
