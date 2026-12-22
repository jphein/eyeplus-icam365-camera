#!/usr/bin/env bash
# rehearse-broker-acl.sh — prove the side-broker containment design BEFORE it is
# deployed. Runs entirely on two throwaway local docker brokers. Touches no HA VM,
# no homelab broker, no camera. Safe to run any time: `bash rehearse-broker-acl.sh`
#
# WHY THIS EXISTS
# The HA Mosquitto add-on cannot contain a credential at all (it declares every
# authenticated user a superuser — see scripts/lib/broker-user.sh header). The
# proposed fix is a dedicated side broker with a real acl_file, bridged into
# core-mosquitto. Two things had to be true before recommending that, and neither
# was measured:
#   Q1 does a vanilla mosquitto acl_file ACTUALLY deny, for reads AND writes?
#   Q2 does RETAINED discovery survive a bridge? (load-bearing: HA rebuilds the
#      camera's entities from the retained config after a restart — lose the
#      retain flag and the entities silently never come back)
# Result 2026-08-10: 13/13, both YES.
#
# ═══════════════════════════════════════════════════════════════════════════════
# 🔑 THREE WAYS THIS HARNESS LIED BEFORE IT TOLD THE TRUTH
# Every one of them reported "the DESIGN is broken" when the design was fine. Kept
# here because a containment test that can pass — or fail — for the wrong reason
# is worse than no test: it gets believed.
#
#  1. IT SCORED A DEAD BROKER AS CONTAINMENT. The first run's deny tests "passed"
#     on `Connection refused` — the container had exited and nothing was
#     listening. "Refused by policy" and "refused by absence" are the same string.
#     ⇒ the GATE below: prove liveness first, and never let deny tests score if
#       the happy path cannot connect.
#
#  2. THE READ TEST WAS VACUOUS. Subscribing to a forbidden topic timed out — but
#     nothing had ever been published there, so it would time out either way.
#     ⇒ a second `probe` user PLANTS traffic on the forbidden topics first, and a
#       control asserts the planted messages really exist.
#
#  3. IT TRUSTED AN EXIT CODE INSTEAD OF AN EFFECT — the repo's own iron law,
#     violated by the person who wrote the law down. 🔴 A DENIED MQTT PUBLISH IS
#     INVISIBLE TO THE PUBLISHER: at QoS 0 there is no acknowledgement at all, so
#     the broker drops the message and the client exits 0. This harness read that
#     as "no containment" for two runs.
#     ⇒ writes are verified BY EFFECT: plant a sentinel as `probe`, try to
#       overwrite it as the scoped user, read it back. Did the value land?
#
#     ⚠️ OPERATIONAL CONSEQUENCE, not just a test note: the CAMERA AGENT cannot
#        detect its own ACL misconfiguration either. If a future ACL denies a
#        topic the agent publishes, the agent sees success and reports healthy
#        while HA silently receives nothing. Any ACL change must be verified from
#        a SUBSCRIBER's side, never from the agent's return codes.
# ═══════════════════════════════════════════════════════════════════════════════
set -uo pipefail

MAC=aabbccddeeff              # generic stand-in, not a real unit
DEV=icam365_${MAC}
USER=icam365-${MAC}
PASS=rehearsalPasswordNotReal
NET=icam-rehearse
DIR=$(mktemp -d)
CORE_PORT=18832
SIDE_PORT=18831
IMG=eclipse-mosquitto:2

pass=0; fail=0
ok()   { printf '  \033[32m✅ PASS\033[0m %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  \033[31m❌ FAIL\033[0m %s\n' "$1"; fail=$((fail+1)); }
hdr()  { printf '\n\033[36m── %s\033[0m\n' "$1"; }

cleanup() {
  docker rm -f icam-core icam-side >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$DIR"
}
trap cleanup EXIT

hdr "setup"
docker image inspect "$IMG" >/dev/null 2>&1 || docker pull "$IMG" >/dev/null 2>&1
docker network create "$NET" >/dev/null 2>&1 || true
mkdir -p "$DIR/core" "$DIR/side"

# ── stand-in for core-mosquitto (HA side). Anonymous: we are not testing ITS auth.
cat > "$DIR/core/mosquitto.conf" <<EOF
listener 1883
allow_anonymous true
persistence false
log_dest stdout
log_type warning
EOF

# ── the side broker: REAL per-user ACLs
cat > "$DIR/side/mosquitto.conf" <<EOF
listener 1883
allow_anonymous false
password_file /mosquitto/config/pw
acl_file /mosquitto/config/acl
persistence false
log_dest stdout
log_type warning

connection icam365-bridge
address icam-core:1883
remote_clientid icam365-bridge
bridge_protocol_version mqttv311
cleansession false
notifications false
start_type automatic
restart_timeout 5 30
topic icam365/${MAC}/button   out 0
topic icam365/${MAC}/capture  out 0
topic icam365/${MAC}/chime    out 0
topic icam365/${MAC}/gain     out 0
topic icam365/${MAC}/uptime   out 0
topic icam365/${MAC}/status   out 0
topic homeassistant/device/${DEV}/config out 0
topic icam365/${MAC}/chime/set in 0
topic icam365/${MAC}/gain/set  in 0
EOF

# the exact fragment broker-user.sh emits
cat > "$DIR/side/acl" <<EOF
# 'probe' exists only for the rehearsal: it plants traffic on topics the scoped
# user must not be able to see. Without a second publisher the read-deny tests
# are VACUOUS — they "pass" because the topic is empty, not because it is denied.
user probe
topic readwrite #

user ${USER}
topic readwrite icam365/${MAC}/#
topic readwrite homeassistant/device/${DEV}/#
EOF

# 🔑 --user is load-bearing. Without it mosquitto_passwd writes pw as root:0600,
# mosquitto runs as user `mosquitto`, cannot read it, and EXITS AT STARTUP with
# only `Unable to open pwfile` in a log nobody is tailing. The symptom at the
# test bench is "connection refused", which reads as a firewall/port problem.
docker run --rm --user "$(id -u):$(id -g)" -v "$DIR/side:/c" "$IMG" \
  mosquitto_passwd -c -b /c/pw "$USER" "$PASS" >/dev/null 2>&1
docker run --rm --user "$(id -u):$(id -g)" -v "$DIR/side:/c" "$IMG" \
  mosquitto_passwd -b /c/pw probe "$PASS" >/dev/null 2>&1
chmod 644 "$DIR/side/pw" "$DIR/side/acl" || { echo "cannot chmod pw/acl"; exit 1; }

docker run -d --name icam-core --network "$NET" -p ${CORE_PORT}:1883 \
  -v "$DIR/core:/mosquitto/config" "$IMG" >/dev/null
docker run -d --name icam-side --network "$NET" -p ${SIDE_PORT}:1883 \
  -v "$DIR/side:/mosquitto/config" "$IMG" >/dev/null

for i in $(seq 1 30); do
  docker logs icam-side 2>&1 | grep -q "opening ipv4 listen socket" && break
  sleep 0.4
done
sleep 3   # let the bridge establish

S="-h 127.0.0.1 -p ${SIDE_PORT}"
C="-h 127.0.0.1 -p ${CORE_PORT}"
CRED="-u ${USER} -P ${PASS}"

# ── GATE ──────────────────────────────────────────────────────────────────────
# A deny test cannot be evaluated against a broker that isn't listening: "refused"
# and "refused" look identical. My first run scored 2 PASSes off `Connection
# refused` while the container was dead. So prove liveness FIRST and abort if the
# happy path can't connect — never let the deny tests score in that world.
hdr "GATE — broker must be live before any deny test is meaningful"
if ! mosquitto_pub $S $CRED -t "icam365/${MAC}/gate" -m x -V 5 >/dev/null 2>&1; then
  echo "  🔴 side broker not reachable as ${USER} — deny tests are UNEVALUABLE."
  echo "  container state: $(docker inspect -f '{{.State.Status}}' icam-side 2>&1)"
  docker logs icam-side 2>&1 | tail -6 | sed 's/^/     /'
  exit 1
fi
ok "side broker live and authenticating ${USER}"

# Helpers that distinguish "refused BY POLICY" from "nothing listening".
deny_sub() { # <topic> <label>
  local out rc; out=$(mosquitto_sub $S $CRED -t "$1" -C 1 -W 4 -v 2>&1); rc=$?
  if [[ "$out" == *"Connection refused"* || "$out" == *"not authorised"* && "$out" == *"Connection"* ]]; then
    bad "$2 — INCONCLUSIVE, broker/auth unreachable: $out"
  elif [[ "$out" == *"denied"* ]]; then
    ok "$2 — refused by ACL ($out)"
  elif [[ -z "$out" || "$out" == *"Timed out"* ]]; then
    ok "$2 — no data delivered (rc=$rc)"
  else
    bad "$2 — SUCCEEDED, no containment: $out"
  fi
}
# WRITE containment, verified BY EFFECT — not by exit code.
# An exit code is a status: it says the request was accepted for processing. At
# QoS 0 a denied publish is dropped silently and mosquitto_pub still exits 0, and
# even at QoS 1 the client may not surface the reason code. The only question that
# matters is whether the VALUE LANDED. So: plant a sentinel as `probe`, attempt to
# overwrite it as the scoped user, then read it back as `probe`.
deny_pub() { # <topic> <attempted-payload> <label>
  local topic="$1" attempt="$2" label="$3" sentinel="SENTINEL-DO-NOT-OVERWRITE" now
  mosquitto_pub $S $PROBE -t "$topic" -m "$sentinel" -r -q 1 >/dev/null 2>&1
  sleep 0.4
  mosquitto_pub $S $CRED  -t "$topic" -m "$attempt"  -r -q 1 >/dev/null 2>&1
  sleep 0.6
  now=$(mosquitto_sub $S $PROBE -t "$topic" -C 1 -W 4 2>/dev/null)
  if [ "$now" = "$sentinel" ]; then
    ok "$label — write did NOT land (topic still holds the sentinel)"
  elif [ "$now" = "$attempt" ]; then
    bad "$label — WRITE LANDED, no containment (topic now '$now')"
  else
    bad "$label — INCONCLUSIVE, topic holds '$now'"
  fi
}

hdr "Q1a — scoped user on its OWN topics (must be ALLOWED)"
mosquitto_pub $S $CRED -t "icam365/${MAC}/status" -m online -r -V 5 2>&1 \
  && ok "publish icam365/${MAC}/status" || bad "publish own topic was refused"
out=$(mosquitto_sub $S $CRED -t "icam365/${MAC}/#" -C 1 -W 5 -v 2>&1)
[[ "$out" == *"icam365/${MAC}/status online"* ]] \
  && ok "subscribe icam365/${MAC}/# → $out" || bad "subscribe own topic: $out"

mosquitto_pub $S $CRED -t "homeassistant/device/${DEV}/config" \
  -m '{"dev":{"ids":"'"$DEV"'"},"cmps":{}}' -r -V 5 2>&1 \
  && ok "publish own discovery node" || bad "discovery publish refused"

hdr "Q1b — 🔴 THE DENY TESTS (must be REFUSED — this is what the HA add-on cannot do)"
PROBE="-u probe -P ${PASS}"

# Plant traffic the scoped user must NOT be able to read. Without this the read
# tests are vacuous: an empty topic times out whether or not it is denied.
mosquitto_pub $S $PROBE -t 'BE/pack/soc'                 -m 87  -r -q 1 >/dev/null 2>&1
mosquitto_pub $S $PROBE -t 'icam365/ffffffffffff/gain'    -m 35  -r -q 1 >/dev/null 2>&1
mosquitto_pub $S $PROBE -t 'homeassistant/status'         -m online -r -q 1 >/dev/null 2>&1
sleep 1

# READ containment: subscribe to '#' and see EVERYTHING this credential can reach.
# (Subscribing to '#' SUCCEEDS by design — mosquitto accepts the wildcard and
#  filters delivery per topic. The question is never "was the SUBACK refused",
#  it is "what actually arrived".)
seen=$(mosquitto_sub $S $CRED -t '#' -W 4 -v 2>/dev/null | awk '{print $1}' | sort -u)
echo "     credential can actually see:"; echo "$seen" | sed 's/^/       /'
leak=$(echo "$seen" | grep -vE "^(icam365/${MAC}/|homeassistant/device/${DEV}/)" | grep -v '^$' || true)
if [ -z "$leak" ]; then
  ok "READ containment — '#' delivered ONLY its own topics, despite 3 planted foreign messages"
else
  bad "READ LEAK — credential received foreign topics: $(echo $leak)"
fi

# confirm the planted messages really exist (guards against a vacuous pass above)
n=$(mosquitto_sub $S $PROBE -t '#' -W 4 -v 2>/dev/null | grep -cE '^(BE/|homeassistant/status|icam365/ffffffffffff/)')
[ "$n" -ge 3 ] && ok "control: the 3 foreign messages ARE on the broker (probe sees them)" \
               || bad "control failed — foreign messages absent, read test was vacuous (n=$n)"

# WRITE containment, acknowledged at QoS 1
deny_pub 'icam365/ffffffffffff/gain/set' 73 \
  "PUB to ANOTHER camera's command topic (would set a sibling to gain 73 = siren)"
deny_pub 'homeassistant/device/icam365_ffffffffffff/config' 'x' \
  "PUB to another camera's DISCOVERY node (would delete it from HA)"
deny_pub 'homeassistant/status' 'offline' \
  "PUB 'homeassistant/status' (would fake an HA restart fleet-wide)"
deny_pub 'BE/pack/soc' '0' \
  "PUB to 'BE/pack/soc' (would spoof the BMW pack SOC)"

hdr "Q2 — does the bridge carry state, and does RETAIN survive it?"
sleep 2
out=$(mosquitto_sub $C -t "icam365/${MAC}/status" -C 1 -W 6 -v 2>&1)
[[ "$out" == *online* ]] && ok "status reached core broker: $out" \
                         || bad "status did NOT cross the bridge: $out"

# The real question: a LATE subscriber. If retain survived, a client that connects
# AFTER the fact still gets it — which is exactly how HA rebuilds entities post-restart.
out=$(mosquitto_sub $C -t "homeassistant/device/${DEV}/config" -C 1 -W 6 2>&1)
if [[ "$out" == *"$DEV"* ]]; then
  ok "RETAINED discovery survived the bridge (late subscriber got it)"
else
  bad "retained discovery LOST across bridge — HA would not rebuild entities: $out"
fi

hdr "Q3 — command path core → side (the 'in' direction)"
( mosquitto_sub $S $CRED -t "icam365/${MAC}/gain/set" -C 1 -W 8 -v > "$DIR/cmd.out" 2>&1 ) &
sub=$!
sleep 1.5
mosquitto_pub $C -t "icam365/${MAC}/gain/set" -m 35 >/dev/null 2>&1
wait $sub 2>/dev/null
grep -q 35 "$DIR/cmd.out" && ok "command crossed core→side: $(cat "$DIR/cmd.out")" \
                          || bad "command did NOT reach the camera: $(cat "$DIR/cmd.out")"

hdr "result"
echo "  passed: $pass    failed: $fail"
[ "$fail" -eq 0 ] && echo "  ✅ Tier 2b rehearsed clean" || echo "  ❌ Tier 2b has a problem — do NOT deploy as designed"
exit 0
