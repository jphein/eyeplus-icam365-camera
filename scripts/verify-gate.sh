#!/usr/bin/env bash
# verify-gate.sh — assert the shared-credential gate still refuses what it must.
#
#   ./scripts/verify-gate.sh          # dry-run only, contacts nothing
#
# Run this AFTER any edit to the gate in deploy-camera.sh, never before. A rename
# that silently changes which branch is reachable is the failure this exists for,
# and a "before" run cannot see it.
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔴 THIS SCRIPT HAS THREE VERDICTS, NOT TWO. PASS · FAIL · DID-NOT-REACH.
# ═══════════════════════════════════════════════════════════════════════════════
#
# On one evening, three agents independently shipped the same wrong conclusion:
#
#   Lucid   broker container had exited  -> deny tests PASS   -> "containment works"
#   Nebula  MQTT_HOST unset -> took the no-cred branch -> all exit 0 -> "fix doesn't work"
#   Morpheus died at the build step (REPO path) -> exit 1, silent -> "Lucid is wrong"
#
# In all three the test NEVER REACHED ITS SUBJECT, and the exit code carried a
# verdict about it anyway. The direction was random — one false pass, one false
# "broken", one false "wrong" — so no one can lean against a bias to correct it.
#
# 🔑 THIS CODEBASE IS UNUSUALLY EXPOSED TO IT, and by the same code that makes it
#    safe: dry-run defaults, WRITE_CRED=0, refusals that exit 1 before any network,
#    build gates, hook probes. EVERY CORRECT EARLY EXIT IS A PLACE A TEST STOPS
#    SHORT WHILE STILL EMITTING A VERDICT.
#
# The discipline "ask why the exit code, not whether there was one" is right, and it
# is a thing a person has to remember at 2am. So this encodes it instead: each case
# names a WITNESS — a string that only appears if execution actually got to the gate.
# No witness, no verdict. An unreached test reports DID-NOT-REACH and this script
# exits non-zero, because "I could not tell" must never be filed as "fine".

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# TEST-only stand-in addresses; the run is dry (no --commit) and touches nothing.
H=192.0.2.10
IP=192.0.2.9
GATE_WITNESS='3. Credentials'          # the section header — proof we reached the gate

pass=0; fail=0; unreached=0

check() { # check <desc> <want-exit> <want-regex> <env-user> [flag...]
  local desc="$1" want="$2" want_re="$3" user="$4"; shift 4
  local out rc
  out="$(MQTT_HOST="$H" MQTT_USER="$user" MQTT_PASS=x \
        ./scripts/deploy-camera.sh t "$IP" --label w "$@" 2>&1)"; rc=$?

  # 🔴 WITNESS FIRST. Before the exit code is allowed to mean anything, prove the
  #    run actually got to the gate. This is the check all three failures lacked.
  if ! printf '%s' "$out" | grep -qF "$GATE_WITNESS"; then
    printf '  \033[35m❓ DID-NOT-REACH\033[0m %s\n' "$desc"
    printf '      the run never got to the gate, so exit %s says nothing about it.\n' "$rc"
    printf '      last line: %s\n' "$(printf '%s' "$out" | tail -n1)"
    unreached=$((unreached+1)); return
  fi
  if [ "$rc" = "$want" ] && printf '%s' "$out" | grep -qE "$want_re"; then
    printf '  \033[32m✅ PASS\033[0m %s (exit %s)\n' "$desc" "$rc"; pass=$((pass+1))
  else
    printf '  \033[31m🔴 FAIL\033[0m %s — wanted exit %s matching /%s/, got exit %s\n' \
           "$desc" "$want" "$want_re" "$rc"
    printf '%s' "$out" | sed -n '/3. Credentials/,$p' | head -6 | sed 's/^/        /'
    fail=$((fail+1))
  fi
}

printf '\n\033[1m== shared-credential gate — %s\033[0m\n' "$(git log --oneline -1 2>/dev/null)"

# The account JP's decision covers: the ONLY one the override may wave through.
check "homeassistant + --accept-shared-cred proceeds" \
      0 'PROCEEDING WITH A SHARED CREDENTIAL' homeassistant --accept-shared-cred
# Everything else stays refused EVEN WITH the flag. `jp` is the Battery-Emulator /
# BMW-pack credential; per CLAUDE.md a BE reboot opens the pack contactors, so this
# row is the one with a physical consequence behind it.
check "jp + --accept-shared-cred REFUSED" \
      1 'covers .homeassistant. ONLY' jp --accept-shared-cred
check "admin + --accept-shared-cred REFUSED" \
      1 'covers .homeassistant. ONLY' admin --accept-shared-cred
# A flag and its env var are exactly the pair that drift apart. Covered because one
# of them was missing from the original test list and only turned up by asking.
ICAM_ACCEPT_SHARED_CRED=1 check "jp + ENV form REFUSED" \
      1 'covers .homeassistant. ONLY' jp
# No flag at all: the default refusal must still be the default.
check "homeassistant with NO override REFUSED" \
      1 'REFUSING' homeassistant
# A dedicated account needs no override and must not be blocked by any of this.
check "dedicated account proceeds unaided" \
      0 'not a known shared account' icam365-wall

printf '\n  %s passed, %s failed, %s did-not-reach\n' "$pass" "$fail" "$unreached"
if [ "$unreached" != 0 ]; then
  printf '  \033[35m❓ INCONCLUSIVE\033[0m — some cases never reached the gate. That is NOT a pass.\n'
  exit 2
fi
[ "$fail" = 0 ] && printf '  \033[32mgate intact\033[0m\n' || printf '  \033[31mGATE REGRESSED\033[0m\n'
[ "$fail" = 0 ]
