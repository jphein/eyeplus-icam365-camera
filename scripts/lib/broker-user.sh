#!/usr/bin/env bash
# broker-user.sh — mint a per-camera MQTT identity for the icam365 fleet installer.
#
# STATUS: DRAFT / EMIT-ONLY. This script APPLIES NOTHING. It writes artefacts to a
# staging directory and prints the exact commands a human must review and run.
# There is no --apply flag on purpose (see "Why no --apply", below).
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 READ THIS BEFORE YOU BELIEVE THIS SCRIPT CONTAINS ANYTHING
# ═══════════════════════════════════════════════════════════════════════════════
#
# The obvious design — "add a Mosquitto user, give it a two-line ACL, done" — DOES
# NOT WORK on Home Assistant's Mosquitto add-on. Not "works partially". Zero effect.
#
#   [M] measured 2026-08-10 on the live broker (add-on core_mosquitto 7.1.0,
#       mosquitto 2.1.2):
#
#   * mosquitto.conf loads  auth_plugin /usr/share/mosquitto/go-auth.so
#     with  auth_opt_backends files,http
#   * the `http` backend points at a local nginx (127.0.0.1:80) whose entire
#     authorisation policy is two lines:
#           location = /superuser { return 200; }
#           location = /acl       { return 200; }
#     i.e. EVERY authenticated user is declared a superuser, and EVERY ACL check
#     is granted, unconditionally.
#   * mosquitto-go-auth grants if ANY backend grants, and a superuser bypasses ACL
#     evaluation entirely. So the files-backend ACL is never the deciding vote.
#   * Confirmed by effect, not by reading config: /etc/mosquitto/acl contains three
#     bare `user` lines and ZERO `topic` lines — it grants nobody anything — yet
#     user `jp` successfully subscribed to `$SYS/broker/version` AND to `#`
#     (full-broker wildcard) and received live traffic. A bogus user was refused,
#     so AUTHENTICATION is enforced; AUTHORISATION does not exist.
#
#   ⇒ On this broker there is authentication and NO authorisation.
#     Any credential that connects can read and write every topic in the homelab.
#
# 🔴 THE TRAP THIS SCRIPT EXISTS TO DEFUSE:
#   The natural verification of a scoped user — "can it publish its own topics?" —
#   returns YES whether or not the ACL works. The only test that distinguishes the
#   two worlds is the DENY test: can it also touch a topic it must not? Anyone who
#   checks only the happy path will ship a user that looks contained and is not,
#   and will write "scoped ✓" into the runbook. See docs/method.md — this is the
#   repo's signature failure mode (a check that passes while measuring the wrong
#   thing), and CLAUDE.md's "verify effects, never statuses".
#
# WHAT TIER 1 (this script's default output) ACTUALLY BUYS — and it is not nothing:
#   ✅ the camera stops holding Home Assistant's OWN `homeassistant` service-account
#      password. [M] the agent on the .230 unit authenticates as `homeassistant`
#      today — confirmed independently of /proc/cmdline, from the broker's own
#      connection log. That account is HA's discovery identity; putting it on a
#      device with a world-readable fleet-wide root hash is the single worst item
#      on the board, and Tier 1 removes it.
#   ✅ independently revocable — drop one `logins:` entry instead of rotating the
#      credential HA itself uses.
#   ✅ attributable in broker logs (per-unit username, not a shared one).
#   ❌ NO topic containment. None. A leaked camera credential still gets full
#      broker read/write. Do not write "scoped" in a runbook and mean "contained".
#
# Tier 2 (real containment) needs a different mechanism entirely — see
# `emit_tier2` below and the report in scratch/icam365-fleet/lucid.md.
#
# ── Why no --apply ────────────────────────────────────────────────────────────
# Tier 1 requires editing the add-on's `logins:` OPTION, then restarting the
# add-on. [M] that is NOT reachable from the HA SSH add-on: `ha addons info`
# returns "unauthorized: missing or invalid API token" and SUPERVISOR_TOKEN is
# absent (protection mode on). It needs JP in the HA UI, or protection mode off.
# And the restart briefly drops every MQTT client on the box — including the
# Battery-Emulator/BMW pack bridge. That is a human's call, not a script's.
#
# ⚠️ Hand-editing /etc/mosquitto/{acl,pw} inside the container is NOT durable:
#    [M] neither file exists in the add-on image; /etc/cont-init.d/mosquitto.sh
#    regenerates them from the add-on options on every container start. Edits are
#    silently reverted by the next add-on update. The options are the only input.
#
# Usage:
#   broker-user.sh <slug> <macflat> [--out DIR] [--broker-host HOST] [--vault]
#
#   slug      short unit name, [a-z0-9-]  e.g. newbox, wall
#   macflat   the unit's REAL MAC, 12 hex chars, colons optional.
#             Identify it from the DHCP reservation or the AP association list —
#             NEVER from the ONVIF unique_id, which is a shared placeholder across
#             every 57.x unit (see CLAUDE.md).
#
#   --broker-host   MQTT host to write into the camera cred file. REQUIRED (or set
#                   ICAM365_BROKER_HOST). Deliberately has no default: this repo is
#                   public and real addresses are never committed. Use the HA VM's
#                   leg on the CAMERA's own VLAN — the add-on binds 0.0.0.0 and
#                   answers on every leg, but off-leg return paths are asymmetric.
#   --vault         also print (never run) the Vaultwarden store command.
#
# Output artefacts land in a 0700 staging dir OUTSIDE the repo. Real credentials
# must never be written into this repo — it is public.

set -euo pipefail

die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
note() { printf '\033[36m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m⚠️  %s\033[0m\n' "$*"; }

# ── args ──────────────────────────────────────────────────────────────────────
SLUG=""; MACIN=""; OUTDIR=""; BROKER_HOST="${ICAM365_BROKER_HOST:-}"; DO_VAULT=0
USER_OVERRIDE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out)         OUTDIR="${2:?--out needs a path}"; shift 2 ;;
    --broker-host) BROKER_HOST="${2:?--broker-host needs a host}"; shift 2 ;;
    --user)        USER_OVERRIDE="${2:?--user needs a name}"; shift 2 ;;
    --vault)       DO_VAULT=1; shift ;;
    -h|--help)     sed -n '1,110p' "$0"; exit 0 ;;
    -*)            die "unknown flag: $1" ;;
    *)             if [ -z "$SLUG" ]; then SLUG="$1"; elif [ -z "$MACIN" ]; then MACIN="$1";
                   else die "unexpected arg: $1"; fi; shift ;;
  esac
done

[ -n "$SLUG" ]  || die "missing <slug>. try --help"
[ -n "$MACIN" ] || die "missing <macflat>. try --help"
[ -n "$BROKER_HOST" ] || die "missing --broker-host (or ICAM365_BROKER_HOST). No default: this repo is public."

# ── validate hard ─────────────────────────────────────────────────────────────
# Not cosmetic. MACFLAT is interpolated into ACL lines and MQTT topic filters; an
# unvalidated value containing a newline could inject an extra `topic readwrite #`
# and silently widen the grant. Same class of bug as an unescaped SQL parameter.
[[ "$SLUG" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "slug must match ^[a-z0-9][a-z0-9-]{0,31}$ (got: $SLUG)"
MACFLAT="$(printf '%s' "$MACIN" | tr -d ':-' | tr '[:upper:]' '[:lower:]')"
[[ "$MACFLAT" =~ ^[0-9a-f]{12}$ ]] || die "macflat must be 12 hex chars after stripping ':' and '-' (got: $MACIN)"

# Broker USERNAME defaults to the MAC-derived form, but is overridable with --user.
# 🔑 The username is NOT the device identity — the agent's MQTT client-id stays
#    MAC-derived (measured on the reference unit: `icam365-<macflat>`), so broker
#    logs remain per-unit exact regardless of what this is called. What the
#    username has to be good at is a different job: being recognised by a human
#    at the moment they revoke it, in an add-on YAML, at speed. `icam365-wall`
#    survives that; `icam365-<macflat>` is eyeballed wrong.
#    Runbook stage 0 already makes the slug the fleet's naming key.
# ⚠️ The tradeoff, stated because it is the kind that expires quietly: a
#    slug-named credential follows the NAME, not the device. Reuse a slug for a
#    different physical unit and the old unit's credential silently fits it.
MQTT_USER="${USER_OVERRIDE:-icam365-${MACFLAT}}"
# Validated even though we generated most of it: this string is interpolated into
# a YAML value and an ACL line. Same injection reasoning as MACFLAT below.
[[ "$MQTT_USER" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
  || die "--user must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ (got: $MQTT_USER)"
DEV_ID="icam365_${MACFLAT}"
OUTDIR="${OUTDIR:-${XDG_RUNTIME_DIR:-/tmp}/icam365-broker/${SLUG}-${MACFLAT}}"

# ── password ──────────────────────────────────────────────────────────────────
# Alphanumeric only, 32 chars (~190 bits). Restricted charset on purpose: this
# value has to survive a KEY=VALUE file parsed on the camera, a YAML add-on
# option, a mosquitto passwd file and a bridge `remote_password` line without any
# quoting rules differing between them.
#
# ⚠️ Do NOT "simplify" this to the idiomatic one-liner:
#       tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32
#    /dev/urandom is an infinite source, so `head` exits while `tr` is still
#    writing and `tr` takes SIGPIPE. Under `set -euo pipefail` that aborts the
#    whole script with exit 141 — but only sometimes: whether tr has already
#    blocked on the write is a race. It passed in isolation here and killed the
#    script in the very next run. A flaky generator is worse than a broken one;
#    it ships. Every source below is FINITE, so nothing exits early.
gen_password() {
  local raw=""
  local want=32
  local tries=0
  while [ "${#raw}" -lt "$want" ]; do
    tries=$((tries + 1))
    [ "$tries" -le 10 ] || die "password generation failed after $tries attempts"
    if command -v openssl >/dev/null 2>&1; then
      raw="${raw}$(openssl rand -base64 96 | LC_ALL=C tr -dc 'A-Za-z0-9')"
    else
      raw="${raw}$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
    fi
  done
  printf '%s' "${raw:0:$want}"
}

# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 GENERATION LOOKS IDEMPOTENT AND IS NOT. This check is the whole reason.
#
# Running this twice does not "regenerate the same credential" — it mints a SECOND
# valid one. The broker holds both quite happily, so the first stays LIVE and
# UNREVOKED with nobody tracking it, and the vault ends up with two items that
# both work. Nothing errors; nothing looks wrong.
#
# [M] 2026-08-11: this happened. Two agents generated a credential for the same
# unit because the task was both self-assigned and delegated. It was caught only
# because both artefacts happened to be checkable — not by anything in the tool.
# A runbook line would not have fired here: nobody consults a runbook to find out
# whether they are the second person to run a command.
#
# So the check lives at the point of action, and it is scoped to the EXACT item
# name — a fuzzy `icam365` search also matches the vendor cloud account
# (`icam365.tange365.com`) and would eventually pick the wrong one.
# ═══════════════════════════════════════════════════════════════════════════════
VAULT_ITEM="icam365-mqtt-${SLUG}"
ROTATE="${ICAM365_ROTATE:-0}"
if command -v bw >/dev/null 2>&1 && [ "$(bw status 2>/dev/null | grep -c '"status":"unlocked"')" = 1 ]; then
  if bw get item "$VAULT_ITEM" >/dev/null 2>&1; then
    if [ "$ROTATE" != 1 ]; then
      die "$(cat <<EOM
a credential for '${SLUG}' ALREADY EXISTS in the vault as '${VAULT_ITEM}'.

Generating another does NOT replace it. It mints a second valid credential; the
broker accepts both, and the first stays live and unrevoked with nobody tracking
it. That is the failure this refusal exists to prevent, and it has happened here.

  • deploying this unit?      use the existing one:
                              bw get password ${VAULT_ITEM}
  • genuinely rotating?       ICAM365_ROTATE=1 $0 ... — and then you MUST remove
                              the OLD logins: entry from the add-on, or the old
                              credential keeps working forever.
EOM
)"
    fi
    warn "ROTATING '${VAULT_ITEM}' — the OLD credential stays valid until you"
    warn "REMOVE its logins: entry from the add-on. Rotation is two steps, not one."
  fi
else
  # The third verdict, applied to my own precondition: not "fine", not "fail".
  warn "could not check the vault for an existing '${VAULT_ITEM}' (bw missing or"
  warn "locked). This run CANNOT tell whether it is creating a duplicate — check"
  warn "by hand before adding a logins: entry."
fi

MQTT_PASS="$(gen_password)"
[ "${#MQTT_PASS}" -eq 32 ] || die "password generation failed (got ${#MQTT_PASS} chars)"

umask 077
mkdir -p "$OUTDIR"
chmod 700 "$OUTDIR"

# ── the camera-side credential file ───────────────────────────────────────────
# Lands at /bak/icam365/mqtt.cred on the unit, mode 0600, read by custom_pre_init.sh.
CRED_FILE="$OUTDIR/mqtt.cred"
cat > "$CRED_FILE" <<EOF
MQTT_HOST=${BROKER_HOST}
MQTT_PORT=1883
MQTT_USER=${MQTT_USER}
MQTT_PASS=${MQTT_PASS}
EOF
chmod 600 "$CRED_FILE"

# ── Tier 1: the add-on `logins:` entry (identity + revocability, NO containment) ──
cat > "$OUTDIR/addon-login-entry.yaml" <<EOF
# APPEND this to the Mosquitto add-on's existing logins: list.
# 🔴 APPEND — do not replace. Removing the existing entry revokes the credential
# the Battery-Emulator/BMW pack bridge uses; per CLAUDE.md the GoodWe then reports
# "No battery", and a BE reboot opens the pack contactors (physical consequence).
#
# Settings → Add-ons → Mosquitto broker → Configuration → edit YAML → Save → Restart.
#
# This grants ${MQTT_USER} a distinct, revocable identity.
# It does NOT constrain which topics it can touch. See header of broker-user.sh.
  - username: ${MQTT_USER}
    password: ${MQTT_PASS}
EOF
chmod 600 "$OUTDIR/addon-login-entry.yaml"

# ── Tier 2 artefacts: real ACLs, on a broker that actually honours them ────────
# These are inert until a Tier-2 mechanism is chosen and deployed. They are the
# CORRECT two-line grant for this unit — the shape in the original brief is right,
# it simply has no effect on the HA add-on. Topic list below is not guessed: it was
# read out of the unit's own retained MQTT discovery payload.
#
#   camera publishes : button capture chime gain uptime status(LWT, retained)
#   camera subscribes: chime/set gain/set
#   discovery        : homeassistant/device/${DEV_ID}/config (retained)
#
# All of them sit under the two prefixes below, so the two-line ACL is complete.
emit_tier2() {
cat > "$OUTDIR/acl.fragment" <<EOF
# --- ${SLUG} (${MACFLAT}) ---
user ${MQTT_USER}
topic readwrite icam365/${MACFLAT}/#
topic readwrite homeassistant/device/${DEV_ID}/#
EOF

cat > "$OUTDIR/bridge.fragment.conf" <<EOF
# --- ${SLUG} (${MACFLAT}) : side-broker -> core-mosquitto bridge topics ---
# Explicit per-topic, NOT 'icam365/${MACFLAT}/# both': an overlapping in+out
# wildcard re-forwards command topics and is a loop waiting to happen. Enumerated
# from the unit's own discovery payload, so this list is the whole surface.
topic icam365/${MACFLAT}/button   out 0
topic icam365/${MACFLAT}/capture  out 0
topic icam365/${MACFLAT}/chime    out 0
topic icam365/${MACFLAT}/gain     out 0
topic icam365/${MACFLAT}/uptime   out 0
topic icam365/${MACFLAT}/status   out 0
topic homeassistant/device/${DEV_ID}/config out 0
topic icam365/${MACFLAT}/chime/set in 0
topic icam365/${MACFLAT}/gain/set  in 0
EOF
chmod 600 "$OUTDIR/acl.fragment" "$OUTDIR/bridge.fragment.conf"
}
emit_tier2

# ── report ────────────────────────────────────────────────────────────────────
cat <<EOF

  unit        ${SLUG}   mac ${MACFLAT}
  mqtt user   ${MQTT_USER}
  staging     ${OUTDIR}   (0700, outside the repo — never commit these)

  artefacts
    mqtt.cred               -> camera /bak/icam365/mqtt.cred (0600)
    addon-login-entry.yaml  -> Tier 1, paste into add-on options
    acl.fragment            -> Tier 2, inert until a real-ACL broker exists
    bridge.fragment.conf    -> Tier 2, side-broker bridge topics

EOF

warn "Tier 1 gives this unit its OWN revocable credential. It does NOT limit which"
warn "topics that credential can reach — the HA Mosquitto add-on grants every"
warn "authenticated user superuser. Do not record this unit as 'contained'."
echo

note "── apply (human review required; nothing above touched the broker) ──"
cat <<EOF
  1. Store the secret first, so it is recoverable if the next step is interrupted:
       bw get item icam365-mqtt-${MACFLAT} >/dev/null 2>&1 \\
         && echo "vault item exists — edit, do not duplicate" \\
         || echo "create vault item icam365-mqtt-${MACFLAT}"

  2. HA UI → Settings → Add-ons → Mosquitto broker → Configuration:
       APPEND the entry in addon-login-entry.yaml to logins:. Save. Restart add-on.
       (Not scriptable from the SSH add-on: Supervisor API is 401, no token.)
       ⚠️ The restart drops every MQTT client briefly. Check the Battery-Emulator
          reconnects and the GoodWe does NOT sit at "No battery" before moving on.

  3. Verify BY EFFECT — all four, and the DENY test is the one that matters:
EOF
cat <<EOF

     A. new user authenticates          (expect: connects, receives)
        mosquitto_sub -h ${BROKER_HOST} -p 1883 -u ${MQTT_USER} -P '<pass>' \\
          -t 'icam365/${MACFLAT}/status' -C 1 -W 8 -v

     B. old shared identity is GONE from the camera
        the unit must reconnect as ${MQTT_USER}; confirm in the broker log:
        sudo docker logs app_core_mosquitto 2>&1 | grep '${MACFLAT}' | tail -3
        ⇒ must show u'${MQTT_USER}', NOT u'homeassistant'

     C. 🔴 DENY TEST — the whole point. Expect this to FAIL (it will NOT today):
        mosquitto_sub -h ${BROKER_HOST} -p 1883 -u ${MQTT_USER} -P '<pass>' \\
          -t '#' -C 1 -W 8 -v
        ⇒ containment achieved  = "subscription denied" / no traffic
        ⇒ NO containment (today) = it prints another device's traffic
        Record whichever you actually observe. Do not skip this because A passed.

     D. existing clients unaffected (additive change, verify not assume)
        - HA MQTT integration still shows its entities
        - Battery-Emulator publishing BE/* ; GoodWe not "No battery"
        - the camera's HA entities return after the add-on restart
          (discovery is retained, so they should come back unaided)
EOF

if [ "$DO_VAULT" -eq 1 ]; then
  echo
  note "── vault (printed, NOT run — review before executing) ──"
  cat <<EOF
  bw create item "\$(bw get template item \\
    | jq --arg n 'icam365-mqtt-${MACFLAT}' --arg u '${MQTT_USER}' --arg p '<pass from ${CRED_FILE}>' \\
        '.name=\$n | .login.username=\$u | .login.password=\$p | .notes="icam365 ${SLUG} scoped MQTT user. NOT topic-contained — HA Mosquitto add-on grants all authenticated users superuser (measured 2026-08-10)."' \\
    | bw encode)"
EOF
fi

echo
warn "Shred the staging dir once the credential is in the vault and on the unit:"
echo "    rm -rf -- '$OUTDIR'"
