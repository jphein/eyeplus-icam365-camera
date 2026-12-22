#!/usr/bin/env python3
"""Pre-commit / pre-push scan for values that must not reach this public repo.

═══════════════════════════════════════════════════════════════════════════════
THIS IS A FLOOR, NOT A CEILING — AND IT IS NOT A SUBSTITUTE FOR READING
═══════════════════════════════════════════════════════════════════════════════

Every finding this script exists to catch was originally found by a person
READING a diff, and two of them were of a form no pattern would have matched:

  * a discredited figure referenced BY NAME rather than by value, so a search
    for the number could never have hit it;
  * a value inherited BY IMPLICATION — a sentence asserting the soundness of a
    quantity whose caveat lived 138 lines away.

So this catches the mechanical cases and frees attention for the rest. A script
that makes people stop reading is a NET LOSS: it converts "nobody checked" into
"the check passed", which is worse, because the second one gets believed.

⚠️ It finds the forms someone thought of. That is exactly the failure mode it is
   guarding against, one level up. Treat a PASS as "no known pattern matched",
   never as "clean".

═══════════════════════════════════════════════════════════════════════════════
WHY THERE ARE NO REAL VALUES IN THIS FILE
═══════════════════════════════════════════════════════════════════════════════

🔴 A secret-scanner that hardcodes the secrets IS the leak. Listing the exact
MAC and addresses it hunts for would publish them in the tools directory of the
very repo the scan protects — the same trap the scan exists to prevent, wearing
a hi-vis jacket.

So identification is STRUCTURAL:
  * shapes (MAC-form tokens, RFC1918 ranges, internal-only TLDs), and
  * optionally, literals loaded AT RUNTIME from a gitignored source
    (`--values-from`, default: the fleet inventory if present).

The pattern rules work with no configuration. The literal rules only activate
when a gitignored inventory is readable, and nothing read that way is ever
written to output in full — findings are redacted to a fingerprint.

🔴 DO NOT CITE A CLEAN SELF-SCAN AS EVIDENCE THAT THIS FILE IS PUBLISHABLE.
   That is the tool certifying itself with its own rules, and it has already been
   wrong: a review found a REAL host octet in a comment here while the self-scan
   reported zero findings, because the device was absent from the inventory. A
   self-clean result is the one piece of evidence a scanner cannot supply about
   itself. Publishability is established by a HUMAN READING THE FILE, plus the
   coverage figure printed on every run.

═══════════════════════════════════════════════════════════════════════════════
USAGE
═══════════════════════════════════════════════════════════════════════════════

    secret-scan.py --staged                 # pre-commit: staged diff
    secret-scan.py --msg-file .git/COMMIT_EDITMSG    # commit-msg hook
    secret-scan.py --range origin/main..HEAD         # pre-push: diffs AND messages
    secret-scan.py --paths a.md b.py                 # ad hoc

🔑 SCAN COMMIT MESSAGES, NOT ONLY DIFFS. A real MAC reached this repo's history
   in a commit MESSAGE while every diff was clean. A message cannot be fixed
   forward — only by rewriting the commit — so catching it before the push
   window closes is the whole game.

Exit 0 = no ERROR findings. Exit 1 = at least one ERROR. WARN never fails the
run on its own (heuristics that would otherwise get the hook disabled).

🔑 THE COUNT AND THE EXIT CODE ARE A DELIBERATE CROSS-CHECK, NOT REDUNDANCY.
   Reporting findings *and* setting an exit code gives the operator a free
   consistency test: "2 errors" with a clean exit cannot both be true, so a
   mismeasured exit code is caught by disagreeing with the printed count.
   This is not hypothetical — a reviewer read the exit status through a shell
   pipe (getting `head`'s status, not this program's) and was corrected by the
   incoherence, not by noticing. Either signal alone would have been believed.
   ⚠️ BE PRECISE ABOUT WHAT KIND OF CROSS-CHECK THIS IS. Both signals are
   computed from the same `errs` list, so they are NOT independently derived and
   this catches NO logic error: if the scan is wrong, both are wrong together.
   What differs is the CHANNEL — the count travels on stdout, the status on the
   process — so it catches TRANSMISSION and OBSERVATION errors: a shell pipe
   returning the pager's status, a CI wrapper swallowing the exit code, a hook
   harness that logs output but ignores rc. That is a narrow guarantee, and
   claiming more of it would be the over-claim this file exists to discourage.

   ⚠️ Do not "tidy" this in either of two ways:
     * dropping a signal — suppressing output because rc suffices, or vice versa;
     * DERIVING one from the other — printing "clean" based on rc, or computing
       rc from the printed text. That reads as removing duplication and silently
       destroys the property: the two would then always agree, including when
       both are wrong, and the operator loses the check with nothing visible
       having changed.
   🔑 Like `(?![0-9])` and `core.quotePath=false`, this is a correctness-bearing
      construct that LOOKS like redundancy — which is why its reason lives here
      at the code rather than in a commit message nobody will read.

Allowlist: put one literal-or-regex per line in `.secret-scan-allow` (gitignored).
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
ALLOW_FILE = REPO / ".secret-scan-allow"
DEFAULT_VALUES = REPO.parent / "realmwatch" / "fleet.yaml"   # gitignored inventory

ERROR, WARN = "ERROR", "WARN"

# ── Structural patterns. No real value appears here, by construction. ─────────

MAC_RE = re.compile(r"\b(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b")
# Stand-ins and obvious dummies that SHOULD be used in docs.
# 🔑 `aa:bb:cc:dd:ee:XX` is THIS REPO'S PUBLISHED stand-in (README spec table),
#    not just the generic dummy. A scanner that errors on its own repo's
#    documented convention gets switched off within a day — and then the real
#    backstop goes with it. ⚠️ Note the failure direction: this class of defect
#    does not make the tool MISS anything, it makes the tool be REMOVED, which is
#    worse and is invisible to every test of the rules.
_MAC_DUMMY = re.compile(
    r"^(?:aa:bb:cc:dd:ee:[0-9a-f]{2}"
    r"|de:ad:be:ef(?::[0-9a-f]{2}){2}"
    r"|12:34:56(?::[0-9a-f]{2}){3})$", re.I)


def MAC_OK(tok: str):
    """True for stand-ins that SHOULD appear in a published doc.

    The all-identical-octet case is done in code, not regex: expressing it as a
    backreference inside a non-capturing group is subtly wrong, and a *silently
    wrong allowlist* is worse than none — it would wave real values through
    while looking stricter than it is.
    """
    t = tok.replace("-", ":").lower()
    octets = t.split(":")
    if len(set(octets)) == 1:          # 00:00:.., ff:ff:.., etc.
        return True
    return bool(_MAC_DUMMY.match(t))

RFC1918_RE = re.compile(
    r"\b(?:10(?:\.\d{1,3}){3}"
    r"|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2}"
    r"|192\.168(?:\.\d{1,3}){2})\b")
# Documentation / example space is fine to publish (RFC 5737 / RFC 3849), plus
# THIS REPO'S published stand-in range.
# ⚠️ CONDITION, recorded beside the decision because it is the thing that could
#    change: 192.168.x is safe to treat as a stand-in HERE ONLY BECAUSE this
#    deployment's real addressing is 10.x (verified against the inventory: real
#    prefixes are 10.0 and 10.37, no real 192.168 anywhere). If this repo ever
#    documents a real 192.168 host, THIS LINE BECOMES A HOLE.
IP_OK = re.compile(r"^(?:192\.0\.2\.|198\.51\.100\.|203\.0\.113\.|192\.168\.|0\.0\.0\.0$)")

INTERNAL_HOST_RE = re.compile(r"\b[a-z0-9][a-z0-9-]*\.(?:lan|local|internal|corp|home)\b", re.I)
# Vendor-documented DEFAULT names. These ship in every install of the product and
# reveal nothing about this deployment — whose real hosts are elsewhere entirely.
GENERIC_HOSTS = {"homeassistant.local", "raspberrypi.local", "localhost.local",
                 "openwrt.lan", "router.lan", "gateway.lan"}
# ⚠️ The host must LOOK like a host. An earlier version accepted any non-space
#    run, so it flagged `http://…:8123` — a URL somebody had ALREADY redacted.
#    Flagging a redaction as a leak is the purest form of the noise problem.
HA_URL_RE = re.compile(r"\bhttps?://[A-Za-z0-9][A-Za-z0-9.\-]*:8123\b", re.I)

# Device-name + host-octet, e.g. `thing_<octet>`. This is the vector an IP
# pattern cannot see: the address survives inside an identifier after the
# address itself has been scrubbed.
# ⚠️ The trailing `(?![0-9])` rather than `\b` is load-bearing, and it was a real
# bug caught only by testing against a REALISTIC fixture. `\b` does not match
# between "207" and "_", so `widget_207_speaker` — an octet in the MIDDLE of an
# identifier, which is the exact form that actually leaked here — sailed straight
# through while a trailing `gadget_42` was caught.
# 🔑 The rule written to catch "the check was aimed at the form I anticipated"
#    was itself aimed at the form its author anticipated.
# 🔴 AND the comment above once used the REAL octet as its example while the
#    comment five lines below used a fictional one — sanitised the example being
#    thought about, not its neighbour. Caught by a human reading, never by a scan.
#    Examples in this file are placeholders or assembled; never a live value.
OCTET_ID_RE = re.compile(r"\b([a-z][a-z0-9]{1,})[_-](\d{1,3})(?![0-9])", re.I)

# Bare dotted octets used as device nicknames — ".223 is unreachable". This form
# survives an address scrub completely: the prefix goes, the host number stays,
# and it is how a corpus ends up with dozens of them while LOOKING scrubbed.
#
# 🔴 INVENTORY-ONLY, and that is not a fallback — it is the only workable design
#    HERE. In this repo `.264`, `.265` and `.711` are H.264, H.265 and G.711:
#    codec names structurally identical to host octets. A shape-based rule would
#    fire on every codec reference and be switched off within a day. Only the
#    inventory separates a camera from a codec, so with no inventory this rule is
#    silent BY DESIGN — and the coverage line on every run says when that is.
BARE_OCTET_RE = re.compile(r"(?<![0-9a-zA-Z.])\.(\d{1,3})\b")
OCTET_ID_SKIP = re.compile(
    # ⚠️ Prose words, not device names. A hyphenated word followed by a port,
    #    status code or figure number is not a host octet, and these fire
    #    constantly in documentation — which is how a WARN stream becomes
    #    background noise and then an ignored tool.
    r"^(?:sha|md|utf|base|rfc|iso|ipv|len|max|min|num|col|row|fig|step|part|"
    r"page|line|item|test|case|opus|gpt|llama|win|port|http|vs|err|code|"
    r"status|note|ref|sec|pin|gpio|rev|ver|x|v|"
    # Articles and prepositions: heading slugs turn "The 6.0 s point" into
    # "the-60" once the period is stripped, so any numbered heading generates a
    # steady WARN stream. Left unfixed, a rising count stops reading as signal.
    r"the|a|an|of|in|at|to|on|by|for|and|or)$", re.I)

# A PEM label table inside a binary is NOT a key. A real key has a base64 body
# on the following line. This distinction was a live false positive.
PEM_RE = re.compile(r"-----BEGIN (?:[A-Z ]+ )?PRIVATE KEY-----\s*\n[A-Za-z0-9+/=]{40,}")

ARTIFACT_RE = re.compile(
    r"(?:^|/)(?:authorized_keys\S*|id_(?:rsa|ed25519|ecdsa)\S*|\S+\.(?:bin|sqfs|key|pem|p12|pfx)"
    r"|\S*\.strings\.txt|VOICE\.tgz)$", re.I)


def load_lines(path: pathlib.Path) -> list[str]:
    try:
        return [l.strip() for l in path.read_text(errors="replace").splitlines()
                if l.strip() and not l.startswith("#")]
    except OSError:
        return []


def load_runtime_literals(path: pathlib.Path) -> list[str]:
    """Real values, read at runtime from a GITIGNORED inventory. Never printed."""
    out: set[str] = set()
    try:
        text = path.read_text(errors="replace")
    except OSError:
        return []
    for m in MAC_RE.finditer(text):
        if not MAC_OK(m.group(0)):
            out.add(m.group(0).lower())
    for m in RFC1918_RE.finditer(text):
        if not IP_OK.match(m.group(0)):
            out.add(m.group(0))
    return sorted(out)


def fingerprint(s: str) -> str:
    """Redact a hit so the scanner's OUTPUT never becomes the leak either."""
    if len(s) <= 4:
        return "*" * len(s)
    return f"{s[:2]}…{s[-2:]} ({len(s)} chars)"


def scan_text(text: str, where: str, allow: list[str],
              literals: list[str]) -> list[tuple[str, str, str]]:
    hits: list[tuple[str, str, str]] = []

    def add(sev, what, detail):
        # 🔴 Literal by default. This was `re.search(a, detail)`, unanchored, so an
        # allowlisted stand-in silently allowed a FAMILY: "1.2.3.4" also permitted
        # "1.2.3.45" (unanchored) and "1x2y3z4" (dot = wildcard). An allowlist that
        # fails permissive is the one direction an allowlist must never fail.
        for a in allow:
            if a.startswith("re:"):
                try:
                    if re.fullmatch(a[3:], detail):
                        return
                except re.error as exc:
                    # The user wrote this line and can fix it — but only if told
                    # which one. Same class as the missing/unreadable path cases;
                    # third time this file has needed the same treatment.
                    hits.append((ERROR, ".secret-scan-allow",
                                 f"invalid regex {a[3:]!r}: {exc.msg}"))
            elif a == detail:
                return
        # ⚠️ Pattern hits print `detail` IN FULL; inventory hits are fingerprinted.
        # That asymmetry is deliberate. A pattern hit is content you are already
        # committing, so redacting it would make the tool unusable — "something
        # MAC-shaped, somewhere" is not actionable. An inventory hit may be a real
        # value the reader has never seen, so it is redacted.
        # 🔑 Written down because an ABSENT rationale is what let a real value be
        #    assembled into this file once already: a future editor "making these
        #    consistent" would either break usability or recreate that leak.
        hits.append((sev, where, f"{what}: {detail}"))

    for m in MAC_RE.finditer(text):
        if not MAC_OK(m.group(0)):
            add(ERROR, "MAC-shaped token", m.group(0))
    for m in RFC1918_RE.finditer(text):
        if IP_OK.match(m.group(0)):
            continue
        # A CIDR block (10.0.0.0/8) names an entire private RANGE — it is a
        # concept, not a host, and it appears legitimately in firewall rules and
        # packet filters. Flagging it is the noise that gets a hook disabled.
        if text[m.end():m.end() + 2].startswith("/") and text[m.end() + 1:m.end() + 2].isdigit():
            continue
        add(ERROR, "RFC1918 address", m.group(0))
    for m in INTERNAL_HOST_RE.finditer(text):
        if m.group(0).lower() in GENERIC_HOSTS:
            continue
        add(ERROR, "internal hostname", m.group(0))
    for m in HA_URL_RE.finditer(text):
        host = m.group(0).split("//", 1)[1].rsplit(":", 1)[0].lower()
        if host in GENERIC_HOSTS:
            continue                       # vendor default, same as above
        add(ERROR, "internal service URL", m.group(0))
    if PEM_RE.search(text):
        add(ERROR, "private key block", "PEM header followed by base64 body")
    for lit in literals:
        if lit.lower() in text.lower():
            add(ERROR, "known real value (from gitignored inventory)", fingerprint(lit))
    # ── Octet-in-identifier ──────────────────────────────────────────────────
    # 🔑 Precision here decides whether this script survives. A rule that fires
    # on every `thing-01` trains people to ignore it, and an ignored check is
    # indistinguishable from an absent one — except that it looks like coverage.
    #
    # So: when the gitignored inventory is readable, flag ONLY identifiers whose
    # trailing number is genuinely a host octet in use. That turns a heuristic
    # into a fact and drops the false-positive rate to zero. Without the
    # inventory, fall back to a weaker shape rule and SAY SO, rather than
    # silently degrading to guesswork.
    real_octets = {ip.rsplit(".", 1)[-1] for ip in literals if "." in ip}
    for m in BARE_OCTET_RE.finditer(text):
        if m.group(1) in real_octets and len(m.group(1)) >= 2:
            add(WARN, "bare octet — a device nickname survives an address scrub",
                m.group(0))
    for m in OCTET_ID_RE.finditer(text):
        name, digits = m.group(1), m.group(2)
        if OCTET_ID_SKIP.match(name) or len(digits) < 2:
            continue
        if digits.startswith("0"):
            continue                      # padded => sequence number, not an octet
        if digits in real_octets:
            add(ERROR, "identifier embeds a REAL host octet", m.group(0))
        else:
            # 🔴 NOT an elif. A PARTIAL inventory used to disable this branch
            # entirely, so devices missing from it produced SILENCE that read as
            # a pass — strictly worse than having no inventory at all, because
            # the run was no longer labelled as degraded. An inactive check looks
            # exactly like a check that passed.
            add(WARN, "identifier may embed a host octet (not in inventory)",
                m.group(0))
    return hits


# ⚠️ The left side is "/dev/null" for an ADDED file and "a/<path>" for a modified
# one, so anchoring on "a/" matches only modifications — and an ADDED binary is
# the case that matters. The first version of this regex did exactly that.
# 🔑 The pattern written to fix "the check was aimed at the anticipated form" was,
#    for the third time in this file, aimed at the form its author anticipated.
BINARY_RE = re.compile(r"^Binary files (?:/dev/null|a/.+?) and b/(.+?) differ$", re.M)


def binary_paths(diff: str) -> list[str]:
    """Paths whose content a diff does NOT contain.

    🔴 `git diff` renders a binary change as one line — "Binary files … differ" —
    with no content, and `added_lines()` keeps only `+` lines, so **nothing from
    a binary ever reaches a rule.** The asymmetry was the finding: `--paths`
    reads files and catches such content, while `--staged` and `--range` go
    through diffs and do not — i.e. the tool was blind precisely on the two paths
    that get wired in as gates, and sharp on the one used by hand.
    """
    return sorted({m.group(1) for m in BINARY_RE.finditer(diff)})


def added_lines(diff: str) -> str:
    return "\n".join(l[1:] for l in diff.splitlines()
                     if l.startswith("+") and not l.startswith("+++"))


GIT_FAILURES: list[str] = []


def git(*args: str) -> str:
    """Run git. 🔴 A FAILURE MUST NOT LOOK LIKE AN EMPTY RESULT.

    This used to return `.stdout` and discard the return code, so a bad ref, a
    detached HEAD or a typo'd range produced "" -> nothing scanned -> a clean
    report with exit 0. A gate that fails open is worse than no gate: it
    manufactures the belief that something was checked.
    """
    # errors="replace": `git show <sha>:<binary>` returns undecodable bytes, and
    # a scanner that CRASHES on a binary is just a louder version of the bug it
    # was fixing — the content still goes unscanned.
    # 🔴 core.quotePath=false: git QUOTES non-ASCII paths and wraps them as
    #    "b/caf\303\251.dat", which the binary-marker regex does not match — so
    #    the gap closed for ASCII binaries reopened for every other alphabet.
    #    Forcing raw paths fixes it without touching the pattern.
    # 🔑 FOURTH instance in this file of a pattern aimed at the anticipated form,
    #    and the SECOND one inside a fix for that very class.
    r = subprocess.run(["git", "-c", "core.quotePath=false", *args],
                       cwd=REPO, capture_output=True,
                       text=True, errors="replace")
    if r.returncode != 0:
        GIT_FAILURES.append(f"git {' '.join(args)}: {r.stderr.strip().splitlines()[0] if r.stderr.strip() else 'failed'}")
    return r.stdout


def selftest() -> int:
    """Verify every rule fires — and every stand-in does NOT — before trusting a run.

    🔴 WHY THIS EXISTS. The octet rule shipped with a bug that made it miss the
    exact leak shape it was written for (`\\b` does not match between a digit and
    `_`). A comment saying "don't simplify this" is *articulation*; this function
    is the *control*. Anyone who edits a pattern finds out here instead of in a
    published repo.

    ⚠️ FIXTURES MUST BE BOTH FICTIONAL AND ASSEMBLED — and in that order of
    importance.

      * FICTIONAL, because 🔴 **assembly hides a value from the scan; it does not
        make the value safe.** It is still in the file, and every reader can see
        it. Assembly only stops the tool flagging its own test data.
      * ASSEMBLED, because a rule that fires on this very file trains people to
        ignore the tool, and an ignored check looks exactly like coverage.

    🔴 THIS COMMENT USED TO SAY assembly existed to protect "the self-scan proof
    of publishability" — a rationale the header retires 220 lines above, and the
    stale version actively INVITED a bug. Under it, assembling a REAL hostname
    feels like it serves the goal: the proof is preserved, the scan stays green.
    Under the correct rationale it is obviously pointless. A real host DID get
    assembled here, and the wrong reason is the most plausible mechanism for it.
    Fixing the reason is what stops it recurring; fixing only the value does not.
    """
    mac_bad = ":".join(["3c", "5a", "b4", "11", "22", "33"])
    mac_ok = ":".join(["aa", "bb", "cc", "dd", "ee", "ff"])
    # ⚠️ NOT 192.168.x — that became a documented stand-in for this repo, and
    #    a fixture inside the allowlisted range tests nothing. The selftest
    #    caught this the moment the whitelist landed, which is what it is for.
    ip_bad = ".".join(["172", "20", "4", "7"])
    ip_doc = ".".join(["192", "0", "2", "15"])
    host = "nosuchhost" + "." + "lan"     # fictional AND assembled
    pem_label = "-----BEGIN RSA PRIVATE KEY-----\n-----END RSA PRIVATE KEY-----"  # gitleaks:allow (selftest fixture: a label pair, no key body)
    pem_real = "-----BEGIN PRIVATE KEY-----\n" + "A" * 60 + "\n"
    ip_real = ".".join(["10", "9", "9", "207"])   # assembled, never a literal
    url_int = "http://" + "h" + ":" + "8123" + "/x"

    cases = [
        # (name, text, literals, expect_error)
        ("MAC-shaped fires",            mac_bad,   [], True),
        ("stand-in MAC passes",         mac_ok,    [], False),
        ("all-identical MAC passes",    "00:00:00:00:00:00", [], False),
        ("RFC1918 fires",               ip_bad,    [], True),
        ("doc-space IP passes",         ip_doc,    [], False),
        ("internal TLD fires",          host,      [], True),
        ("service URL fires",           url_int,   [], True),
        ("PEM label table passes",      pem_label, [], False),
        ("PEM with body fires",         pem_real,  [], True),
        ("sequence id passes",          "widget-01", [ip_real], False),
        # 🔑 the regression that matters: octet MID-identifier, not trailing
        ("mid-identifier octet fires",  "media_player.widget_207_speaker",
                                        [ip_real], True),
        ("trailing octet fires",        "gadget_207", [ip_real], True),
        ("unrelated number passes",     "thing_150", [ip_real], False),
    ]
    # Regressions for every defect the independent review found. Each fix without
    # a test is a fix that silently un-fixes itself on the next edit.
    cases += [
        # F2: a PARTIAL inventory must WARN, never go silent
        ("partial inventory warns",     "gadget_150", [ip_real], False, True),
        # F5: short device prefixes (cam-, ha_, pi-) must still be seen
        ("short prefix caught",         "cam-207",    [ip_real], True,  False),
        ("two-char prefix caught",      "ha_207",     [ip_real], True,  False),
    ]
    failed = 0
    for case in cases:
        name, text, lits, want = case[0], case[1], case[2], case[3]
        want_warn = case[4] if len(case) > 4 else None
        hits = scan_text(text, "selftest", [], lits)
        got = any(h[0] == ERROR for h in hits)
        ok = got == want
        if want_warn is not None:
            ok = ok and (any(h[0] == WARN for h in hits) == want_warn)
        failed += not ok
        print(f"  {'ok  ' if ok else 'FAIL'}  {name}"
              f"{'' if ok else f'  (expected error={want}, got {got})'}")
    # 🔑 FIXTURES MUST BE FICTIONAL — as a CHECK, not a comment.
    # A real hostname was once assembled here and no mechanism caught it: the
    # self-scan cannot see assembled values (that is the point of assembling
    # them), so the only guard was someone remembering. This makes it mechanical.
    # Only VALUE-shaped fixtures are checked (they contain a "." or ":").
    # Bare name fragments like "widget" or "thing" are not values, and matching
    # them against prose in the inventory produced a false positive — which would
    # have trained someone to add an exception list and blunt the real check.
    fixtures = [f for f in (mac_bad, mac_ok, ip_bad, ip_doc, host, ip_real)
                if "." in f or ":" in f]
    inv_path = pathlib.Path(DEFAULT_VALUES)
    if inv_path.exists():
        inv = inv_path.read_text(errors="replace").lower()
        real = [f for f in fixtures if len(f) > 3 and f.lower() in inv]
        ok = not real
        failed += not ok
        # 🔴 REDACTED. This printed the real values in full — the control written
        # to keep real values OUT of the file emitted a real hostname into a
        # teammate message on its very first firing. fingerprint() exists nine
        # lines above for exactly this and was used at only one of its two call
        # sites: a principle applied in older code and not carried into newer.
        print(f"  {'ok  ' if ok else 'FAIL'}  fixtures are fictional"
              f"{'' if ok else '  (in the real inventory: ' + ', '.join(fingerprint(r) for r in real) + ')'}")
    else:
        print("  skip  fixtures are fictional (no inventory to check against)")

    # F4: an allowlisted stand-in must NOT permit a longer neighbour.
    # ⚠️ The fixture must be an address the scanner actually FLAGS, or the test
    # passes vacuously. A first version used a non-RFC1918 address: nothing was
    # detected, so nothing was suppressed, and the test "failed" for a reason that
    # had nothing to do with the allowlist. Check WHY a test fails before touching
    # the code it accuses.
    allowed = ".".join(["172", "20", "1", "21"])
    near = allowed + "9"                      # a DIFFERENT address, same prefix
    suppressed = not any(near in h[2] for h in scan_text(f"ip {near}", "t", [allowed], []))
    ok = not suppressed
    failed += not ok
    print(f"  {'ok  ' if ok else 'FAIL'}  allowlist is literal, does not allow a family")
    total = len(cases) + 2
    print(f"selftest: {total - failed}/{total} passed")
    return 1 if failed else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--selftest", action="store_true",
                    help="verify every rule fires and every stand-in does not")
    ap.add_argument("--staged", action="store_true")
    ap.add_argument("--range")
    ap.add_argument("--msg-file")
    ap.add_argument("--paths", nargs="*")
    ap.add_argument("--values-from", default=str(DEFAULT_VALUES))
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()

    if a.selftest:
        return selftest()

    allow = load_lines(ALLOW_FILE)
    vpath = pathlib.Path(a.values_from)
    literals = load_runtime_literals(vpath)
    hits: list[tuple[str, str, str]] = []
    files: list[str] = []
    targets: list[str] = []          # what was ACTUALLY examined

    if a.staged:
        raw = git("diff", "--cached")
        d = added_lines(raw)
        targets.append(f"staged diff ({len(d)} B)")
        hits += scan_text(d, "staged diff", allow, literals)
        for bp in binary_paths(raw):
            blob = git("show", f":{bp}")
            targets.append(f"{bp} (binary blob)")
            if blob:
                hits += scan_text(blob, f"binary {bp}", allow, literals)
            else:
                hits.append((WARN, bp, "binary content could not be read — NOT scanned"))
        files += git("diff", "--cached", "--name-only").split()
    if a.msg_file:
        p = pathlib.Path(a.msg_file)
        if p.exists():
            t = p.read_text(errors="replace")
            targets.append(f"{p.name} ({len(t)} B)")
            hits += scan_text(t, f"message {p.name}", allow, literals)
        else:
            hits.append((ERROR, a.msg_file, "message file does not exist — nothing scanned"))
    if a.range:
        # 🔴 PER-COMMIT, not cumulative. `git diff BASE..HEAD` shows the NET change,
        # so a value added in one commit and removed in the next is invisible —
        # which is precisely the fix-forward scenario this repo's hardest rule
        # exists for ("a leak must be amended out, not fixed forward"). Scanning
        # only the net diff was blind to the exact case the rule was written after.
        for sha in git("rev-list", a.range).split():
            d = git("diff", f"{sha}~1..{sha}") or git("show", "--format=", sha)
            targets.append(f"{sha[:7]}")
            hits += scan_text(added_lines(d), f"diff {sha[:7]}", allow, literals)
            for bp in binary_paths(d):
                blob = git("show", f"{sha}:{bp}")
                targets.append(f"{bp}@{sha[:7]} (binary blob)")
                if blob:
                    hits += scan_text(blob, f"binary {bp}@{sha[:7]}", allow, literals)
                else:
                    hits.append((WARN, bp, "binary content could not be read — NOT scanned"))
            hits += scan_text(git("log", "-1", "--format=%s%n%b", sha),
                              f"message {sha[:7]}", allow, literals)
        files += git("diff", a.range, "--name-only").split()
    if a.paths:
        for f in a.paths:
            fp = pathlib.Path(f)
            if fp.exists():
                try:
                    t = fp.read_text(errors="replace")
                except OSError as exc:
                    # A missing path is already a clean ERROR; an unreadable one
                    # used to raise a traceback. Same class of input, so it gets
                    # the same treatment — in a hook a stack trace is a worse
                    # answer than a reason, even when it does fail closed.
                    hits.append((ERROR, f, f"unreadable — nothing scanned ({exc.strerror})"))
                    continue
                targets.append(f"{fp.name} ({len(t)} B)")
                hits += scan_text(t, f, allow, literals)
            else:
                hits.append((ERROR, f, "path does not exist — nothing scanned"))
        files += a.paths

    for f in files:
        if ARTIFACT_RE.search(f):
            hits.append((ERROR, f, "artifact class: firmware/key/access-config must not be committed"))

    for g in GIT_FAILURES:
        hits.append((ERROR, "git", g))
    if not targets:
        hits.append((ERROR, "scan coverage",
                     "NOTHING WAS SCANNED — a scan of nothing is not a pass"))
    seen=set(); hits=[h for h in hits if not (h in seen or seen.add(h))]
    errs = [h for h in hits if h[0] == ERROR]
    warns = [h for h in hits if h[0] == WARN]

    if not a.quiet or hits:
        octs = len({l.rsplit(".", 1)[-1] for l in literals if "." in l})
        cov = (f"  [inventory: {len(literals)} values, {octs} host octets]" if literals
               else "  [no runtime inventory — pattern rules only]")
        scanned = f"  scanned: {len(targets)} target(s)" if targets else "  scanned: NOTHING"
        print(f"secret-scan: {len(errs)} error(s), {len(warns)} warning(s){cov}{scanned}")
        for sev, where, what in errs + warns:
            print(f"  {sev:5} {where}: {what}")
    if errs:
        print("\n🔴 Commit blocked. If a hit is a legitimate stand-in, add it to "
              ".secret-scan-allow (gitignored).")
        print("⚠️  A PASS means no known pattern matched — it does not mean clean. Read the diff.")
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
