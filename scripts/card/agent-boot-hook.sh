#!/bin/sh
# agent-boot-hook.sh — make icamagent survive a reboot, and keep the SD card
# clear of vendor recordings.
#
# THIS FILE IS NOT RUN DIRECTLY. It documents two shell blocks to APPEND to the
# vendor boot hook /home/custom_pre_init.sh (jffs2, persistent). That hook is
# already in the vendor boot chain — start.sh calls it — so anything appended
# here runs on every boot.
#
# ============================ WHY THIS EXISTS ==============================
# icamagent was first run from /tmp via SSH with no boot hook. /tmp is tmpfs, so
# a reboot erased it and nothing brought it back — the camera looked "dead" while
# every vendor service was fine. The fix is not to store the binary somewhere
# exec-capable (the card is FAT — no exec bit — and /home is jffs2 but ~83% full,
# 648 KB free, and holds the WiFi + PPCS identity). The fix is: the CARD is the
# persistent store, and a boot hook copies the binary to /tmp and runs it every
# boot. The card is the source of truth; /tmp is rebuilt from it on each boot.
#
# ============================= CARD LAYOUT =================================
#   /mnt/mmc01/0/agent/icamagent      <- the binary, staged on the card (vfat)
# Stage it with, from a workstation that can SSH the camera:
#   cat build/icamagent | ssh -p 2222 -o PubkeyAcceptedKeyTypes=+ssh-rsa \
#       root@<cam> 'mkdir -p /mnt/mmc01/0/agent && cat > /mnt/mmc01/0/agent/icamagent'
#   # then verify md5 on BOTH ends before trusting it.
#
# ============================== INSTALL ===================================
#   1. BACK UP FIRST:  cp /home/custom_pre_init.sh /home/custom_pre_init.sh.bak
#   2. Append the two blocks below to /home/custom_pre_init.sh.
#   3. 🔴 SYNTAX-CHECK or you brick boot:  sh -n /home/custom_pre_init.sh
#   4. Validate WITHOUT rebooting: kill icamagent, rm /tmp/icamagent, run the
#      launcher loop by hand, confirm :8088 comes back from the card copy.
#
# ====================== 🔴 SSH BREAKS ON EVERY REBOOT =====================
# The persistent dropbear (started from custom_pre_init.sh / start.sh with
# `mount -o bind /home/root /root`) REFUSES pubkey auth after a reboot, because
# /home/root, /home/root/.ssh and authorized_keys come back world-writable
# (0777) and dropbear rejects a world-writable $HOME. A one-time `chmod` does NOT
# survive — the perms reset on the next boot. The durable fix is a chmod in the
# boot hook, IMMEDIATELY BEFORE the dropbear start line:
#
#   chmod 700 /home/root /home/root/.ssh 2>/dev/null
#   chmod 600 /home/root/.ssh/authorized_keys 2>/dev/null
#   mount -o bind /home/root /root 2>/dev/null; /home/sbin/dropbearmulti dropbear ...
#
# Install it in place with sed against the existing dropbear line:
#   sed -i 's#mount -o bind /home/root /root#chmod 700 /home/root /home/root/.ssh 2>/dev/null; chmod 600 /home/root/.ssh/authorized_keys 2>/dev/null; mount -o bind /home/root /root#' /home/custom_pre_init.sh
# Telnet on :2323 (busybox telnetd -l /bin/sh, passwordless) is the recovery path
# when SSH is locked out — that is what this depends on staying installed.
#
# ============================== HAZARDS ===================================
# 🔴 The launcher MUST be backgrounded. start.sh WAITS for custom_pre_init.sh;
#    a foreground loop stalls boot. Both blocks below end in `&`.
# 🔴 NEVER name anything on the card firmware.bin — start.sh feeds that straight
#    to the flasher and bricks the unit. The binary is named "icamagent".
# ⚠️ The card's stable mount is /mnt/mmc01/0. Early in boot the vendor briefly
#    mounts it at /mnt and then `umount /mnt`s it, so the launcher waits and
#    tries both paths rather than assuming one.

# ---------------------------------------------------------------------------
# BLOCK 1 — icamagent auto-start + watchdog from the SD card
# ---------------------------------------------------------------------------
# 🔴 SUPERVISOR, not a one-shot. The first version started icamagent ONCE at boot
# and exited. But icamagent is OOM/janitor-killed under load (~6 on one core), and
# a bare process has no supervisor — so a mid-run death left the camera "dead" for
# HOURS with every vendor service fine (2026-08-09). This block now loops forever:
# it is both the boot starter AND the crash watchdog, respawning icamagent from the
# card copy within <=30s whenever it is not running. Backgrounded (`&`) so it never
# stalls boot; if the card is absent it just keeps checking, harmlessly.
# --- icamagent auto-start + watchdog from SD card (survives reboot AND crash) --- remove this block to revert
(
  while true; do
    for c in /mnt/mmc01/0/agent /mnt/agent; do
      if [ -f "$c/icamagent" ]; then
        if ! pidof icamagent >/dev/null 2>&1; then
          cp "$c/icamagent" /tmp/icamagent 2>/dev/null
          chmod +x /tmp/icamagent 2>/dev/null
          nohup /tmp/icamagent -w 8088 </dev/null >/tmp/icamagent.log 2>&1 &
          echo "$(date): (re)started icamagent" >> /tmp/agent-watchdog.log
        fi
      fi
    done
    sleep 30
  done
) &
# --- end icamagent auto-start + watchdog ---

# ---------------------------------------------------------------------------
# BLOCK 2 — SD recording janitor (keep the card clear of vendor motion clips)
# ---------------------------------------------------------------------------
# The vendor app records motion clips to /mnt/mmc01/0/<date>/ and there is no
# clean config toggle we could find (see notes/ and docs/). This deletes the
# date directories on a timer while preserving /agent. The glob `20*` matches
# date dirs (2026-…) and never matches `agent`.
# --- SD recording janitor (keep card clean) --- remove this block to revert
(
  while true; do
    rm -rf /mnt/mmc01/0/20* 2>/dev/null
    rm -rf /mnt/mmc01/0/.Trash-1000 2>/dev/null
    sleep 180
  done
) &
# --- end SD recording janitor ---
