#!/usr/bin/env bash
# deploy-camera.sh — the camera-side half of the fleet installer.
#
# Puts the MQTT agent and its clips on one camera's persistent store and installs
# the supervised boot hook, so the unit comes back by itself after a reboot or a
# crash. Idempotent, reversible, and DRY-RUN BY DEFAULT.
#
#   deploy-camera.sh <name> <ip> [--label L] [--commit]
#   deploy-camera.sh <name> <ip> --verify         # prove the install, write nothing
#   deploy-camera.sh <name> <ip> --revert --commit
#
# ═══════════════════════════════════════════════════════════════════════════════
# WHAT THIS REFUSES TO DO, AND WHY EACH REFUSAL IS IN CODE RATHER THAN IN A DOC
# ═══════════════════════════════════════════════════════════════════════════════
#
# 🔴 IT REFUSES TO WRITE A BROKER ACCOUNT THAT IS NOT SCOPED TO THIS CAMERA.
#    JP's ruling (2026-08-10): scoped MQTT user first. The reason persistence needs
#    it is that the hook puts credentials on camera flash, and these cameras
#    disclose their admin password UNAUTHENTICATED on the VLAN (docs/security.md) —
#    so flash creds are effectively public. A shared `jp` account there puts
#    broker-wide write one unauth request away, which reaches the Battery-Emulator
#    / BMW-pack bridge and every MQTT-discovered device in the homelab.
#    ⚠️ The account actually in use today is `homeassistant` — HA's OWN service
#    account, which is HIGHER privilege than `jp`, not lower. Anyone scoping a user
#    while imagining it replaces `jp` will still ship HA's broker identity to a
#    leaky device. So BOTH names are refused by name, here, at the point of action.
#    A gate that lives only in a memory file is a gate that gets walked through.
#
# 🔴 IT REFUSES TO EDIT A BOOT HOOK IT CANNOT PROVE IS IN THE BOOT CHAIN.
#    Two files in this repo disagree about where the hook goes: this script's own
#    payload header says /bak/custom_pre_init.sh, scripts/card/agent-boot-hook.sh
#    says /home/custom_pre_init.sh. Installing to the wrong one is not an error —
#    it is a persistence feature that silently never runs, discovered weeks later
#    by a camera that did not come back. So the target is GREPPED OUT of the vendor
#    boot scripts rather than assumed, and an unproven target stops a commit.
#
# 🔴 IT VERIFIES BYTES, NOT EXIT CODES. `cp` reporting success is not proof — that
#    lesson is already in dev/Makefile's `card` target, learned when builds were
#    "staged" to a card that was physically in a camera at the time. md5 is compared
#    on both ends for every artefact.
#
# ⚠️ APPLETS THAT DO NOT EXIST ON THIS FIRMWARE and must never appear in a remote
#    command here: cut, stat, wc, pidof, timeout, diff, dirname, basename, nohup,
#    setsid, nc, curl, wget. `which` reports all of them as present — it is lying;
#    they are dangling busybox symlinks. Use: ls, awk, md5sum, sed, grep, head,
#    tail, dd, date, touch, mkdir, ps, sleep. Notably `md5sum X | cut -f1` yields an
#    EMPTY STRING and an empty-vs-empty comparison PASSES, so md5s are awk'd.
#
# TRANSPORT: the camera trusts the HA VM's dedicated ECDSA key, not this
# workstation's. Set ICAM_VIA to the HA host and every camera command is run from
# there. Nested SSH is against the general house rule and is unavoidable here —
# the key exists in exactly one place and it is not this one.
#   ICAM_VIA=ha-host  deploy-camera.sh wall 192.168.1.223 --commit
# ⚠️ That address is a STAND-IN, like every address in this repo — it is public.
#    Real addresses come from the gateway's DHCP reservations or realmwatch/fleet.yaml
#    (gitignored), never from here. Pass the real one on the command line.
# The camera's dropbear also needs two client overrides (it is hardened two ways):
#   HostKeyAlgorithms=+ecdsa-sha2-nistp256 and MACs=+hmac-sha2-256.

set -uo pipefail

# ---- knobs ----------------------------------------------------------------
STORE="${ICAM_STORE:-/bak/icam365}"      # persistent store on the camera
HOOK="${ICAM_HOOK:-}"                     # boot hook; empty = discover it
CAM_PORT="${ICAM_CAM_PORT:-2222}"
VIA="${ICAM_VIA:-}"                       # HA host to hop through; empty = direct
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK_SRC="$REPO/scripts/bak/custom_pre_init.sh"
BEGIN_MARK='# --- BEGIN icam365 agent supervisor'
END_MARK='# --- END icam365 agent supervisor'

# 🔴 THE ARTEFACT MANIFEST IS KEYED ON md5, NOT ON FILENAME — because the filenames
#    actively mislead here. MEASURED 2026-08-11 (A-law decoded, RMS over the data
#    chunk):
#      ack_full.wav      RMS 10687  peak 98.4% FS  <- the rescaler SOURCE
#      ack_soothing.wav  RMS  1069  peak  9.9% FS  <- JP's ear-approved 10% render
#      icam365_ack.wav   RMS 13250  peak 60.9% FS  <- the OLD loud beep
#    So the file NAMED like the ack is the one that must not be staged as the ack:
#    it is ~22 dB louder than the chime JP approved after three rounds of tuning
#    (0.62 -> 0.28 -> 0.10, "sounds great"). Picking by name-plausibility hands him
#    back the thing he tuned away. Exactly 10x separates ack_full from ack_soothing,
#    which is the arithmetic confirming which one is the source.
declare -A SRC=(
  [ack_full.wav]="dev/assets/ack_full.wav"
  [ack.wav]="dev/assets/ack_soothing.wav"
  [nope.wav]="dev/assets/icam365_nope.wav"
)
declare -A WANT_MD5=(
  [ack_full.wav]="39bb8c390444"
  [ack.wav]="5743cfd392a9"
  [nope.wav]="046b637796eb"
)
AGENT_SRC="dev/build/icam365_mqtt_agent"

# ---- args -----------------------------------------------------------------
NAME="" IP="" LABEL="" COMMIT=0 REVERT=0 VERIFY_RUN=0 SKIP_HOOK=0 PROBE_HOOK=0 AUDIT_HOOK=0
ACCEPT_SHARED="${ICAM_ACCEPT_SHARED_CRED:-0}"
# The ONE account JP's 2026-08-11 decision actually covers. The override below is
# scoped to this name, not to "shared accounts" as a class — see the gate.
DECIDED_SHARED_ACCOUNT=homeassistant
while [ $# -gt 0 ]; do
  case "$1" in
    --label)              LABEL="${2:-}"; shift 2 ;;
    --commit)             COMMIT=1; shift ;;
    --revert)             REVERT=1; shift ;;
    --verify-run)         VERIFY_RUN=1; COMMIT=1; shift ;;
    --no-hook)            SKIP_HOOK=1; shift ;;
    --probe-hook)         PROBE_HOOK=1; shift ;;
    --audit-hook)         AUDIT_HOOK=1; shift ;;
    --accept-shared-cred) ACCEPT_SHARED=1; shift ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 22 ;;
    *) if [ -z "$NAME" ]; then NAME="$1"; elif [ -z "$IP" ]; then IP="$1";
       else echo "unexpected argument: $1" >&2; exit 22; fi; shift ;;
  esac
done
[ -n "$NAME" ] && [ -n "$IP" ] || { echo "usage: $0 <name> <ip> [--label L] [--commit]" >&2; exit 22; }
[ -n "$LABEL" ] || LABEL="$NAME"

ok()   { printf '  \033[32m✅\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m🔴\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m⚠️\033[0m  %s\n' "$*"; }
say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
die()  { bad "$*"; exit 1; }
FAILED=0
need() { if "$@"; then return 0; else FAILED=1; return 1; fi; }

DRY="[dry-run] "
[ "$COMMIT" = 1 ] && DRY=""

# ---- transport ------------------------------------------------------------
# 🔑 THE UNION OF BOTH CLIENTS' REQUIREMENTS, and deliberately not two lists.
#    Katana reaches these units with an RSA key and needs PubkeyAcceptedKeyTypes and
#    HostKeyAlgorithms to include ssh-rsa; HA Core reaches the SAME units with its
#    own ECDSA key and needs ecdsa-sha2-nistp256 plus MACs=+hmac-sha2-256 (the
#    camera's dropbear is a hardened peer two ways). Offering an extra algorithm
#    costs nothing; maintaining two option lists costs a deploy that works from one
#    host and mysteriously does not from the other. Identical list in
#    scripts/deploy-agent.sh — change one, change both.
SSH_OPTS=(-p "$CAM_PORT" -o ConnectTimeout=8 -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new
          -o PubkeyAcceptedKeyTypes=+ssh-rsa
          -o HostKeyAlgorithms=+ssh-rsa,ecdsa-sha2-nistp256
          -o MACs=+hmac-sha2-256)

# cam_sh <command> — run a shell command ON THE CAMERA.
cam_sh_impl() {
  if [ -n "$VIA" ]; then
    ssh -o ConnectTimeout=8 -o BatchMode=yes "$VIA" \
        "ssh $(printf '%q ' "${SSH_OPTS[@]}")root@$IP $(printf '%q' "$1")"
  else
    ssh "${SSH_OPTS[@]}" "root@$IP" "$1"
  fi
}
cam_sh() { cam_sh_impl "$1"; }

# ═══════════════════════════════════════════════════════════════════════════
# --probe-hook : READ-ONLY. Answer "which custom_pre_init.sh does this unit's
# boot chain actually source?" by observation, because the repo disagrees with
# itself and installing to the uncalled one is persistence that silently never
# runs — discovered weeks later by a camera that did not come back.
# ═══════════════════════════════════════════════════════════════════════════
probe_hook() {
  say "Probing $NAME ($IP) — READ-ONLY, nothing is written"
  # Only applets proven present here: ls, grep, awk, sed, head, cat, mount, df,
  # find. No stat/wc/cut/dirname/basename — `which` would claim they exist.
  cam_sh '
    echo "### 1. Boot-chain references to custom_pre_init (the deciding evidence)"
    for f in /bak/start.sh /home/start.sh /etc/start.sh /usr/bin/start.sh \
             /bak/custom_init.sh /home/custom_init.sh /etc/custom_init.sh \
             /etc/init.d/rcS /etc/inittab; do
      [ -f "$f" ] && grep -n "custom_pre_init" "$f" 2>/dev/null | sed "s|^|  $f:|"
    done
    echo "### 2. Which custom_pre_init.sh files actually EXIST"
    for f in /bak/custom_pre_init.sh /home/custom_pre_init.sh /etc/custom_pre_init.sh; do
      if [ -f "$f" ]; then echo "  EXISTS   $f  ($(ls -l "$f" | awk "{print \$5}") bytes)";
      else echo "  absent   $f"; fi
    done
    echo "### 3. Any OTHER shell script that mentions it (catch a path we did not guess)"
    # Bounded to *.sh via find rather than `grep -r`: /bak holds p2pcam.sqfs, a
    # 3.7 MB nested squashfs, and recursing a binary is slow and prints noise.
    for f in $(find /etc /bak /home -name "*.sh" -type f 2>/dev/null | head -60); do
      grep -l "custom_pre_init" "$f" 2>/dev/null
    done | head -10 | sed "s|^|  |"
    echo "### 4. Mounts — a read-only squashfs cannot hold a hook"
    mount 2>/dev/null | grep -E " / | /bak | /home " | sed "s|^|  |"
    echo "### 5. Free space (the hook plus four artefacts need room)"
    df -h /bak /home /tmp 2>/dev/null | sed "s|^|  |"
  '
  cat <<'EOF'

  HOW TO READ THIS
  ----------------
  Section 1 is the answer. The path in the sourcing line is the file to install
  to — NOT whichever file happens to exist (section 2), and NOT the one this
  repo's comments assume. If section 1 is EMPTY, do not install: the vendor
  chain on this unit reaches custom_pre_init some other way (or not at all), and
  guessing produces a hook that never runs while every check looks fine.

  ⚠️ Section 4 reports mount FLAGS, which are a status, not an effect. A path can
     read rw and still fail to write. The install proves writability for real —
     it syntax-checks on the camera and rolls back to the pristine backup on any
     doubt — so this probe deliberately does NOT touch the filesystem to find out.

  Then:  ICAM_HOOK=<the path from section 1> ./scripts/deploy-camera.sh ...

  IF YOU ARE ALREADY IN AN SSH SESSION and just want section 1, this is the whole
  question in one command — no loops, nothing to mis-flatten:

    grep -n custom_pre_init /dev/null /bak/start.sh /home/start.sh /etc/start.sh \
         /bak/custom_init.sh /home/custom_init.sh /etc/init.d/rcS 2>/dev/null

  🔑 THE /dev/null IS LOAD-BEARING, not a typo. grep omits the filename prefix when
     it ends up reading only ONE file — and on a real unit most of those paths do not
     exist, so you get the sourcing LINE with no indication of which script it came
     from. Adding /dev/null forces multi-file mode in any grep without relying on -H
     being compiled into this busybox. Verified both ways.
  ⚠️ Judge by OUTPUT, not exit code: grep returns 2 because some listed files are
     missing, even when it found a match. The exit code says nothing here.
EOF
}

# ═══════════════════════════════════════════════════════════════════════════
# prove_reachable — does a REAL BOOT reach the supervisor block?
# ═══════════════════════════════════════════════════════════════════════════
# 🔴 THE CHECK WHOSE ABSENCE SHIPPED A DEAD PERSISTENCE FEATURE. Everything else
#    about the install was verified — bytes, md5, sh -n, exactly-one-block, and the
#    block's own restore logic under ICAM_ONESHOT. All of it true, and the feature
#    did not work, because no check asked the one question that mattered: is the
#    block on a line a boot ever gets to?
#
# Sound rather than heuristic, and that is the whole reason the block goes at the
# top: with nothing executable before it, "a boot reaches it" needs no analysis of
# vendor control flow and no execution of vendor boot commands. Two assertions:
#   1. every line before the block is a shebang, a comment, or blank — so nothing
#      can exit, return, or branch away before it;
#   2. no `exit` or `return` appears before it at all (belt and braces, and it
#      names the specific killer so a future reader sees what is being excluded).
#
# ⚠️ Deliberately NOT executed. Running the preamble to "prove" it completes would
#    execute vendor boot lines on a live camera — mounts, dropbear — and the safety
#    of the static proof is bought precisely by putting the block where the preamble
#    is empty. If a future edit moves the block down, this check fails LOUDLY rather
#    than degrading into an execution test nobody dares run.
prove_reachable() {
  local bl pre exits
  bl="$(cam_sh "grep -n '$BEGIN_MARK' '$HOOK' | head -n 1 | awk -F: '{print \$1}'" | tr -d '\r\n')"
  case "$bl" in ''|*[!0-9]*)
    bad "cannot locate the supervisor block in $HOOK — reachability UNPROVEN"; return 1 ;;
  esac
  if [ "$bl" = "1" ]; then
    ok "block is at line 1 — a boot cannot avoid it"
    return 0
  fi
  # Lines before the block that are not shebang / comment / blank.
  pre="$(cam_sh "head -n $((bl-1)) '$HOOK' | grep -vE '^[[:space:]]*(#|\$)' | head -n 5")"
  exits="$(cam_sh "head -n $((bl-1)) '$HOOK' | grep -nE '^[[:space:]]*(exit|return)([[:space:]]|\$)'")"
  if [ -z "$pre" ] && [ -z "$exits" ]; then
    ok "REACHABILITY PROVEN: block at line $bl, nothing executable precedes it"
    return 0
  fi
  bad "REACHABILITY NOT PROVEN — the block is at line $bl and code runs before it."
  bad "A real boot may exit before reaching it. That is the 2026-08-12 wall failure:"
  bad "an appended block sat after the vendor's top-level 'exit 0' and never ran,"
  bad "while every other check passed and no watchdog log was written to say so."
  [ -n "$exits" ] && { bad "exit/return before the block:"; printf '%s\n' "$exits" | sed 's/^/      /'; }
  [ -n "$pre" ] && { bad "executable lines before the block:"; printf '%s\n' "$pre" | sed 's/^/      /'; }
  return 1
}

# ═══════════════════════════════════════════════════════════════════════════
# 🔴 THE TAG VERIFIES COMMITTED HISTORY. THE WORKING TREE IS WHAT RUNS.
# ═══════════════════════════════════════════════════════════════════════════
# team-lead caught this by checking `git status` before a deploy: `deploy-floor` at
# the right commit AND `M scripts/deploy-camera.sh` were true at the same moment. The
# tag is a claim about what is committed; a deploy executes what is on disk. Both
# statements were correct and only one of them was about the thing about to run.
#
# 🔑 That is the same shape as everything else here — a name standing in for the
#    thing itself — and it lands on the mechanism I built to fix the previous
#    instance of it. A floor tag stops you running a STALE tool. It says nothing
#    about running a HALF-EDITED one.
#
# So the tool checks itself, rather than asking an operator to remember a second
# command at 5am. Escape hatch is explicit and named for what it is: the test loop in
# this repo runs --commit against fake cameras with a dirty tree constantly, and that
# is legitimate — but it should have to say so.
self_check() {
  command -v git >/dev/null 2>&1 || { warn "git absent — cannot self-check the tree"; return 0; }
  git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || return 0
  local dirty floor
  dirty="$(git -C "$REPO" status --porcelain -- \
            scripts/deploy-camera.sh scripts/deploy-agent.sh scripts/bak/custom_pre_init.sh 2>/dev/null)"
  if [ -n "$dirty" ]; then
    bad "REFUSING: the deploy scripts have UNCOMMITTED changes, and a deploy runs the"
    bad "working tree, not the tag. You would be putting a half-edited tool into flash."
    printf '%s\n' "$dirty" | sed 's/^/      /'
    bad "Commit them (and move deploy-floor), or ICAM_ALLOW_DIRTY=1 to proceed knowingly."
    return 1
  fi
  ok "deploy scripts are clean — the tree matches committed history"
  if git -C "$REPO" rev-parse -q --verify deploy-floor >/dev/null 2>&1; then
    if git -C "$REPO" merge-base --is-ancestor deploy-floor HEAD 2>/dev/null; then
      floor="$(git -C "$REPO" log --oneline -1 deploy-floor 2>/dev/null)"
      ok "HEAD is at or above deploy-floor ($floor)"
    else
      bad "REFUSING: HEAD is BELOW deploy-floor — this checkout predates a fix that"
      bad "matters. git log --oneline -1 deploy-floor, then update."
      return 1
    fi
  fi
  return 0
}
if [ "$COMMIT" = 1 ] && [ "${ICAM_ALLOW_DIRTY:-0}" != 1 ]; then
  say "0. Self-check — is the tool about to run the code we think it is?"
  self_check || exit 1
fi

# Runs before the build: a read-only question should not need a cross-compile.
if [ "$PROBE_HOOK" = 1 ]; then probe_hook; exit 0; fi

# --audit-hook: READ-ONLY reachability audit of an EXISTING install. Answers "is the
# block on a line a boot reaches?" for a unit deployed earlier — including one
# deployed by the appending version, which is every unit before 2026-08-12.
if [ "$AUDIT_HOOK" = 1 ]; then
  [ -n "$HOOK" ] || die "--audit-hook needs ICAM_HOOK=<path> (get it from --probe-hook)"
  say "Auditing $HOOK on $NAME ($IP) — READ-ONLY"
  if prove_reachable; then
    ok "this install would survive a reboot (placement-wise)"; exit 0
  else
    bad "this install is DEAD CODE on a real boot — redeploy to fix placement"; exit 1
  fi
fi

# cam_put <local-file> <remote-path> — stream bytes in. No scp: the camera has a
# minimal dropbear and `cat >` is the transport dev/README.md measured working.
cam_put() {
  if [ -n "$VIA" ]; then
    ssh -o ConnectTimeout=8 -o BatchMode=yes "$VIA" \
        "ssh $(printf '%q ' "${SSH_OPTS[@]}")root@$IP $(printf '%q' "cat > '$2'")" < "$1"
  else
    ssh "${SSH_OPTS[@]}" "root@$IP" "cat > '$2'" < "$1"
  fi
}

# ═══════════════════════════════════════════════════════════════════════════
say "1. Local artefacts — build and verify before touching anything remote"
# ═══════════════════════════════════════════════════════════════════════════
( cd "$REPO/dev" && make ) >/tmp/icam-build.log 2>&1 \
  && ok "cross-build clean (dev/Makefile ABI check passed)" \
  || { sed 's/^/    /' /tmp/icam-build.log; die "build failed"; }

[ -f "$REPO/$AGENT_SRC" ] || die "$AGENT_SRC missing after a successful build"

# 🔴 The ABI check in the Makefile already ran, but re-assert LINKAGE here: a
#    -static build passes every ABI check and then silently loses select(),
#    clock_gettime() and time() on this uClibc. That failure is invisible until
#    the broker drops the client at 91 s with the timing code looking correct.
if file "$REPO/$AGENT_SRC" | grep -q 'dynamically linked'; then
  ok "agent is DYNAMICALLY linked (static breaks select/clock_gettime/time here)"
else
  need false; bad "agent is STATIC — refusing to deploy; see dev/README.md"
fi

for dst in "${!SRC[@]}"; do
  s="$REPO/${SRC[$dst]}"
  [ -f "$s" ] || { need false; bad "missing asset ${SRC[$dst]}"; continue; }
  got="$(md5sum "$s" | awk '{print substr($1,1,12)}')"
  if [ "$got" = "${WANT_MD5[$dst]}" ]; then
    ok "$dst <- ${SRC[$dst]} (md5 $got)"
  else
    need false
    bad "$dst <- ${SRC[$dst]}: md5 $got, manifest expects ${WANT_MD5[$dst]}"
    warn "if this asset was INTENTIONALLY changed, re-measure its level before"
    warn "updating the manifest — icam365_ack.wav is ~22 dB above JP's approved chime"
  fi
done

# ═══════════════════════════════════════════════════════════════════════════
say "2. Hook payload — syntax-check the fragment LOCALLY, before it can brick a boot"
# ═══════════════════════════════════════════════════════════════════════════
[ -f "$HOOK_SRC" ] || die "hook source $HOOK_SRC missing"
FRAG=$(mktemp /tmp/icam-frag.XXXXXX.sh)
awk -v b="$BEGIN_MARK" -v e="$END_MARK" \
    'index($0,b){f=1} f{print} index($0,e){f=0}' "$HOOK_SRC" > "$FRAG"
grep -q "$BEGIN_MARK" "$FRAG" && grep -q "$END_MARK" "$FRAG" \
  || die "could not extract the sentinel-delimited block from $HOOK_SRC"
# Substitute the store path, then PROVE the substitution took — a sed that matches
# nothing exits 0 and leaves the default silently in place.
sed -i "s#^ICAM_BAK=.*#ICAM_BAK=$STORE#" "$FRAG"
grep -q "^ICAM_BAK=$STORE\$" "$FRAG" || die "store-path substitution did not take"
sh -n "$FRAG" && ok "sh -n clean ($(awk 'END{print NR}' "$FRAG") lines, store $STORE)" \
              || { need false; bad "sh -n FAILED on the hook fragment"; }
grep -nE '\b(nohup|setsid|pidof|cut|stat|wc|timeout|dirname|basename)\b' "$FRAG" \
  | grep -v '^\s*[0-9]*:\s*#' >/tmp/icam-applet.txt 2>/dev/null
if [ -s /tmp/icam-applet.txt ]; then
  need false; bad "hook fragment calls an applet this firmware does not have:"
  sed 's/^/      /' /tmp/icam-applet.txt
else
  ok "no missing-applet calls in the fragment (nohup/setsid/pidof/cut/stat/...)"
fi

[ "$FAILED" = 0 ] || die "local checks failed — nothing was sent to $NAME"

# ═══════════════════════════════════════════════════════════════════════════
say "3. Credentials — the scoped-user gate"
# ═══════════════════════════════════════════════════════════════════════════
# Creds come from the environment, never from this repo and never from a file in
# it. The deploy is what writes them to the camera; this is the only place they
# touch disk on the device.
MQTT_HOST="${MQTT_HOST:-}"; MQTT_PORT="${MQTT_PORT:-1883}"
MQTT_USER="${MQTT_USER:-}"; MQTT_PASS="${MQTT_PASS:-}"
if [ -z "$MQTT_USER" ] || [ -z "$MQTT_PASS" ] || [ -z "$MQTT_HOST" ]; then
  warn "MQTT_HOST/MQTT_USER/MQTT_PASS not set — no credential file will be written"
  WRITE_CRED=0
  # 🔑 GATE FIRST, INSPECT SECOND — and that order is a bug fix, not tidiness.
  #    This gate used to sit AFTER the leftover-credential inspection below, which
  #    meant a hook-installing deploy printed a green
  #    "✅ 'X' is not a known shared account — leaving it in place"
  #    and was then refused two lines later. A cheerful line contradicted by the
  #    outcome, which is the exact defect I fixed in the shared-cred gate earlier
  #    tonight and reproduced here within the hour.
  #    It also misled two readers: reviewing the `case` arm in isolation says
  #    "named and proceeds", because what decides the run is a gate AFTER the esac.
  #    Reading the right lines and still getting the outcome wrong is
  #    reachability-vs-evaluation one more time — so the gate now runs before there
  #    is anything to misread, and the leftover is only inspected on paths that
  #    actually continue.
  # ═══════════════════════════════════════════════════════════════════════════
  # 🔴 NO CREDENTIAL, NO HOOK. THE ARTIFACT IS THIS RUN'S BY CONSTRUCTION.
  # ═══════════════════════════════════════════════════════════════════════════
  # This is the stronger form of the fix, and it is available because "always write"
  # cannot be done literally — the tool cannot write a credential it was not given.
  # What it CAN do is refuse to create or relaunch persistence without one.
  #
  # Installing the hook (or --verify-run, which kills the agent and relaunches it
  # from the store) means committing to an identity that will authenticate on every
  # future boot. If this run supplies that identity, md5-verify proves the flash
  # holds OUR credential and no provenance judgement about a leftover is ever needed:
  # the artifact is this run's BY CONSTRUCTION rather than BY INSPECTION.
  #
  # ⚠️ RETIRING A CLAIM OF MY OWN. This branch used to say the hook installing
  #    without creds and waiting for mqtt.cred to appear was "a legitimate staged
  #    state, not a failure." That was my assertion, never a workflow anyone used,
  #    and it is precisely the affordance that made the stale-cred hazard reachable.
  #    An unused affordance that creates a hazard is not a feature.
  #
  # --no-hook remains the escape for a store-only refresh, which is exactly what
  # deploy-agent.sh --reuse-argv uses — that mode never handles secrets by design, so
  # it must stay able to run without them.
  if [ "$COMMIT" = 1 ] && [ "$SKIP_HOOK" != 1 ] && [ "$REVERT" != 1 ]; then
    bad "REFUSING: installing the boot hook commits this camera to a credential on"
    bad "every future boot, and none was supplied. Without it this run cannot make the"
    bad "flash hold a credential it can vouch for — it could only inspect whatever is"
    bad "already there and hope. Pass MQTT_HOST/MQTT_USER/MQTT_PASS."
    bad "For a store-only refresh that leaves the existing hook alone, use --no-hook."
    exit 1
  fi
  # ═══════════════════════════════════════════════════════════════════════════
  # 🔴 THE OTHER HALF OF THE STALE-CRED HOLE, AND THE GATE COULD NOT SEE IT.
  # ═══════════════════════════════════════════════════════════════════════════
  # The shared-account gate lives in the WRITE_CRED=1 branch. That was reported as a
  # feature — "already flash-aware, it only fires when creds go to flash" — and it is
  # exactly what makes it BLIND HERE. Writing nothing does not mean nothing is there.
  # A deploy with no creds, onto a unit still holding a PREVIOUS deploy's cred, used
  # to: leave that cred alone, satisfy the restore precondition (which asks only
  # whether the file EXISTS), install the hook, and relaunch the agent authenticating
  # as whatever account the old file names — reporting success throughout.
  #
  # 🔑 THE GATE GUARDED THE ACT OF WRITING; THE HAZARD IS THE STATE OF THE FLASH.
  #    Those are not the same thing, and the structural property I was pleased with
  #    is precisely what hid the difference. md5-verify closed the "our write silently
  #    failed" half; this closes the "someone else's cred is still there" half.
  #
  # Reads the USERNAME only — never the password. A username is not a secret, and
  # naming it is the whole point: the operator can see which identity the boot hook
  # will actually use, instead of inferring it from a file's mere presence.
  existing_user="$(cam_sh "awk -F= '/^MQTT_USER=/{print \$2}' '$STORE/mqtt.cred' 2>/dev/null" | tr -d '\r\n')"
  if [ -z "$existing_user" ]; then
    warn "no existing credential found at \$STORE/mqtt.cred either — the hook installs"
    warn "fine and simply waits; the agent starts when that file appears. That is a"
    warn "legitimate staged state, not a failure."
  else
    warn "an EXISTING credential is already on flash, and this run is not replacing it."
    warn "the boot hook will authenticate as: '$existing_user'"
    case "$existing_user" in
      homeassistant|jp|admin|mqtt)
        if [ "$ACCEPT_SHARED" = 1 ] && [ "$existing_user" = "$DECIDED_SHARED_ACCOUNT" ]; then
          bad "PROCEEDING: leaving the SHARED account '$existing_user' on this camera's"
          bad "flash by explicit override. Nothing about this deploy migrates it."
        else
          bad "REFUSING: '$existing_user' is a shared/high-privilege account and it is"
          bad "ALREADY on this camera's flash. This deploy would install persistence"
          bad "that keeps authenticating as it, and would report success — the exact"
          bad "shape where a migration is complete everywhere except on the device."
          bad "To MIGRATE it, pass the new credential (MQTT_HOST/MQTT_USER/MQTT_PASS)"
          bad "so this run overwrites the file and verifies the replacement by md5."
          bad "To knowingly leave it, --accept-shared-cred (covers"
          bad "'$DECIDED_SHARED_ACCOUNT' only)."
          exit 1
        fi ;;
      *)
        ok "'$existing_user' is not a known shared account — leaving it in place" ;;
    esac
  fi

else
  WRITE_CRED=1
  case "$MQTT_USER" in
    homeassistant|jp|admin|mqtt)
      # 🔴 THE OVERRIDE IS SCOPED TO THE DECIDED ACCOUNT, NOT TO "shared accounts"
      #    AS A CLASS. JP decided 'homeassistant'. A blanket flag waves through
      #    'jp' — the Battery-Emulator's credential — under a decision that never
      #    covered it, and leaking that one reaches the BMW pack bridge (GoodWe
      #    "No battery"; a BE reboot opens the pack contactors).
      #
      #    MEASURED 2026-08-11: it did exactly that. `--accept-shared-cred` with
      #    MQTT_USER=jp exited 0 while PRINTING "you are outside the recorded
      #    decision". 🔑 A boundary that announces itself and then steps over it is
      #    a WARNING, NOT A GATE — and it reads as a gate to everyone downstream,
      #    which is worse than having neither.
      #
      #    So: consent is per-account. Widening the decision means editing
      #    DECIDED_SHARED_ACCOUNT above, which is a diff someone reviews, rather
      #    than a flag someone types at 2am.
      if [ "$MQTT_USER" != "$DECIDED_SHARED_ACCOUNT" ]; then
        bad "REFUSING: --accept-shared-cred covers '$DECIDED_SHARED_ACCOUNT' ONLY."
        bad "MQTT_USER='$MQTT_USER' is outside JP's recorded decision, and the"
        bad "override does not stretch to it. This is not a flag you can widen at"
        bad "the command line — it is a decision that needs JP."
        [ "$MQTT_USER" = jp ] && {
          bad "'jp' in particular is the Battery-Emulator / BMW-pack credential."
          bad "Leaking it reaches the pack bridge, and that has physical consequences."
        }
        exit 1
      fi
      if [ "$ACCEPT_SHARED" != 1 ]; then
        bad "REFUSING: MQTT_USER='$MQTT_USER' is a shared/high-privilege account."
        bad "This camera leaks its own storage to anyone on the VLAN, so writing that"
        bad "account to its flash hands out broker-wide write. JP's original ruling was"
        bad "a SCOPED user per unit, ACL-limited to icam365/<mac>/# and its own node."
        bad "Note '$MQTT_USER' — the account in use today is homeassistant, HA's own"
        bad "service identity, which is HIGHER privilege than jp, not lower."
        bad ""
        bad "JP has since DECIDED to accept this exposure for now (see below). If that"
        bad "is the deploy you mean, say so explicitly:"
        bad "    --accept-shared-cred     (or ICAM_ACCEPT_SHARED_CRED=1)"
        exit 1
      fi
      # ═══════════════════════════════════════════════════════════════════════
      # THE ACKNOWLEDGED PATH. Loud on purpose: this is the one step that puts a
      # broker-wide credential on a device that discloses its own storage.
      # ═══════════════════════════════════════════════════════════════════════
      bad "PROCEEDING WITH A SHARED CREDENTIAL — '$MQTT_USER' — BY EXPLICIT OVERRIDE."
      bad "What this actually does: writes '$MQTT_USER' and its password to"
      bad "$STORE/mqtt.cred on a camera that discloses its admin password to any"
      bad "unauthenticated request on the VLAN (docs/security.md). Anyone who can"
      bad "reach the camera can therefore read this credential."
      case "$MQTT_USER" in
        homeassistant)
          bad "'$MQTT_USER' is HOME ASSISTANT'S OWN broker identity. It cannot be"
          bad "rotated or revoked without breaking HA itself — which is the specific"
          bad "way it is worse than a dedicated account, quite apart from privilege." ;;
        jp)
          bad "'jp' is the SHARED HUMAN account. Leaking it also reaches the"
          bad "Battery-Emulator / BMW-pack bridge (GoodWe -> 'No battery')."
          bad "⚠️ JP's decision covers 'homeassistant'. It does NOT cover 'jp'."
          bad "   If you are here with 'jp', you are outside the recorded decision." ;;
        *)
          bad "⚠️ JP's decision covers 'homeassistant' only — NOT '$MQTT_USER'."
          bad "   You are outside the recorded decision." ;;
      esac
      # 🔑 THE CONDITION, WRITTEN NEXT TO THE DECISION. Per CLAUDE.md: nothing
      #    re-examines a decision when its premise moves, least of all when the
      #    deciding party is the one who moves it — from the inside that just feels
      #    like the next thing you did. So the premise is stated here, at the point
      #    of action, rather than in a memory file nobody re-reads mid-deploy.
      warn "RECORDED CONDITION (2026-08-11): JP accepted this because a scoped user"
      warn "would be scoped IN NAME ONLY — HA's Mosquitto has authentication and no"
      warn "authorisation (nginx /superuser returns 200; every authenticated user is"
      warn "a superuser), so scoping buys nothing today. The side broker is deferred."
      warn "⇒ THIS DECISION EXPIRES IF EITHER MOVES: authorisation gets fixed on the"
      warn "  broker, or a side broker appears. At that point a scoped user starts"
      warn "  buying real containment and this override should stop being used."
      warn "It is NOT 'shared creds are fine' — it is 'scoping is currently inert'." ;;
    # 🔴 THIS ARM EXISTS BECAUSE THE CODE FELL THROUGH TO IT ONCE. With the
    #    override taken, the shared-account branch printed its red warnings and
    #    then execution reached an unconditional "✅ is not a known shared
    #    account" — a cheerful line flatly contradicting the four red ones above
    #    it, in the same output. Caught by running the override, not by reading
    #    the diff. It is the repo's signature hazard produced by my own hand:
    #    a self-report that looks identical whether or not it is true. The
    #    reassurance now lives in the arm that earns it and nowhere else.
    *)
  ok "MQTT_USER='$MQTT_USER' is not a known shared account"
  # 🔴 DO NOT LET THIS READ AS CONTAINMENT. It checks the NAME and nothing else.
  #    MEASURED 2026-08-11 (scripts/lib/broker-user.sh): HA's Mosquitto add-on has
  #    authentication and NO AUTHORISATION. mosquitto-go-auth's http backend is a
  #    local nginx whose entire policy is `location = /superuser { return 200; }` —
  #    every authenticated user is a superuser, superusers bypass ACL evaluation,
  #    and go-auth grants if any backend grants. So the files ACL is never the
  #    deciding vote: `jp` subscribed to `#` and received another device's traffic.
  #    ⇒ A SCOPED USER IS TODAY SCOPED IN NAME ONLY. This gate stops the specific
  #    mistake of shipping HA's own identity to a leaky device, which is worth
  #    doing — but it does NOT yet deliver the containment JP's ruling was for.
  #    The natural check ("can the scoped user reach its own topics?") passes
  #    whether or not the ACL works, so it cannot be the thing that clears this.
  bad "BUT: the broker's ACL is MEASURED INERT — every authenticated user is a"
  bad "superuser (nginx /superuser returns 200). A scoped user is currently"
  bad "scoped in NAME ONLY, so flash creds still imply broker-wide write."
  warn "This gate prevents shipping HA's own identity; it does not yet deliver"
  warn "JP's containment. Fix authorisation broker-side before relying on it." ;;
  esac
fi

# ═══════════════════════════════════════════════════════════════════════════
say "4. Camera — reachability and boot-hook discovery"
# ═══════════════════════════════════════════════════════════════════════════
CAM_MAC="$(cam_sh 'cat /sys/class/net/wlan0/address 2>/dev/null' 2>/dev/null | tr -d '\r\n')"
if [ -z "$CAM_MAC" ]; then
  bad "cannot reach $NAME at $IP:$CAM_PORT${VIA:+ via $VIA} (or wlan0 has no MAC)"
  [ "$COMMIT" = 1 ] && die "aborting"
  warn "dry-run continues offline; remote steps below are printed, not proven"
else
  ok "reached $NAME — wlan0 MAC $CAM_MAC (the only per-unit identity these units have)"
fi

if [ -z "$HOOK" ] && [ -n "$CAM_MAC" ]; then
  # Prove the hook is in the boot chain by finding a vendor script that CALLS it.
  for cand in /bak/custom_pre_init.sh /home/custom_pre_init.sh; do
    hit="$(cam_sh "grep -l 'custom_pre_init' /bak/start.sh /home/start.sh /bak/custom_init.sh /home/custom_init.sh 2>/dev/null | head -3; echo ---; grep -h 'custom_pre_init' /bak/start.sh /home/start.sh /bak/custom_init.sh /home/custom_init.sh 2>/dev/null | head -5")"
    if printf '%s' "$hit" | grep -q "$cand"; then HOOK="$cand"; fi
  done
  if [ -n "$HOOK" ]; then
    ok "boot hook proven in the vendor chain: $HOOK"
  else
    bad "could not PROVE any custom_pre_init.sh is called by the vendor boot chain."
    bad "This repo disagrees with itself about the path (/bak vs /home), and an"
    bad "install to the uncalled one is persistence that silently never runs."
    bad "Pass ICAM_HOOK=<path> once you have confirmed it, or investigate start.sh."
    [ "$COMMIT" = 1 ] && [ "$SKIP_HOOK" = 0 ] && die "refusing to guess"
  fi
fi

# ═══════════════════════════════════════════════════════════════════════════
# ═══════════════════════════════════════════════════════════════════════════
# 🔴 /bak IS jffs2 MOUNTED READ-ONLY, AND NOTHING HERE USED TO KNOW THAT.
# ═══════════════════════════════════════════════════════════════════════════
# The first wall deploy only worked because a human had manually remounted rw. On
# the re-apply /bak was ro again, every write failed "Read-only file system", and —
# because a stage() failure only RECORDED itself — the run carried on and killed the
# running agent it could no longer restore. The camera ended up worse than before
# the deploy that was meant to repair it.
#
# 🔑 The mount state is a PRECONDITION, so it is established before the first write
#    and never discovered by one failing. And the original state is restored, not
#    assumed: the operator may have had /bak rw on purpose, and a deploy that
#    silently leaves flash writable is its own small hazard.
BAK_MNT="${STORE%/*}"; [ -n "$BAK_MNT" ] || BAK_MNT=/
REMOUNTED_RW=0
restore_bak_mount() {
  [ "$REMOUNTED_RW" = 1 ] || return 0
  REMOUNTED_RW=0
  if cam_sh "mount -o remount,ro '$BAK_MNT' 2>/dev/null; echo DONE" 2>/dev/null | grep -q DONE; then
    ok "restored $BAK_MNT to read-only"
  else
    warn "could NOT restore $BAK_MNT to ro — it is left WRITABLE until the next boot"
  fi
}
store_writable() {
  cam_sh "mkdir -p '$STORE' 2>/dev/null && touch '$STORE/.icam-wtest' 2>/dev/null \
          && rm -f '$STORE/.icam-wtest' && echo WOK" 2>/dev/null | grep -q WOK
}
if [ "$COMMIT" = 1 ] && [ -n "$CAM_MAC" ]; then
  if store_writable; then
    ok "$BAK_MNT is writable — no remount needed"
  else
    warn "$BAK_MNT is read-only (jffs2 default) — remounting rw for this deploy"
    trap restore_bak_mount EXIT
    cam_sh "mount -o remount,rw '$BAK_MNT' 2>/dev/null" >/dev/null 2>&1
    if store_writable; then
      REMOUNTED_RW=1
      ok "remounted $BAK_MNT rw (will restore ro on exit, however this run ends)"
    else
      die "$BAK_MNT is NOT writable even after remount,rw — refusing to start.
     A partial deploy from here kills the running agent and cannot restore it,
     which is exactly what happened on the wall on 2026-08-12."
    fi
  fi
fi


if [ "$REVERT" = 1 ]; then
  say "REVERT — remove the block and the store"
  if [ "$COMMIT" = 1 ]; then
    # ═══════════════════════════════════════════════════════════════════════
    # 🔴 REVERT MUST RESTORE THE MODE, NOT ONLY THE CONTENT.
    # ═══════════════════════════════════════════════════════════════════════
    # Stripping the block alone left the file at 755 — because the install chmods it
    # — while DELETING the terminator that lived inside the block. Net effect of a
    # "revert": an executable vendor hook whose never-run bind-mount and dropbear
    # lines go LIVE at the next boot. That is precisely the trade declined in the
    # install path, reintroduced by the undo, and it opens a window that matters:
    # the standard repair sequence is revert-then-redeploy, and this wall
    # self-reboots on its own schedule (it did at 10:56).
    #
    # 🔑 So revert now RESTORES THE PRISTINE BACKUP with -p, which is byte-AND-mode
    #    identical to what the vendor shipped. That is what "revert" should have
    #    meant all along: put back the file, not un-edit it. Surgical removal was
    #    always the weaker guarantee — it can only undo what it knows it changed,
    #    and the mode was changed somewhere else.
    if cam_sh "[ -f '$HOOK.icam.bak' ] && echo yes" | grep -q yes; then
      cam_sh "cp -p '$HOOK.icam.bak' '$HOOK' && sh -n '$HOOK' && echo REVERTED"
      rmode="$(cam_sh "ls -l '$HOOK' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
      bmode="$(cam_sh "ls -l '$HOOK.icam.bak' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
      if [ -n "$rmode" ] && [ "$rmode" = "$bmode" ]; then
        ok "restored pristine content AND mode ($rmode) from the backup"
        case "$rmode" in
          *x*) warn "the pristine hook was ALREADY executable — so the vendor's lines"
               warn "do run on this unit, and reverting restores that. Expected on a"
               warn "unit unlike the wall; worth knowing before the next boot." ;;
        esac
      else
        # cp -p is a flag; this checks the EFFECT. busybox options are not promises.
        need false
        bad "mode NOT restored: hook is '$rmode', backup is '$bmode'. If the hook is"
        bad "executable and the backup was not, the vendor's never-run code is now"
        bad "LIVE at the next boot. Fix with: chmod <backup mode> '$HOOK'"
      fi
    else
      warn "no pristine backup — stripping the block only, and NOT touching the mode"
      warn "(nothing here installed this hook, so nothing here should re-mode it)"
      cam_sh "sed -i '/$BEGIN_MARK/,/$END_MARK/d' '$HOOK' && sh -n '$HOOK' && echo REVERTED"
    fi
    cam_sh "rm -rf '$STORE'"
    # 🔴 VERIFY THE EFFECT. This used to print "✅ block removed, store deleted"
    #    unconditionally — and on the real wall, with /bak read-only, the cp and the
    #    rm both failed "Read-only file system" and it said that anyway. A red mode
    #    warning above a green summary is still a green summary; the last line is the
    #    one people quote.
    rblocks="$(cam_sh "grep -c '$BEGIN_MARK' '$HOOK' 2>/dev/null" | tr -d '\r\n')"
    rstore="$(cam_sh "[ -d '$STORE' ] && echo present" | tr -d '\r\n')"
    if [ "$rblocks" = "0" ] && [ -z "$rstore" ]; then
      ok "VERIFIED: no supervisor block remains, store is gone"
      ok "the running agent is left alone — kill it explicitly if you want it gone"
      ok "now; a revert should not blind JP's button without him asking for that."
    else
      need false
      bad "REVERT DID NOT TAKE. blocks remaining='${rblocks:-?}', store='${rstore:-gone}'."
      bad "The camera is UNCHANGED — which is safe, but it is not reverted. The usual"
      bad "cause is a read-only $BAK_MNT; this run remounts it, so if you are seeing"
      bad "this the remount itself failed. Check the mount and the free space."
    fi
  else
    echo "  ${DRY}sed -i '/BEGIN.../,/END.../d' $HOOK   then  sh -n $HOOK"
    echo "  ${DRY}rm -rf $STORE"
  fi
  exit 0
fi

# ═══════════════════════════════════════════════════════════════════════════
say "5. Stage artefacts to $STORE  (${DRY:-committing})"
# ═══════════════════════════════════════════════════════════════════════════
stage() { # stage <local> <remote-name>
  local l="$1" r="$STORE/$2"
  local lmd5; lmd5="$(md5sum "$l" | awk '{print $1}')"
  if [ "$COMMIT" != 1 ]; then
    echo "  ${DRY}put $(printf '%8s' "$(ls -l "$l" | awk '{print $5}')")B -> $r  (md5 ${lmd5:0:12})"
    return 0
  fi
  cam_put "$l" "$r" || { need false; bad "transfer failed: $r"; return 1; }
  # md5 awk'd on BOTH ends — `cut` is missing on the camera and yields an empty
  # string, and empty == empty PASSES. That check has already been fooled once.
  local rmd5; rmd5="$(cam_sh "md5sum '$r' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
  if [ -n "$rmd5" ] && [ "$rmd5" = "$lmd5" ]; then
    ok "$2 md5 identical on both ends (${lmd5:0:12})"
  else
    need false; bad "$2 md5 MISMATCH: local $lmd5 remote '${rmd5:-<empty>}'"
  fi
}

[ "$COMMIT" = 1 ] && cam_sh "mkdir -p '$STORE' && chmod 700 '$STORE'"
stage "$REPO/$AGENT_SRC" "icam365_mqtt_agent"
for dst in ack_full.wav ack.wav nope.wav; do stage "$REPO/${SRC[$dst]}" "$dst"; done

# Label: plain file, deliberately not inside the 0600 cred file. Not a secret, and
# it must be editable without handling credentials.
if [ "$COMMIT" = 1 ]; then
  cam_sh "printf '%s' '$LABEL' > '$STORE/label'"
  got="$(cam_sh "cat '$STORE/label' 2>/dev/null" | tr -d '\r\n')"
  [ "$got" = "$LABEL" ] && ok "label '$LABEL' -> HA device \"iCam365 $LABEL\" (entity_ids icam365_${LABEL//[^A-Za-z0-9]/_}_*)" \
                        || { need false; bad "label readback '$got' != '$LABEL'"; }
else
  echo "  ${DRY}label '$LABEL' -> HA device \"iCam365 $LABEL\""
fi

if [ "$WRITE_CRED" = 1 ]; then
  if [ "$COMMIT" = 1 ]; then
    # ═══════════════════════════════════════════════════════════════════════════
    # 🔴 THIS USED TO REPORT "credentials written" WITHOUT CHECKING ANYTHING.
    # ═══════════════════════════════════════════════════════════════════════════
    # A bare status line, in this repo, about the one file whose absence makes the
    # boot hook inert — the hook launches only on `[ -f agent ] && [ -f "$CRED" ]`.
    # /bak has ~844 K free and this deploy writes ~31 K into it, so a full or
    # transiently-ro filesystem is not hypothetical. The old code would have printed
    # a green line over a cred that never landed, and the unit would simply never
    # come back from a reboot.
    #
    # 🔴 AND THE STALE-CRED CASE IS WORSE THAN THE MISSING ONE. The
    #    store-can-restore precondition only asks whether mqtt.cred EXISTS. So a
    #    PREVIOUS deploy's cred — a different account — satisfies it. A .230
    #    migration from `homeassistant` to a dedicated login could therefore report
    #    success while this run's write silently failed, leave the old credential in
    #    place, and have the boot hook keep authenticating as HA's own identity. The
    #    migration would be complete everywhere except on the device.
    #
    # 🔑 This is team-lead's negative-control point applied where it actually pays:
    #    "present" is not evidence when a prior run could have put it there. md5
    #    comparison settles provenance WITHOUT deleting first — and deliberately not
    #    by deleting first, because that would destroy a working credential before
    #    proving the replacement landed, which is the rule two commits up.
    #    (If a previous run wrote byte-identical content the md5 matches and we
    #    cannot tell who wrote it — correctly, because then the outcome is the same
    #    either way. Provenance only has to be settled where it changes the answer.)
    cred_body="$(printf 'MQTT_HOST=%s\nMQTT_PORT=%s\nMQTT_USER=%s\nMQTT_PASS=%s' \
      "$MQTT_HOST" "$MQTT_PORT" "$MQTT_USER" "$MQTT_PASS")"
    cred_md5="$(printf '%s\n' "$cred_body" | md5sum | awk '{print $1}')"
    printf '%s\n' "$cred_body" \
      | { if [ -n "$VIA" ]; then ssh -o BatchMode=yes "$VIA" \
             "ssh $(printf '%q ' "${SSH_OPTS[@]}")root@$IP $(printf '%q' "cat > '$STORE/mqtt.cred'; chmod 600 '$STORE/mqtt.cred'")";
          else ssh "${SSH_OPTS[@]}" "root@$IP" "cat > '$STORE/mqtt.cred'; chmod 600 '$STORE/mqtt.cred'"; fi; }
    # md5 of the content, never the content. awk'd on both ends — `cut` is absent
    # here and its empty output would compare equal to an empty remote md5.
    cred_rmd5="$(cam_sh "md5sum '$STORE/mqtt.cred' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
    cred_mode="$(cam_sh "ls -l '$STORE/mqtt.cred' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
    if [ -n "$cred_rmd5" ] && [ "$cred_rmd5" = "$cred_md5" ]; then
      ok "credential VERIFIED on the device by md5 — this run's content is in place"
      case "$cred_mode" in
        -rw-------) ok "mode 0600 (containment is the broker ACL, NOT this mode)" ;;
        '')         need false; bad "cannot read back the mode of $STORE/mqtt.cred" ;;
        *)          need false; bad "mode is '$cred_mode', expected -rw------- ; refusing"
                    bad "to call this done — the file mode is not the control here, but a"
                    bad "wrong one means the write did not go the way we think it did." ;;
      esac
    else
      need false
      bad "CREDENTIAL DID NOT LAND: local md5 $cred_md5, device '${cred_rmd5:-<empty>}'."
      bad "This is fatal for persistence — the boot hook launches only when the cred"
      bad "file is present, so the unit would never come back from a reboot. And if a"
      bad "PREVIOUS deploy's cred is still there, the hook would authenticate as that"
      bad "OLD account while this deploy reported success. Check free space on"
      bad "$BAK_MNT (~844 K total) and the mount state."
    fi
  else
    echo "  ${DRY}write $STORE/mqtt.cred 0600 for user '$MQTT_USER'"
  fi
fi

# 🔴 FATAL HERE, NOT AT THE END. stage() records failures via need() and returns,
#    and the only other gate was the script's final exit code — so a failed transfer
#    used to fall straight through into the hook install and then into --verify-run,
#    which KILLS THE RUNNING AGENT. Recording a failure and then continuing to
#    destroy working state is not error handling; it is the half-apply that made the
#    wall worse than before. Nothing below this line may run on a bad store.
[ "$FAILED" = 0 ] || die "staging FAILED above — stopping before the hook install and
     before anything touches the running agent. The camera is unchanged apart from
     whatever landed in $STORE; the live agent was never signalled."

# ═══════════════════════════════════════════════════════════════════════════
say "6. Install the boot hook — idempotent, backed up, syntax-checked ON the camera"
# ═══════════════════════════════════════════════════════════════════════════
if [ "$SKIP_HOOK" = 1 ]; then
  warn "--no-hook: artefacts staged, boot hook untouched"
elif [ "$COMMIT" != 1 ]; then
  echo "  ${DRY}cp $HOOK $HOOK.icam.bak            (once; never overwritten)"
  echo "  ${DRY}sed -i '/BEGIN/,/END/d' $HOOK      (idempotent: drop any old block)"
  echo "  ${DRY}INSERT $(awk 'END{print NR}' "$FRAG") lines directly after the shebang"
  echo "  ${DRY}sh -n $HOOK                        (🔴 revert on failure)"
  echo "  ${DRY}prove REACHABILITY: nothing executable precedes the block"
else
  # Back up ONCE. Re-backing-up on every run would overwrite the pristine vendor
  # copy with an already-modified one on the second deploy, quietly destroying the
  # only clean rollback — an idempotent operation that is not idempotent in effect.
  cam_sh "[ -f '$HOOK.icam.bak' ] || cp '$HOOK' '$HOOK.icam.bak'"
  ok "pristine backup at $HOOK.icam.bak (kept, never overwritten)"
  # Remove any previous block first: that is what makes re-running safe rather
  # than stacking a second supervisor loop that fights the first for the agent.
  cam_put "$FRAG" "$STORE/.frag.sh"
  # ═══════════════════════════════════════════════════════════════════════════
  # 🔴 INSERT AFTER THE SHEBANG. DO NOT APPEND. THIS COST A FAILED PERSISTENCE.
  # ═══════════════════════════════════════════════════════════════════════════
  # This appended to the END of the vendor hook until 2026-08-12, and the wall's
  # first real reboot proved it dead code: the vendor /bak/custom_pre_init.sh has a
  # top-level `exit 0` before the end, so a real boot exits and returns to start.sh
  # without ever reaching an appended block. Agent gone, /tmp empty, and — the tell —
  # NO WATCHDOG LOG AT ALL, because the supervisor never ran to write one.
  #
  # 🔑 AND --verify-run MASKED IT. ICAM_ONESHOT executes the block directly, so it
  #    proved the block's LOGIC and never that a boot REACHES the block. "The block
  #    works" and "the boot reaches the block" are different claims and only one was
  #    ever tested. That is the reachability-vs-evaluation distinction that bit my
  #    test witness earlier the same night, one level further out: I fixed it inside
  #    the harness and left it standing in the thing the harness was verifying.
  #
  # WHY THE TOP, RATHER THAN "BEFORE THE FIRST TOP-LEVEL exit":
  #   1. "top-level" is a HEURISTIC. An `exit` inside an `if` sits at column 0 too,
  #      and `case` arms, functions and here-docs all defeat a positional guess.
  #      Getting it wrong reintroduces this exact bug SILENTLY — the failure mode is
  #      a dead block, which looks like nothing at all.
  #   2. There may be several early exits, or a conditional one, and only a boot
  #      knows which fires.
  #   3. At the top, reachability is not merely true, it is TRIVIALLY PROVABLE:
  #      nothing can precede line 2. The proof below is then sound rather than
  #      heuristic — a static check with no execution and no guessing.
  #   ⇒ Make the property obvious instead of proving a hard one.
  #
  # SAFE TO START THIS EARLY, BY DESIGN AND NOT BY LUCK:
  #   * the block is backgrounded (`) &`), so it cannot stall boot — start.sh waits
  #     for this script;
  #   * every iteration re-checks `[ -d "$ICAM_BAK" ]`, so a store not yet present
  #     costs one 30 s cycle, not a failure;
  #   * the agent waits for wlan0 with a bounded retry, written precisely because
  #     pre-init runs before the interface exists;
  #   * /bak is necessarily mounted already — THIS FILE LIVES THERE.
  cam_sh "
    H='$HOOK'; F='$STORE/.frag.sh'
    B='$BEGIN_MARK'; E='$END_MARK'
    # Strip any previous block WITHOUT sed -i.
    awk -v b=\"\$B\" -v e=\"\$E\" 'index(\$0,b){s=1} s==0{print} index(\$0,e){s=0}' \
        \"\$H\" > \"\$H.icam.t1\"
    if head -n 1 \"\$H.icam.t1\" | grep -q '^#!'; then
      { head -n 1 \"\$H.icam.t1\"; cat \"\$F\"; sed -n '2,\$p' \"\$H.icam.t1\"; } > \"\$H.icam.t2\"
    else
      { cat \"\$F\"; cat \"\$H.icam.t1\"; } > \"\$H.icam.t2\"
    fi
    # 🔴 TRUNCATE-IN-PLACE, NEVER cp OR sed -i. Both of those REPLACE the file and
    #    hand it a fresh umask mode; `cat x > file` reuses the existing inode and
    #    leaves the mode alone. That is the whole root cause of the wall's dead
    #    hook: the pristine vendor file was 755 and the install handed back 644, so
    #    start.sh could no longer exec it. Preserving the mode by construction beats
    #    restoring it afterwards, because there is then nothing to restore.
    cat \"\$H.icam.t2\" > \"\$H\"
    rm -f \"\$H.icam.t1\" \"\$H.icam.t2\" \"\$F\"
  "
  # 🔴 A boot hook that does not parse is a camera that may not boot, and the
  #    recovery is a ladder and a card. Check on the device, and roll back to the
  #    pristine copy on any doubt.
  if cam_sh "sh -n '$HOOK' && echo SYNTAX_OK" | grep -q SYNTAX_OK; then
    ok "sh -n clean ON THE CAMERA after append"
  else
    bad "sh -n FAILED on the camera — restoring $HOOK.icam.bak"
    cam_sh "cp '$HOOK.icam.bak' '$HOOK'"
    die "hook restored; nothing left installed"
  fi
  n="$(cam_sh "grep -c '$BEGIN_MARK' '$HOOK'" | tr -d '\r\n')"
  [ "$n" = "1" ] && ok "exactly one supervisor block present (idempotent)" \
                 || { need false; bad "$n blocks present — expected 1"; }
  # ═══════════════════════════════════════════════════════════════════════════
  # 🔴 THE MODE MUST MATCH THE PRISTINE VENDOR FILE — AND I HAD THIS BACKWARDS.
  # ═══════════════════════════════════════════════════════════════════════════
  # I claimed [M] "this file has never executed" from our block leaving zero trace
  # after a reboot. That measurement only ever supported "the DEPLOYED 644 file did
  # not run"; I generalised it to the PRE-deploy file and was wrong. The pristine
  # backup is mode 755 — so the vendor file WAS executable and did run at boot until
  # the deploy handed it back at 644.
  #
  # ⇒ The root cause is not a missing bit, it is THE DEPLOY DESTROYING THE MODE
  #   (`sed -i` and `cp` both replace the file and give it a fresh umask mode). Fixed
  #   above by truncate-in-place. So the correct assertion is not "is it executable"
  #   but "is it what the vendor shipped", and chmod 755 was a hardcode that happened
  #   to be right on this one unit for the wrong reason.
  hmode="$(cam_sh "ls -l '$HOOK' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
  bkmode="$(cam_sh "ls -l '$HOOK.icam.bak' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
  if [ -z "$hmode" ]; then
    need false; bad "cannot read back the hook's mode"
  elif [ -n "$bkmode" ] && [ "$hmode" != "$bkmode" ]; then
    # 🔴 REPAIR, because preserving the mode preserves an ALREADY-BROKEN one.
    #    Truncate-in-place stops this install from damaging the mode — but the wall is
    #    already sitting at 644 from a PREVIOUS install, and faithfully preserving
    #    that is faithfully preserving the bug. So when the live mode differs from the
    #    pristine backup's, the backup wins.
    # 🔑 This is NOT "chmod +x". The x bit is only ever restored because THE PRISTINE
    #    FILE HAD IT — we put back what the vendor shipped and invent nothing. That
    #    distinction is the whole difference between a repair and a decision: adding a
    #    bit the vendor never had would switch on never-run vendor code, which is
    #    refused below.
    case "$bkmode" in
      *x*) case "$hmode" in
             *x*) : ;;
             *) warn "restoring the execute bit the PRISTINE file had ($bkmode) — a"
                warn "previous install stripped it, which is why this hook stopped running"
                cam_sh "chmod +x '$HOOK'" ;;
           esac ;;
    esac
    hmode="$(cam_sh "ls -l '$HOOK' 2>/dev/null | awk '{print \$1}'" | tr -d '\r\n')"
    if [ "$hmode" = "$bkmode" ]; then
      ok "mode RESTORED to the pristine vendor mode ($hmode)"
    else
      need false
      bad "MODE STILL WRONG: hook is '$hmode', pristine backup is '$bkmode'. A 755"
      bad "vendor hook handed back as 644 is not exec'able by start.sh and the whole"
      bad "file silently stops running — the wall's 2026-08-12 failure. Check that"
      bad "$BAK_MNT is writable; chmod on a ro mount fails quietly."
    fi
  else
    case "$hmode" in
      *x*) ok "mode preserved from the pristine vendor file ($hmode) — start.sh can exec it" ;;
      *)   need false
           bad "the pristine vendor hook is NOT executable ($hmode), so start.sh cannot"
           bad "exec it and our block will never run — persistence cannot work here."
           bad "REFUSING rather than adding the bit, because making this file executable"
           bad "would ALSO switch on vendor pre-init that has never run on this unit"
           bad "(bind-mount, dropbear — they govern whether SSH survives a reboot), and"
           bad "that is a decision, not a repair. .230 is reported to be in exactly this"
           bad "state. The safe form is chmod +x PLUS a terminator so the vendor tail"
           bad "stays as dead as it is now — ask for it and it is a small change." ;;
    esac
  fi
  prove_reachable || { need false; }
fi

# ═══════════════════════════════════════════════════════════════════════════
say "7. Validate WITHOUT rebooting"
# ═══════════════════════════════════════════════════════════════════════════
# 🔑 The whole point of the hook is a path that only runs at boot — so the only
#    way to test it without a reboot is to RECREATE the post-reboot state: kill the
#    agent, delete the tmpfs artefacts, and run the supervisor's restore body by
#    hand. A reboot to test persistence is not free here: this unit self-reboots on
#    its own schedule already, and a deliberate one during JP's evening takes his
#    button away for the recovery window.
if [ "$VERIFY_RUN" != 1 ]; then
  echo "  not run. It kills and respawns the agent, so JP's button is dead for a few"
  echo "  seconds — that is his voice assistant, so it is opt-in, never automatic."
  echo "  run:  $0 $NAME $IP --verify-run"
else
  # 🔴 THIS STEP PROVES THE BLOCK'S LOGIC. IT DOES NOT PROVE A BOOT REACHES IT.
  #    Those are two claims and until 2026-08-12 this step was quietly asserting the
  #    first while being read as both — which is how a dead block passed a full
  #    verify. ICAM_ONESHOT invokes the restore body directly, so it can never
  #    discover that the vendor script exits before the block. Reachability is
  #    established by prove_reachable() at install time, statically; it is re-run
  #    here so a --verify-run on an EXISTING install audits both halves.
  if [ "$SKIP_HOOK" = 1 ]; then
    warn "--no-hook: reachability not checked (no hook was installed this run)"
  elif prove_reachable; then
    :
  else
    need false
    bad "the restore test below will still pass — it runs the block directly. A pass"
    bad "here would mean 'the block works', NOT 'the boot runs it'. Fix placement."
  fi
  # 🔴 NEVER DESTROY RUNNING STATE YOU HAVE NOT PROVEN YOU CAN RESTORE.
  #    This step deliberately kills a working agent. On 2026-08-12 it did that with
  #    an empty store behind it and left the wall dead. The store is therefore
  #    checked for every artefact the restore needs BEFORE the kill, not after.
  vmiss=""
  for vf in icam365_mqtt_agent ack_full.wav ack.wav nope.wav mqtt.cred; do
    cam_sh "[ -f '$STORE/$vf' ] && echo y" 2>/dev/null | grep -q y || vmiss="$vmiss $vf"
  done
  if [ -n "$vmiss" ]; then
    need false
    bad "REFUSING to kill the agent — the store could not bring it back."
    bad "missing from $STORE:$vmiss"
    bad "The running agent has NOT been signalled and is still up. Fix the store"
    bad "first; a restore test is not worth trading a working camera for."
  else
  ok "store holds all five restore inputs — safe to simulate a reboot"
  warn "simulating a reboot: killing the agent and clearing the tmpfs artefacts"
  # Kill by PID from `ps`, awk'd. NOT pkill/killall (absent), NOT pidof (absent).
  cam_sh "for p in \$(ps 2>/dev/null | grep '[i]cam365_mqtt' | awk '{print \$1}'); do kill \$p 2>/dev/null; done
          rm -f /tmp/icam365_mqtt_agent /tmp/ha-tts/ack.wav /tmp/ha-tts/ack_full.wav /tmp/ha-tts/nope.wav
          sleep 1"
  post="$(cam_sh "ls /tmp/icam365_mqtt_agent /tmp/ha-tts/ack_full.wav 2>/dev/null; ps 2>/dev/null | grep -c '[i]cam365_mqtt'")"
  if printf '%s' "$post" | grep -q 'icam365_mqtt_agent'; then
    need false; bad "could not clear the tmpfs state — aborting before the restore test"
  else
    ok "post-reboot state recreated (binary gone, clips gone, agent stopped)"
    # 🔴 HIGH-WATER MARK BEFORE THE ACTION — because the watchdog log is APPEND-MODE
    #    and everything in it right now belongs to some EARLIER run. Read below.
    #    Counted in LINES with awk, not bytes: `wc` and `tail -c` are both absent on
    #    this firmware, and `which` will cheerfully claim otherwise.
    wd_before="$(cam_sh "awk 'END{print NR}' /tmp/icam365-watchdog.log 2>/dev/null" | tr -d '\r\n')"
    case "$wd_before" in ''|*[!0-9]*) wd_before=0 ;; esac
    # Run the REAL restore body once — the same function the boot loop calls, not a
    # copy of it. No resident supervisor is required and none is left behind.
    # ═══════════════════════════════════════════════════════════════════════
    # 🔴 EXEC THE INSTALLED FILE BY BARE PATH. DO NOT `sh` A COPY.
    # ═══════════════════════════════════════════════════════════════════════
    # This used to `cam_put` the fragment and run `sh /bak/icam365/.verify.sh`,
    # which exercised the block's LOGIC and was structurally incapable of noticing
    # that the installed hook was not executable. That is why it "proved
    # persistence" three times while three real reboots failed three different ways
    # — append-past-exit-0, then reachability, then executability. Invoking through
    # `sh` supplies the interpreter, so the execute bit never matters; the firmware
    # does not supply one.
    #
    # 🔑 So the verify now runs the REAL artifact the way the firmware does: a bare
    #    path, requiring +x, its own shebang, on the actual filesystem (which also
    #    catches a `noexec` mount that chmod cannot fix). ICAM_ONESHOT=1 makes our
    #    block run once instead of looping, and the terminator inside the block
    #    stops execution before a line of vendor code — so this is safe to run on a
    #    live camera, and safe ONLY because of that terminator.
    #
    # 🔑 It also retires the last "verify a copy" in this tool. Every earlier proof
    #    tested something adjacent to the thing that had to work.
    out="$(cam_sh "ICAM_ONESHOT=1 '$HOOK' 2>&1; echo \"__rc=\$?\"")"
    case "$out" in
      *__rc=0*) ok "the installed hook EXECUTED by bare path (+x, shebang, fs exec all real)" ;;
      *) need false
         bad "executing '$HOOK' as a bare path FAILED — this is exactly what the"
         bad "firmware does at boot, so the hook would not run. Check +x and whether"
         bad "$BAK_MNT is mounted noexec." ;;
    esac
    out="$(printf '%s' "$out" | sed 's/__rc=[0-9]*//')"
    [ -n "$out" ] && printf '%s\n' "$out" | sed 's/^/      /'
    miss=""
    for f in /tmp/icam365_mqtt_agent /tmp/ha-tts/ack_full.wav /tmp/ha-tts/ack.wav /tmp/ha-tts/nope.wav; do
      cam_sh "[ -f '$f' ] && echo yes" | grep -q yes || miss="$miss $f"
    done
    [ -z "$miss" ] && ok "all four artefacts restored from $STORE" \
                   || { need false; bad "NOT restored:$miss"; }
    if cam_sh "ps 2>/dev/null | grep -q '[i]cam365_mqtt' && echo UP" | grep -q UP; then
      ok "agent process is running after the simulated reboot"
    else
      need false; bad "agent did NOT start — see /tmp/icam365-agent.log on the camera"
    fi
    # ═══════════════════════════════════════════════════════════════════════
    # 🔴 ONLY THE LINES THIS RUN WROTE. `tail -3` USED TO SIT HERE AND IT LIED.
    # ═══════════════════════════════════════════════════════════════════════
    # The watchdog log is append-mode and lives in tmpfs, so on any unit that has
    # been up a while its last three lines belong to PREVIOUS restarts — and they
    # were printed here as "wd:", i.e. as evidence about the run that just happened.
    #
    # 🔑 SAME ERROR FAMILY, FOUR TIMES IN THIS PROJECT IN ONE NIGHT: an artifact from
    #    a prior run mistaken for this run's. A sibling read `head -n 4` of this same
    #    append-mode log and attributed restart #1's "ack_full.wav missing" to a
    #    current agent. A stale result file (mtime 03:38) was nearly cited as backing
    #    for the 03:57 tap. The HA history API returns an `elapsed` belonging to the
    #    PREVIOUS play. And my own store-freshness test reported a false PASS off a
    #    previous test's leftover mqtt.cred.
    #
    # 🔑 AND IT IS THE SAME SHAPE AS THE DID-NOT-REACH VERDICT one layer over: there,
    #    evidence that never existed was read as a verdict; here, evidence from
    #    another run is. Both are questions about the PROVENANCE of evidence, and
    #    both are answered the same way — establish which run produced the bytes
    #    before letting them mean anything. A high-water mark taken BEFORE the action
    #    is the cheapest form of that, and it also gives the honest third answer:
    #    nothing new was written, which is a finding rather than a blank.
    # ═══════════════════════════════════════════════════════════════════════
    # 🔴 THE VERIFY RUNS IN A RICHER ENVIRONMENT THAN BOOT — SO IT IS AN UPPER
    #    BOUND ON CAPABILITY. IT CAN PASS WHERE A REAL BOOT FAILS.
    # ═══════════════════════════════════════════════════════════════════════
    # team-lead predicted the next failure would live in the one link --verify-run
    # does not replicate: we exec the hook from an ssh session, a real boot reaches it
    # from start.sh:67 with whatever environment pre-init has. The concrete exposure
    # is PATH, and it does not stop at the hook — the agent inherits it:
    #
    #     /bin/httpclt   ABSOLUTE  -> speaker is PATH-independent, safe
    #     gio -g <pin>   BARE NAME -> the BUTTON resolves via PATH
    #     amixer         BARE NAME -> the GAIN resolves via PATH
    #     ps | grep      BARE NAME -> capture-alive AND the supervisor's own guard
    #
    # 🔴 So a thin boot PATH produces a PARTIAL failure, which is the worst shape
    #    available here: the agent starts, connects, publishes retained "online", HA
    #    goes green — and the button never reads while the gain never applies. Every
    #    self-report cheerful, two of three functions dead.
    #
    # This reports WHERE those tools live so the PATH risk is legible before a reboot
    # rather than diagnosed after one. It deliberately does not invent a "boot-like
    # PATH" to test against — guessing the premise is the error this whole day was
    # made of. `which` is not used: it lies here, reporting dangling busybox symlinks
    # as present.
    for t in gio amixer ps grep; do
      loc="$(cam_sh "for d in /bin /sbin /usr/bin /usr/sbin /home/bin /bak/bin; do [ -x \"\$d/$t\" ] && echo \"\$d/$t\"; done" | tr '\r\n' ' ')"
      if [ -n "$loc" ]; then
        printf '      tool: %-7s -> %s\n' "$t" "$loc"
      else
        warn "tool: $t NOT FOUND in the usual dirs — if the boot PATH misses it, the"
        warn "agent starts and looks healthy while the function using it is dead."
      fi
    done
    warn "these resolve via PATH at boot, not via absolute paths. If the next real"
    warn "reboot gives a CONNECTED agent with a DEAD BUTTON, this is the first place"
    warn "to look — not the MQTT path, which will look perfect."
    wd_new="$(cam_sh "awk -v n=$wd_before 'NR>n' /tmp/icam365-watchdog.log 2>/dev/null")"
    if [ -n "$wd_new" ]; then
      printf '%s\n' "$wd_new" | sed 's/^/      wd: /'
    else
      warn "the supervisor wrote NO new watchdog line for this run (had $wd_before"
      warn "line(s) before, same after) — so nothing here reports on what just ran."
    fi
    # 🔴 A RUNNING PROCESS IS NOT A WORKING BUTTON, and this script must not imply
    #    it is. An agent that starts but never authenticates leaves the retained
    #    "online" from its previous session in place and never arms a Last Will, so
    #    the broker, HA and this check would all look healthy over a dead control
    #    plane. The broker leg is confirmed in HA, not from here.
    warn "process ≠ connected. Confirm by EFFECT in HA: the device's entities go"
    warn "available and icam365/$( [ -n "$CAM_MAC" ] && printf '%s' "${CAM_MAC//:/}" || printf '<mac>')/status carries a fresh retained 'online'."
  fi
  fi   # end: store-can-restore precondition
fi

say "Summary"
echo "  unit:        $NAME ($IP)  label '$LABEL'"
echo "  store:       $STORE"
echo "  hook:        ${HOOK:-<undiscovered>}"
echo "  mode:        $([ "$COMMIT" = 1 ] && echo COMMITTED || echo 'DRY RUN — nothing changed')"
echo "  revert:      $0 $NAME $IP --revert --commit"
rm -f "$FRAG"
[ "$FAILED" = 0 ] || exit 1
