#!/usr/bin/env bash
# bind-camera.sh — complete a cloud binding for ONE camera, then shut the door.
#
# This is step 2 of provisioning. Step 1 (activate-icam365.sh) puts the camera
# on WiFi and hands it the account id; this opens the camera's only route to the
# vendor cloud, waits for the binding to actually be written to flash, and closes
# the exception again.
#
# Usage:  bind-camera.sh <camera-ip> [minutes]        (default 10)
#
# ============================ WHY BINDING MATTERS ============================
# An UNBOUND camera boots into AP mode and waits ~3.5 minutes to be adopted
# before joining WiFi — and on many boots never joins at all, which is the
# "lost its WiFi config" symptom this project chased for days. A BOUND camera
# skips that phase entirely. Measured on the same unit, same firmware: [M]
#
#     unbound:  hostapd at 25.8s -> associated at 210.0s   (3.5 min in setup)
#     bound:    SCANNING at ~21s -> associated at  26.0s   (no hostapd at all)
#
# The binding is written to /home/tange.dat, which grows from 66 B (never bound,
# one record) to ~250 B. THAT FILE IS THE TEST — not a status, not a response
# code. This script waits for the file to grow and refuses to claim success
# otherwise.
#
# ============================== SAFETY =======================================
# 🔴 The camera VLAN is default-deny to WAN by deliberate policy: there is no
#    cameras->wan forwarding at all. This script does NOT change that. It adds a
#    single ACCEPT rule for ONE source address and removes it again.
# 🔴 It NEVER widens the exception to the VLAN, and it restores the firewall
#    from a backup taken before the change rather than by hand-undoing.
# 🔴 It closes by OBSERVING that no packets flow, because a rule that *reads*
#    correct has fooled this project before. Config is not behaviour.
#
# ⚠️ The binding exchange is UNENCRYPTED HTTP and carries the account id, a
#    device password and cloud storage credentials. Do not capture it to a
#    shared location, and never into this repo.

set -u

CAM="${1:?usage: bind-camera.sh <camera-ip> [minutes]}"
MINS="${2:-10}"
GW="${ICAM_GW:?set ICAM_GW to the router that holds the firewall (this public repo names no real address)}"
RULE="bind-window-$(echo "$CAM" | tr '.' '-')"
BAK="/tmp/fw-backup-$RULE.conf"

say() { printf '\n== %s\n' "$*"; }
gw()  { ssh -o ConnectTimeout=8 -o BatchMode=yes "root@$GW" "$@"; }

# The camera must already be on WiFi and answering a shell. Binding is initiated
# BY THE CAMERA, so it has to be running and reachable first.
cam() { # cam <shell-command>  -> stdout from the camera
    python3 - "$CAM" "$1" <<'PY'
import socket,sys,time,re
ip,cmd=sys.argv[1],sys.argv[2]
try:
    s=socket.socket(); s.settimeout(12); s.connect((ip,2323)); time.sleep(1.4)
    try: s.recv(65536)
    except Exception: pass
except Exception:
    print("NOSHELL"); raise SystemExit
# marker assembled ON the device so the echoed command cannot match the answer
s.send((f"A=ZQ; B=MARK; echo \"$A$B $({cmd})\"\n").encode()); time.sleep(5)
s.settimeout(7); o=b""
try:
    while True:
        d=s.recv(65536)
        if not d: break
        o+=d
except Exception: pass
m=re.findall(r'ZQMARK (.+)', o.decode(errors="replace"))
print(m[-1].strip() if m else "")
s.close()
PY
}

say "Camera $CAM — checking it is reachable and reading its binding state"
BEFORE=$(cam "ls -l /home/tange.dat | awk '{print \$5}'")
if [ "$BEFORE" = "NOSHELL" ] || [ -z "$BEFORE" ]; then
    echo "No shell on $CAM:2323. Provision it first (activate-icam365.sh) and" >&2
    echo "boot it once with the fleet card so telnet persists." >&2
    exit 1
fi
echo "   tange.dat is $BEFORE bytes"
if [ "$BEFORE" -gt 100 ] 2>/dev/null; then
    echo "   Already bound (>100 B). Nothing to do."
    exit 0
fi

say "Backing up the firewall BEFORE any change"
gw "uci export firewall > $BAK && wc -l < $BAK" | xargs echo "   lines:"

say "Opening WAN for $CAM ONLY (not the VLAN)"
gw "uci add firewall rule >/dev/null
    uci set firewall.@rule[-1].name='$RULE'
    uci set firewall.@rule[-1].src='cameras'
    uci set firewall.@rule[-1].src_ip='$CAM'
    uci set firewall.@rule[-1].dest='wan'
    uci set firewall.@rule[-1].proto='all'
    uci set firewall.@rule[-1].target='ACCEPT'
    uci commit firewall && /etc/init.d/firewall reload >/dev/null 2>&1" >/dev/null
echo "   rule '$RULE' added"

# Registration runs at startup, so a camera that already tried and failed will
# not retry promptly. Reboot it INTO the open window.
say "Rebooting the camera into the open window"
cam "sync; reboot; echo rebooting" >/dev/null 2>&1 || true
sleep 5

say "Waiting up to $MINS min for the binding to be WRITTEN TO FLASH"
echo "   (watching /home/tange.dat grow past 100 B — not a status code)"
DEADLINE=$(( $(date +%s) + MINS*60 ))
BOUND=0
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
    sleep 20
    ping -c1 -W2 "$CAM" >/dev/null 2>&1 || continue
    NOW=$(cam "ls -l /home/tange.dat | awk '{print \$5}'")
    case "$NOW" in ''|NOSHELL|*[!0-9]*) continue ;; esac
    echo "   tange.dat: $NOW B"
    if [ "$NOW" -gt 100 ]; then BOUND=1; break; fi
done

say "Closing the window — restoring from the backup, not by hand-undoing"
gw "uci import firewall < $BAK && uci commit firewall && /etc/init.d/firewall reload >/dev/null 2>&1" >/dev/null
LEFT=$(gw "nft list ruleset 2>/dev/null | grep -c '$RULE'" | tr -d ' \r')
echo "   rules matching '$RULE' remaining: ${LEFT:-?}"

# Config is not behaviour: prove it closed by watching the WAN, not by re-reading
# the ruleset. A previous revert in this project read correct while still live.
say "Verifying the close by EFFECT (15 s on the WAN interface)"
OUT=$(gw "timeout 15 tcpdump -i br-lan.38 -n -q 'src host $CAM' 2>/dev/null | head -3")
if [ -z "$OUT" ]; then
    echo "   ✅ no packets from $CAM reaching the WAN — window is shut"
else
    echo "   🔴 STILL SEEING TRAFFIC — investigate before walking away:"; echo "$OUT" | sed 's/^/      /'
fi

if [ "$BOUND" -eq 1 ]; then
    say "✅ BOUND — tange.dat grew from $BEFORE B to $NOW B"
    echo "This camera should now skip AP mode on boot and rejoin in ~25 s."
    echo "Verify by rebooting it and NOT touching it: it should return unaided."
    exit 0
fi

say "⚠️  NOT bound within $MINS min — tange.dat is still $BEFORE B"
echo "The window has been closed regardless. Most likely causes:"
echo "  * the camera was never given an account id — activate-icam365.sh must be"
echo "    run with ICAM_USERID set, and binding happens ONLY at provisioning time."
echo "    A camera already on WiFi cannot be bound retrospectively."
echo "  * the app has not adopted this device on the account yet."
exit 2
