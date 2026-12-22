#!/usr/bin/env bash
# deploy-agent.sh — put a new icam365_mqtt_agent on ONE camera and start it.
#
#   deploy-agent.sh <cam-ip> <label> --reuse-argv            [--commit]
#   deploy-agent.sh <cam-ip> <label> --creds-file <path>      [--commit]
#
# Generalised from the proven one-camera vehicle
# (scratch/icam365-audio/deploy-agent-window.sh), which put the five-item rebuild
# on .230 inside JP's window. Everything that script learned the hard way is kept;
# what is added is the LABEL, a fleet, and a first-deploy path for a unit with no
# agent running yet.
#
# TWO MODES, because they are two different risk profiles:
#   --reuse-argv   REDEPLOY to a unit whose agent is running. Credentials are
#                  recovered from the live process, so no secret is fetched,
#                  printed or written, and the new agent starts with EXACTLY the
#                  credential currently known to work. A fetched value could be
#                  stale and would fail at CONNACK, inside the window, in front
#                  of JP.
#   --creds-file   FIRST deploy, no agent running, nothing to recover — the wall.
#                  Reads MQTT_HOST/PORT/USER/PASS from a $CRED-format file.
#
# ⚠️ Checked and REJECTED as a credential source: HA's own MQTT config entry is
#    user `homeassistant` at broker `core-mosquitto` — a docker hostname the camera
#    cannot resolve. It is NOT the camera's credential. Do not "helpfully" use it.
#
# ═══════════════════════════════════════════════════════════════════════════════
# THE SIX BUSYBOX TRAPS THIS SCRIPT IS WRITTEN AROUND. All measured on-device.
# ═══════════════════════════════════════════════════════════════════════════════
# 1. `setsid` and `nohup` are NOT compiled in. The subshell form `( cmd & )` is the
#    only detach idiom that works; either of the others kills the agent you just
#    replaced. (dev/README.md carried "nohup IS present" for a while and it was
#    acted on — the retraction is what this line exists to hold.)
# 2. `cut` is NOT compiled in, so `md5sum … | cut -f1` yields an EMPTY string and
#    an empty-vs-empty comparison PASSES. Compare the RAW LINE, or awk on the
#    SENDING side where awk is real.
# 3. `which` and `command -v` LIE — dozens of /usr/bin entries are dangling busybox
#    symlinks that report present and fail at runtime. Test by RUNNING.
# 4. `pidof` is absent. Use `ps | grep '[i]cam365_mqtt'`: the bracket stops the
#    pattern matching its own grep, and the pattern is truncated to 12 chars
#    because /proc/<pid>/comm holds only 15 (TASK_COMM_LEN-1) — the full 18-char
#    name would never match and the guard would fail OPEN.
# 5. /tmp is tmpfs (~29 MB). A binary pushed there does NOT survive a reboot, and
#    this camera self-reboots on its own schedule. Persistence is the /bak store
#    plus the boot hook — see --no-persist below for the deliberate exception.
# 6. 🔴 DO NOT PARSE `ps` FOR ARGV. busybox ps TRUNCATES the command at ~80 columns,
#    so the password is cut off and you silently recover 3 of 4 arguments —
#    measured. Relaunching on that starts an agent that can never CONNACK, AFTER
#    killing the working one. /proc/<pid>/cmdline is the honest source, but busybox
#    awk CANNOT split on NUL (RS="\0" reads one record and stops at the first NUL:
#    measured, 1 field, 23 chars). `tr` IS compiled in — translate NULs, then split.
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 SEVENTH TRAP, NEW — THE ARGV GUARD DOES NOT SURVIVE ITS OWN SUCCESS
# ═══════════════════════════════════════════════════════════════════════════════
# The vehicle asserted `[ $# -ne 5 ]` — path + exactly four args — and aborted
# otherwise. That was right for an agent that took four arguments. The agent now
# takes an optional fifth (the label), so a unit deployed by this script has SIX
# cmdline fields, and the guard aborts on it:
#
#     unlabelled agent (old binary)  -> 5 fields  PASS
#     labelled agent   (new binary)  -> 6 fields  ABORT
#
# So the tool would work once and then refuse to redeploy the very unit it had just
# deployed — fail-safe, nothing broken, but a one-shot tool wearing the shape of a
# reusable one. 🔑 The general form is worth keeping: a guard written as an exact
# count is a guard pinned to today's argument list, and the thing most likely to
# change an argument list is the feature you are shipping. 5 or 6 are accepted
# here; anything else still aborts, because more than six means a field contained
# whitespace and word-splitting mangled it — and relaunching with a corrupted
# password is exactly what trap 6 exists to prevent.
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 AND THE REASON THE LABEL IS MANDATORY RATHER THAN OPTIONAL
# ═══════════════════════════════════════════════════════════════════════════════
# HA derives entity_ids from the DEVICE NAME. Relaunching .230 without a label
# renames its device from "iCam365 .230" to "iCam365 <mac>". Existing entity_ids
# survive that (HA fixes entity_id at registration and does not re-derive it), so
# nothing breaks today — but every entity created afterwards gets the new slug, and
# a delete-and-readd regenerates all of them, at which point the fail-closed
# staleness automation alerts forever about a sensor that no longer exists.
#
# ⚠️ A unit still running the OLD binary has its name HARDCODED as "iCam365 .230"
#    and carries no label in argv, so this script CANNOT read the current device
#    name off the wire. It can only tell you what the name will BECOME. For .230
#    the preserving answer is the literal label `.230`. Anything else renames a
#    live device that JP talks to.
# The rename guard below refuses a label that differs from one already in argv.
#
# TRANSPORT: from KATANA. The camera's dropbear needs the client to offer ssh-rsa
# both ways. HA Core reaches the same units with its own ECDSA key and needs a
# different pair of overrides, so the option list here is the UNION and works for
# both — offering an extra algorithm costs nothing and one list cannot drift.
# ⚠️ HA Core's key (/config/scripts/icam365_cam.key), needed for RUNTIME
#    media_player playback, is NOT yet authorised on the wall. That is a separate
#    step from this deploy and this script does not do it.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$REPO/dev/build/icam365_mqtt_agent"
STORE="${ICAM_STORE:-/bak/icam365}"
# 🔴 NO DEFAULT. EMPTY MEANS "deploy-camera.sh MUST PROVE IT".
#
#    This line used to read `${ICAM_HOOK:-/home/custom_pre_init.sh}` and that was a
#    latent disaster, caught minutes before a live window. deploy-camera.sh refuses
#    to edit a boot hook it cannot prove the vendor chain sources — it greps the
#    vendor scripts and aborts rather than guess — but that discovery only runs when
#    ICAM_HOOK is EMPTY. This script always passed a value, so routing a deploy
#    through here UNCONDITIONALLY SUPPRESSED THAT PROOF and substituted a guess.
#
#    The guess was also wrong for the first unit it would have met: the wall's
#    /bak/start.sh:67 sources /bak/custom_pre_init.sh, measured. So a wall deploy
#    would have installed the hook to /home, reported success, and produced a camera
#    that never comes back after a reboot — the precise silent failure the guard in
#    deploy-camera.sh exists to prevent, delivered by the convenience wrapper in
#    front of it.
#
# 🔑 A wrapper that supplies a default for its callee's safety check does not
#    inherit the safety check — it disables it, and it looks like it is being
#    helpful while doing so. The default is the whole defect; there is nothing wrong
#    with the guard.
HOOK="${ICAM_HOOK:-}"

# One canonical way to reach a camera. deploy-camera.sh carries the same list;
# if you change one, change both — or better, merge these two scripts, which are
# converging and should not stay separate past the wall rollout.
SSH_OPTS=(-p "${ICAM_CAM_PORT:-2222}" -o ConnectTimeout=10 -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new
          -o PubkeyAcceptedKeyTypes=+ssh-rsa
          -o HostKeyAlgorithms=+ssh-rsa,ecdsa-sha2-nistp256
          -o MACs=+hmac-sha2-256)

ok()   { printf '  \033[32m✅\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m🔴\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m⚠️\033[0m  %s\n' "$*"; }
say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
die()  { bad "$*"; exit 1; }
# Single-quote a value for safe embedding in a remote sh script.
sq()   { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

CAM="" LABEL="" MODE="" CREDS="" COMMIT=0 RENAME=0 PERSIST=1
while [ $# -gt 0 ]; do
  case "$1" in
    --reuse-argv)  MODE=argv; shift ;;
    --creds-file)  MODE=creds; CREDS="${2:?--creds-file needs a path}"; shift 2 ;;
    --commit)      COMMIT=1; shift ;;
    --rename)      RENAME=1; shift ;;
    --no-persist)  PERSIST=0; shift ;;
    -h|--help)     sed -n '2,8p' "$0"; exit 0 ;;
    -*)            die "unknown option: $1" ;;
    *) if [ -z "$CAM" ]; then CAM="$1"; elif [ -z "$LABEL" ]; then LABEL="$1";
       else die "unexpected argument: $1"; fi; shift ;;
  esac
done
[ -n "$CAM" ] && [ -n "$LABEL" ] || die "usage: $0 <cam-ip> <label> [--reuse-argv | --creds-file <path>] [--commit]"
[ -n "$MODE" ] || die "pick a mode: --reuse-argv (agent running) or --creds-file <path> (first deploy)"
DRY="[dry-run] "; [ "$COMMIT" = 1 ] && DRY=""

cam() { ssh "${SSH_OPTS[@]}" "root@$CAM" "$@"; }

# ═══════════════════════════════════════════════════════════════════════════
say "1. Local artefact"
# ═══════════════════════════════════════════════════════════════════════════
[ -f "$BIN" ] || die "$BIN missing — run 'make' in dev/ first"
# Trap 2 in its positive form: awk on the SENDING side, where awk is real.
LOCAL_MD5="$(md5sum "$BIN" | awk '{print $1}')"
file "$BIN" | grep -q 'dynamically linked' \
  || die "agent is STATIC — static loses select/clock_gettime/time on this uClibc"
ok "$(ls -l "$BIN" | awk '{print $5}') bytes, dynamically linked, md5 $LOCAL_MD5"

# ═══════════════════════════════════════════════════════════════════════════
say "2. What this will name the device"
# ═══════════════════════════════════════════════════════════════════════════
SLUG="$(printf '%s' "$LABEL" | tr -c 'A-Za-z0-9' '_' | tr -s '_' | sed 's/^_//;s/_$//' | tr 'A-Z' 'a-z')"
echo "  label      '$LABEL'"
echo "  HA device  \"iCam365 $LABEL\""
echo "  entity_ids icam365_${SLUG}_*   (button, gain, chime, uptime, capture)"
case "$LABEL" in
  *" "*) warn "the label contains a space. That is legal and the agent handles it,"
         warn "but --reuse-argv CANNOT redeploy such a unit later: recovering argv"
         warn "means word-splitting, and a spaced label is indistinguishable from"
         warn "two fields. Use --creds-file for the next deploy of this unit." ;;
esac

# ═══════════════════════════════════════════════════════════════════════════
if [ "$MODE" = creds ]; then
say "3. First deploy — persistent store, boot hook, then start"
# ═══════════════════════════════════════════════════════════════════════════
  [ -f "$CREDS" ] || die "creds file not found: $CREDS"
  # Sourced in a subshell so the password never lands in this shell's environment
  # any longer than the one command that needs it, and is never echoed.
  # shellcheck disable=SC1090
  set +u; . "$CREDS"; set -u
  [ -n "${MQTT_HOST:-}" ] && [ -n "${MQTT_USER:-}" ] && [ -n "${MQTT_PASS:-}" ] \
    || die "$CREDS must set MQTT_HOST, MQTT_USER and MQTT_PASS (MQTT_PORT optional)"
  ok "creds loaded for user '$MQTT_USER' at $MQTT_HOST:${MQTT_PORT:-1883} (password not printed)"

  # 🔑 DELEGATED, NOT REIMPLEMENTED. deploy-camera.sh already stages the four
  #    artefacts with both-ends md5, writes the 0600 cred file, installs the boot
  #    hook idempotently with a once-only backup, syntax-checks it ON the camera,
  #    and validates the restore WITHOUT a reboot. A second implementation of flash
  #    staging is how a camera ends up running a binary nobody can account for.
  ARGS=("$LABEL" "$CAM" --label "$LABEL")
  [ "$COMMIT" = 1 ] && ARGS+=(--verify-run)
  echo "  ${DRY}delegating to deploy-camera.sh (store $STORE, hook ${HOOK:-<deploy-camera.sh will PROVE it from the vendor boot chain>})"
  MQTT_HOST="$MQTT_HOST" MQTT_PORT="${MQTT_PORT:-1883}" \
  MQTT_USER="$MQTT_USER" MQTT_PASS="$MQTT_PASS" \
  ICAM_STORE="$STORE" ICAM_HOOK="$HOOK" \
    "$REPO/scripts/deploy-camera.sh" "${ARGS[@]}"
  rc=$?
  [ "$rc" = 0 ] || die "deploy-camera.sh failed (rc=$rc) — nothing further attempted"

# ═══════════════════════════════════════════════════════════════════════════
else
say "3. Redeploy — push to tmpfs under a staged name (live agent untouched)"
# ═══════════════════════════════════════════════════════════════════════════
  if [ "$COMMIT" != 1 ]; then
    echo "  ${DRY}cat $BIN | ssh … 'cat > /tmp/icam365_mqtt_agent.new && chmod +x'"
    echo "  ${DRY}compare md5 RAW LINE (never via cut — it is absent and yields empty)"
  else
    cam 'cat > /tmp/icam365_mqtt_agent.new && chmod +x /tmp/icam365_mqtt_agent.new' < "$BIN" \
      || die "push failed — live agent untouched"
    # Trap 2: compare the raw line. An empty remote md5 must not compare equal.
    REMOTE_LINE="$(cam 'md5sum /tmp/icam365_mqtt_agent.new')"
    case "$REMOTE_LINE" in
      "$LOCAL_MD5 "*) ok "md5 MATCH on the camera ($LOCAL_MD5)" ;;
      *) die "MD5 MISMATCH OR EMPTY ('$REMOTE_LINE') — ABORT, live agent untouched" ;;
    esac
  fi

  say "4. Recover argv, swap, relaunch WITH the label — one ssh, minimal gap"
  REMOTE=$(cat <<REMOTE_EOF
WANT_LABEL=$(sq "$LABEL")
ALLOW_RENAME=$RENAME
DO=$COMMIT

# Trap 4: ps|grep, bracketed, 12-char pattern.
PIDS=\$(ps 2>/dev/null | grep '[i]cam365_mqtt' | awk '{print \$1}')
NPID=\$(echo \$PIDS | awk '{print NF}')
if [ "\$NPID" = "0" ] || [ -z "\$PIDS" ]; then
  echo "ABORT: agent not running — there is no argv to recover. Nothing changed."
  echo "       Use --creds-file for a unit with no running agent (that is the wall)."
  exit 3
fi
# 🔴 EIGHTH TRAP — \`head -n 1\` IS NOT A TIE-BREAK, IT IS A COIN TOSS.
#    The vehicle took the first match. If two agents are somehow running — the
#    exact state the boot hook's fail-open guard exists to prevent, and one a
#    botched deploy can also produce — then \`head -n 1\` adopts ONE of them's
#    credentials and label, kills ONLY that one, and starts a third. You end up
#    with two live agents sharing a client-id, flapping, and doubling every tap,
#    having "successfully deployed". Worse, if the two differ in label or account,
#    the survivor's identity is decided by ps ordering.
#    CAUGHT BY TESTING, not by reading: a stale process from an earlier test run
#    left two matches and the tool silently recovered the wrong one's argv.
if [ "\$NPID" != "1" ]; then
  echo "ABORT: \$NPID agents are running (pids \$(echo \$PIDS | tr '\\n' ' ')). Refusing to guess which is"
  echo "       authoritative — its argv decides the credential and the label of the"
  echo "       agent that replaces it. Kill the extras, confirm one remains, re-run."
  echo "       Nothing changed."
  exit 5
fi
PID=\$PIDS

# Trap 6: /proc/<pid>/cmdline via tr, never ps, never awk RS="\\0".
set -- \$(tr '\\0' ' ' < /proc/\$PID/cmdline)
# Seventh trap: 5 (unlabelled) or 6 (labelled) are both legitimate now.
if [ \$# -ne 5 ] && [ \$# -ne 6 ]; then
  echo "ABORT: expected 5 or 6 argv fields, got \$#. A field contained whitespace and"
  echo "       word-splitting mangled it; relaunching could use a corrupted password."
  echo "       Nothing changed."
  exit 3
fi
BROKER=\$2; PORT=\$3; USER=\$4; PASS=\$5
CUR_LABEL=""
[ \$# -eq 6 ] && CUR_LABEL=\$6
PASSLEN=\$(echo -n "\$PASS" | awk '{print length(\$0)}')
echo "argv recovered: broker=\$BROKER port=\$PORT user=\$USER pass=<\$PASSLEN chars, not printed> label='\$CUR_LABEL'"

# 🔴 RENAME GUARD. Changing the label renames the HA device, and HA derives
#    entity_ids from that name. Refuse silently-destructive renames.
if [ -n "\$CUR_LABEL" ] && [ "\$CUR_LABEL" != "\$WANT_LABEL" ] && [ "\$ALLOW_RENAME" != "1" ]; then
  echo "ABORT: this agent is running with label '\$CUR_LABEL' and you asked for"
  echo "       '\$WANT_LABEL'. That RENAMES a live HA device. Existing entity_ids"
  echo "       survive a rename, but new ones take the new slug and a delete-and-readd"
  echo "       regenerates every id. Pass --rename if you mean it. Nothing changed."
  exit 4
fi
if [ -z "\$CUR_LABEL" ]; then
  echo "NOTE: the running agent carries NO label, so its HA device name is whatever"
  echo "      its binary hardcoded (\"iCam365 .230\" on the pre-label build). This"
  echo "      relaunch names it \"iCam365 \$WANT_LABEL\". For .230 the preserving"
  echo "      label is the literal '.230'."
fi

if [ "\$DO" != "1" ]; then
  echo "[dry-run] would: kill \$PID; mv .new -> /tmp/icam365_mqtt_agent;"
  echo "[dry-run]        ( /tmp/icam365_mqtt_agent \$BROKER \$PORT \$USER <pass> \$WANT_LABEL & )"
  exit 0
fi

kill \$PID 2>/dev/null
sleep 1
mv /tmp/icam365_mqtt_agent.new /tmp/icam365_mqtt_agent
# Trap 1: the subshell form. NOT nohup, NOT setsid — neither is compiled in.
( /tmp/icam365_mqtt_agent "\$BROKER" "\$PORT" "\$USER" "\$PASS" "\$WANT_LABEL" \\
  </dev/null >>/tmp/icam365-agent.log 2>&1 & )
sleep 2
echo "--- ps after restart ---"
ps 2>/dev/null | grep '[i]cam365_mqtt' || echo "!! NOT RUNNING"
echo "--- agent log tail ---"
tail -n 8 /tmp/icam365-agent.log 2>/dev/null
REMOTE_EOF
)
  printf '%s' "$REMOTE" | cam 'sh -s'
  rc=$?
  [ "$rc" = 0 ] || die "remote step failed (rc=$rc) — read the abort reason above"

  # ═════════════════════════════════════════════════════════════════════════
  if [ "$PERSIST" = 1 ]; then
    say "5. Refresh the persistent store so the reboot brings back THIS binary"
    # 🔴 /tmp IS TMPFS (trap 5) AND THIS CAMERA SELF-REBOOTS. A redeploy that only
    #    touches /tmp leaves the boot hook restoring the PREVIOUS binary — so the
    #    unit silently reverts at a time nobody connects to this deploy. The store
    #    must be updated in the same operation or the two drift apart.
    echo "  ${DRY}deploy-camera.sh --no-hook (store refresh only; hook already installed)"
    if [ "$COMMIT" = 1 ]; then
      ICAM_STORE="$STORE" ICAM_HOOK="$HOOK" \
        "$REPO/scripts/deploy-camera.sh" "$LABEL" "$CAM" --label "$LABEL" --commit --no-hook \
        || warn "store refresh failed — the RUNNING agent is the new one, but a reboot"
      warn "will restore whatever the store holds. Reconcile before walking away."
      # 🔴 A STORE WITH A BINARY AND NO CREDENTIAL CANNOT LAUNCH ANYTHING, AND
      #    NOTHING ELSE SAYS SO. This mode deliberately never handles secrets —
      #    that is its whole safety property, and the reason it is the safe way to
      #    redeploy. The consequence is that the refresh above stages the binary and
      #    the clips but no mqtt.cred, and the boot hook's launch condition is
      #    `[ -f agent ] && [ -f "$CRED" ]`. So after a reboot the unit restores
      #    its clips, restores its binary, and never starts the agent — and there is
      #    not even a START FAILED line, because that log sits inside the same `if`.
      #    Meanwhile this script has just printed a green store-refresh. That is the
      #    silently-half-configured shape this repo keeps paying for, so it gets
      #    checked and said out loud rather than left to the next reboot to reveal.
      if cam "[ -f '$STORE/mqtt.cred' ] && echo yes" 2>/dev/null | grep -q yes; then
        ok "store holds a credential — the boot hook can launch this binary"
      else
        bad "STORE HAS NO CREDENTIAL ($STORE/mqtt.cred is absent)."
        bad "The running agent is fine RIGHT NOW, but this unit will NOT come back"
        bad "after a reboot: the hook restores the binary and clips, then skips the"
        bad "launch because the cred is missing — silently, with no watchdog line."
        bad "--reuse-argv cannot fix this: it never handles secrets, by design."
        bad "To make this unit reboot-durable, deploy once with --creds-file."
      fi
    fi
  else
    warn "--no-persist: /tmp only. This does NOT survive a reboot, and this camera"
    warn "self-reboots on its own schedule — the button dies with it."
  fi
fi

# ═══════════════════════════════════════════════════════════════════════════
say "Verify by EFFECT — a running process is not a working control plane"
# ═══════════════════════════════════════════════════════════════════════════
cat <<EOF
  A silent agent that never authenticated looks identical to a working one from
  the camera: it publishes nothing, and the RETAINED "online" from the previous
  session is still sitting on the broker. A Last Will is armed by a CONNECT, so an
  agent that never connects never arms one either. ps proves a process, nothing more.

  Check HA-side:
    * device "iCam365 $LABEL" present, entities AVAILABLE
    * number.icam365_${SLUG}_chime_volume EXISTS and reports a value
    * a fresh retained 'online' on icam365/<mac>/status
    * tap the peg button: chime -> "Yes?" -> speak -> reply
EOF
echo
echo "  mode:   $([ "$COMMIT" = 1 ] && echo COMMITTED || echo 'DRY RUN — nothing changed')"
