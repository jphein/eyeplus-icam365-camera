#!/bin/sh
# /bak/custom_pre_init.sh — on the MQTT camera (.230 in these notes).
#
# Starts and SUPERVISES icam365_mqtt_agent across reboots. Modelled on
# scripts/card/agent-boot-hook.sh, which earned its shape the hard way: a bare
# process has no supervisor, and a mid-run death left a camera dark for HOURS with
# every vendor service looking fine (2026-08-09). So this is a watchdog, not a
# launcher.
#
# ⚠️ WHY custom_pre_init.sh AND NOT start.sh: start.sh has a `.orig` beside it and is
#    replaced on firmware upgrade. A hook installed there disappears at the least
#    convenient moment and looks like the agent broke.
#
# 🔴 STAGES THREE THINGS, NOT ONE. /tmp is tmpfs and is cleared on every reboot, and
#    it holds the binary AND the ack/nope clips. A hook that restores only the binary
#    leaves the tap working while the local ack beep is silently missing — which
#    reads to the person standing there as a DEAD BUTTON. That exact
#    "rejection with no sound" failure has cost this project a whole session.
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

BAK=/bak/icam365
CRED=$BAK/mqtt.cred                 # sets MQTT_HOST MQTT_PORT MQTT_USER MQTT_PASS
LOG=/tmp/icam365-agent.log
WD=/tmp/icam365-watchdog.log

# 🔴 DELIBERATELY NOT `pidof`. Dozens of /usr/bin entries on this firmware are
#    DANGLING busybox symlinks — `which nc` prints a path and `nc` then fails at
#    runtime with "applet not found" (see dev/src/mqtt_probe.c). If `pidof` is one of
#    them, `! pidof agent` is TRUE FOREVER and this loop starts a new agent every 30
#    seconds: two MQTT sessions sharing one client-id flap against each other, and
#    two GPIO pollers double every tap. A missing applet must fail SAFE, not fail
#    open, so this uses `ps | grep`, which the agent itself already relies on for
#    p2pcam detection and is therefore proven present on this device.
# 🔑 The bracket in '[i]cam365' stops the pattern matching its own grep. This project
#    has been bitten by self-matching patterns THREE times — an orphan reaper that
#    killed its own shell, a `grep "Playback"` that matched the wrong line, and a
#    `pkill -f` that killed the shell running it.
# 🔴 AND THE PATTERN IS TRUNCATED ON PURPOSE. `icam365_mqtt_agent` is 18 characters,
#    but /proc/<pid>/comm holds only 15 (TASK_COMM_LEN-1), so it appears as
#    `icam365_mqtt_ag`. Any busybox `ps` build that reports comm rather than the full
#    cmdline would therefore NEVER match the full name — and this guard would fail
#    OPEN, which is the precise disaster it exists to prevent: a fresh agent every 30
#    seconds, two sessions flapping on one client-id, every tap counted twice.
# 🔑 VERIFIED both ways before writing it down: the full name does not match the
#    truncated comm; `icam365_mqtt` (12 chars) matches BOTH the truncated comm and the
#    full cmdline. I wrote this guard specifically to fail safe and it still had a
#    fail-open path through name length — checking it was not optional.
agent_running() {
  ps 2>/dev/null | grep -q '[i]cam365_mqtt'
}

# --- icam365 MQTT agent auto-start + watchdog from /bak --- remove this block to revert
(
  while true; do
    if [ -d "$BAK" ]; then
      mkdir -p /tmp/ha-tts 2>/dev/null
      for f in ack.wav nope.wav; do
        if [ -f "$BAK/$f" ] && [ ! -f "/tmp/ha-tts/$f" ]; then
          cp "$BAK/$f" "/tmp/ha-tts/$f" 2>/dev/null
        fi
      done
      if [ -f "$BAK/icam365_mqtt_agent" ] && [ -f "$CRED" ]; then
        if ! agent_running; then
          cp "$BAK/icam365_mqtt_agent" /tmp/icam365_mqtt_agent 2>/dev/null
          chmod +x /tmp/icam365_mqtt_agent 2>/dev/null
          # Sourced per (re)start so a credential rotation is picked up without a
          # reboot. Never echoed.
          . "$CRED" 2>/dev/null
          nohup /tmp/icam365_mqtt_agent "$MQTT_HOST" "$MQTT_PORT" \
                "$MQTT_USER" "$MQTT_PASS" </dev/null >>"$LOG" 2>&1 &
          echo "$(date): (re)started icam365_mqtt_agent" >> "$WD"
        fi
      fi
    fi
    # 30 s: same cadence as the card hook. The agent's own MQTT reconnect uses
    # exponential backoff to 60 s, so this only ever handles process DEATH, never
    # transient broker loss — do not shorten it to "fix" connectivity.
    sleep 30
  done
) &
# --- end icam365 MQTT agent ---
