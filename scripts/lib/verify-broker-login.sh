#!/usr/bin/env bash
# verify-broker-login.sh — prove a dedicated MQTT login actually works, by effect.
#
#   verify-broker-login.sh <host> <user> [--pass-from-vault <item> | --pass <pw>]
#
# Run it TWICE: once BEFORE the login is added (expect DENIED — the baseline), and
# once AFTER (expect CONNECTED). A single "after" run proves less than you think:
# it cannot distinguish "the new login works" from "something already let me in."
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 WHAT A PASS HERE MEANS — AND THE ONE THING IT DOES NOT MEAN
# ═══════════════════════════════════════════════════════════════════════════════
# A pass proves the LOGIN works: the credential authenticates and can carry the
# unit's traffic. That is identity and rotatability, and it is the whole point of
# the dedicated login.
#
# ⚠️ A pass does NOT prove containment, and this script refuses to imply it.
#    MEASURED 2026-08-11: HA's Mosquitto add-on has authentication and NO
#    authorisation — its go-auth http backend answers /superuser and /acl with an
#    unconditional 200, so every authenticated user is a superuser. A dedicated
#    login can still read and write every topic on the broker.
#
# 🔑 So this script runs the DENY probe too — and expects it to SUCCEED today.
#    That inversion is deliberate. The natural check ("can it reach its own
#    topics?") passes whether or not containment exists, so it cannot be the thing
#    that establishes it. Printing the deny probe's real result every run is what
#    stops "login verified" from quietly becoming "scoped ✓" in someone's notes.
#    When containment is actually built (Tier 2b side broker), this probe flips to
#    DENIED and that flip is the evidence — not this script passing.
#
# 🔑 THIRD VERDICT. Cases report PASS, FAIL, or DID-NOT-REACH. If the broker is
#    unreachable, nothing is claimed and the script exits 2 — "I could not tell"
#    must never be filed as "fine". Every negative case names a witness so that a
#    connection failure is never scored as a successful refusal. (The whole family
#    of errors this repo hit on 2026-08-11: a test that never reached its subject
#    still reports a verdict about it.)
set -uo pipefail

HOST="${1:-}"; USERNAME="${2:-}"; shift 2 2>/dev/null || true
PASS=""; VAULT_ITEM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pass)            PASS="${2:?}"; shift 2 ;;
    --pass-from-vault) VAULT_ITEM="${2:?}"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 22 ;;
  esac
done
[ -n "$HOST" ] && [ -n "$USERNAME" ] || {
  echo "usage: $0 <host> <user> [--pass-from-vault <item> | --pass <pw>]" >&2; exit 22; }
[ -n "$PASS" ] || { [ -n "$VAULT_ITEM" ] && PASS="$(bw get password "$VAULT_ITEM" 2>/dev/null)"; }
[ -n "$PASS" ] || { echo "no password (use --pass or --pass-from-vault)" >&2; exit 22; }

PORT=1883
ok()   { printf '  \033[32m✅ PASS\033[0m %s\n' "$*"; P=$((P+1)); }
no()   { printf '  \033[31m❌ FAIL\033[0m %s\n' "$*"; F=$((F+1)); }
unk()  { printf '  \033[35m❓ DID-NOT-REACH\033[0m %s\n' "$*"; U=$((U+1)); }
note() { printf '  \033[33m⚠️\033[0m  %s\n' "$*"; }
say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
P=0; F=0; U=0
TOPIC="icam365/verify-login-probe/$$"

command -v mosquitto_pub >/dev/null 2>&1 || { echo "mosquitto_pub missing"; exit 22; }

say "0a. is the broker even there?  (no verdict is meaningful without this)"
if timeout 6 bash -c "cat < /dev/null > /dev/tcp/$HOST/$PORT" 2>/dev/null; then
  ok "TCP $HOST:$PORT open"
else
  unk "TCP $HOST:$PORT unreachable — NOTHING below can be evaluated"
  echo; echo "  0 passed, 0 failed, 1 did-not-reach"; exit 2
fi

# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 VANTAGE-POINT CONTROL. TCP-open is NOT enough, and this cost a false alarm.
#
# MEASURED 2026-08-11: from a host off the broker's VLAN, this add-on ACCEPTS the
# TCP connection and then never returns CONNACK — the session just hangs. A
# known-good credential hung identically to a nonexistent one (both rc=124), so
# "the login is broken" and "you are standing in the wrong place" are the SAME
# OBSERVATION. Without this control the next run after a fix would have reported
# the fix as failed, and sent someone back to the UI to repair a working login.
# (The add-on binds 0.0.0.0 and answers on every leg, but the return path is
#  asymmetric — the VM replies out its default-gateway leg. See the `ha` skill.)
#
# The control needs no extra credentials: send a DELIBERATELY INVALID user. If the
# path is healthy the broker says "not authorised" promptly — proof that auth is
# being EVALUATED over this path. If that hangs too, nothing here can be judged.
# ═══════════════════════════════════════════════════════════════════════════════
say "0b. is authentication even being EVALUATED from here?  (the control)"
CTL=$(timeout 10 mosquitto_pub -h "$HOST" -p $PORT \
        -u "definitely-not-a-user-$$" -P "definitely-not-a-password" \
        -t "$TOPIC/ctl" -m x -q 1 -V 5 2>&1); CRC=$?
if [ $CRC -eq 124 ] || { [ $CRC -ne 0 ] && [ -z "$CTL" ]; }; then
  unk "a KNOWN-BAD credential neither succeeded nor was refused — it HUNG."
  note "⇒ this vantage point cannot complete an MQTT session with $HOST."
  note "   Nothing about '$USERNAME' can be concluded from here, in either"
  note "   direction. Re-run from a host on the broker's own VLAN, or from the"
  note "   HA VM itself. A hang here and a broken login look identical."
  echo; echo "  0 passed, 0 failed, 1 did-not-reach"
  echo "  ❓ INCONCLUSIVE — wrong vantage point. That is NOT a failure of the login."
  exit 2
fi
ok "a known-bad credential was promptly refused — auth IS evaluated from here"

say "1. does the login authenticate?  (this is the actual question)"
OUT=$(timeout 12 mosquitto_pub -h "$HOST" -p $PORT -u "$USERNAME" -P "$PASS" \
        -t "$TOPIC" -m up -q 1 -V 5 2>&1); RC=$?
if [ $RC -eq 0 ]; then
  ok "CONNECT + PUBLISH as '$USERNAME' succeeded"
elif echo "$OUT" | grep -qi 'not authoris\|not authoriz\|Connection Refused'; then
  no "'$USERNAME' REFUSED by the broker — $OUT"
  note "if this is the BEFORE run, that is the expected baseline, not a problem."
else
  unk "inconclusive: $OUT"
fi

say "2. can it carry the unit's own traffic?  (round-trip, by effect)"
if [ $RC -eq 0 ]; then
  ( timeout 10 mosquitto_sub -h "$HOST" -p $PORT -u "$USERNAME" -P "$PASS" \
      -t "$TOPIC/rt" -C 1 -W 6 > /tmp/.vbl.$$ 2>&1 ) & S=$!
  sleep 1.5
  timeout 8 mosquitto_pub -h "$HOST" -p $PORT -u "$USERNAME" -P "$PASS" \
      -t "$TOPIC/rt" -m roundtrip -q 1 >/dev/null 2>&1
  wait $S 2>/dev/null
  if grep -q roundtrip /tmp/.vbl.$$ 2>/dev/null; then
    ok "published and received its own message (sub+pub both work)"
  else
    no "round-trip failed: $(cat /tmp/.vbl.$$ 2>/dev/null | head -1)"
  fi
  rm -f /tmp/.vbl.$$
else
  unk "skipped — the login did not authenticate, so this measures nothing"
fi

say "3. 🔴 CONTAINMENT PROBE — reports the truth, whatever it is"
if [ $RC -eq 0 ]; then
  SEEN=$(timeout 10 mosquitto_sub -h "$HOST" -p $PORT -u "$USERNAME" -P "$PASS" \
           -t '$SYS/broker/version' -C 1 -W 6 2>/dev/null)
  if [ -n "$SEEN" ]; then
    note "NOT CONTAINED: '$USERNAME' read \$SYS ('$SEEN') — a topic that is not its own."
    note "EXPECTED TODAY. The add-on grants every authenticated user superuser."
    note "⇒ Honest label for this unit: DEDICATED IDENTITY, UNSCOPED AUTHORITY."
    note "   Do not write 'scoped' in a runbook on the strength of steps 1-2."
  else
    ok "CONTAINED: refused a topic outside its own tree — containment now EXISTS"
    note "that is a CHANGE. Tier 2b (or broker authorisation) must have landed."
  fi
else
  unk "skipped — cannot probe authority for a login that cannot authenticate"
fi

say "result"
echo "  $P passed, $F failed, $U did-not-reach"
# 🔴 THE SUMMARY MUST NOT COLLAPSE THE THIRD VERDICT.
#    The first version of this script printed "✅ login verified" and exited 0
#    while three of four cases were DID-NOT-REACH — because the final test only
#    asked "did anything FAIL?", and nothing had. Per-case honesty is worthless if
#    the aggregation is binary: it rebuilds the two-outcome harness one layer up,
#    at exactly the line a reader actually reads. ANY unreached substantive case
#    means the run cannot certify anything.
if [ $U -gt 0 ]; then
  echo "  ❓ INCONCLUSIVE — $U case(s) never reached their subject. That is NOT a pass."
  exit 2
fi
if [ $F -gt 0 ]; then echo "  ❌ login NOT working"; exit 1; fi
echo "  ✅ login verified — IDENTITY AND ROTATABILITY ONLY."
echo "     Step 3 above states this unit's actual authority. Do not upgrade this"
echo "     line to 'scoped' or 'contained' on the strength of steps 1-2."
exit 0
