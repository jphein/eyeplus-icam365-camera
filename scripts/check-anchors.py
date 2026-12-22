#!/usr/bin/env python3
"""Resolve every in-page and cross-page Markdown anchor under docs/ and README.md.

WHY THIS EXISTS
---------------
A dead anchor is a SILENT failure. GitHub scrolls to the top of the page, which is
indistinguishable from a page that simply starts at the top. No error, no log line,
nothing for a reader to notice -- the same shape as this repo's other signature
hazards. Four separate anchor defects were found here by RUNNING something; not one
was ever found by re-reading the link.

THE FLOOR -- read before trusting this file
------------------------------------------
This checker replaces two ad-hoc one-offs that BOTH had the same class of bug. One of
them reported "17 of 17 anchors broken" against a file that was entirely clean. The
result was implausible, which is the only reason it was not filed as 17 defects with
the real ones hiding among them.

Ground truth for slug(): `POST https://api.github.com/markdown/raw` -- the renderer
that actually serves this repo -- on GENERIC payloads, never repo content. Both bugs
below were found that way, by measuring the renderer rather than re-reading the regex:

  1. A stripped leading emoji leaves a SPACE, and GitHub does NOT strip it.
     `### OK Plain heading` (emoji-led)  ->  `-plain-heading`, with a LEADING hyphen.
     Both one-offs called .strip() and lost it.

  2. U+FE0F (VARIATION SELECTOR, the emoji-presentation one) SURVIVES.
     A warning-sign emoji is TWO codepoints: U+26A0 + U+FE0F. GitHub removes the
     symbol and KEEPS the selector, so the real anchor begins with an invisible,
     zero-width character. Both one-offs dropped it (Python's \\w excludes it -- it is
     category Mn).
     This bug never fired in one of them PURELY because every heading it happened to
     check began with an emoji that carries no variation selector. An unverified
     checker that has been right so far is indistinguishable from a correct one.

     A load-bearing character that is invisible in every editor, diff and code review
     CANNOT be caught by reading. Rendering is the only check that sees it.

Run `--selftest` first: its cases are the API-verified expectations above. If the
selftest fails, this tool's output means nothing -- the checker is code too.
"""
import re
import sys
import pathlib
import unicodedata

# github-slugger: strip Unicode punctuation (P*) and symbols (S*), EXCEPT these two.
_KEEP = {"-", "_"}


def slug(text: str) -> str:
    """Reproduce GitHub's heading-anchor slug. See THE FLOOR in the module docstring."""
    s = text.strip().lower()
    s = "".join(
        c for c in s
        if c in _KEEP or not unicodedata.category(c).startswith(("P", "S"))
    )
    # NB: no .strip() here. The space a removed emoji leaves behind becomes a hyphen.
    return re.sub(r"\s", "-", s)


HEADING_RE = re.compile(r"^[ \t]*(?:>[ \t]*)*(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$", re.M)
LINK_RE = re.compile(r"\]\(([^)\s]*)#([^)\s]+)\)")
FENCE_RE = re.compile(r"^[ \t]*(?:>[ \t]*)*(?:```|~~~)")


def _strip_fences(text: str) -> str:
    """Blank out fenced code blocks so `# comment` lines are not read as headings."""
    out, in_fence = [], False
    for line in text.split("\n"):
        if FENCE_RE.match(line):
            in_fence = not in_fence
            out.append("")
        else:
            out.append("" if in_fence else line)
    return "\n".join(out)


def anchors_of(text: str) -> set:
    """Every anchor a file offers, including headings nested in blockquotes.

    GitHub DOES emit an id for a heading inside a blockquote -- verified against the
    renderer. Duplicate headings are de-duplicated with -1, -2, ... suffixes.
    """
    seen, out = {}, set()
    for _, raw in HEADING_RE.findall(_strip_fences(text)):
        base = slug(raw)
        n = seen.get(base, 0)
        seen[base] = n + 1
        out.add(base if n == 0 else f"{base}-{n}")
    return out


def selftest() -> int:
    """Cases below are the empirically verified renderer output. Do not 'simplify'."""
    warn = "⚠️"   # warning sign + U+FE0F variation selector
    vs16 = "️"
    cases = [
        ("✅ Plain heading here", "-plain-heading-here"),          # leading hyphen kept
        (f"{warn} Warning style heading", f"{vs16}-warning-style-heading"),  # VS16 survives
        ("Requirement 3 shown from both directions",
         "requirement-3-shown-from-both-directions"),                  # no emoji, no hyphen
        ("✅ The fit, re-derived — and requirement 3 is now MET",
         "-the-fit-re-derived--and-requirement-3-is-now-met"),         # em-dash -> --, hyphen kept
        (f"{warn} A `200` does not mean it worked",
         f"{vs16}-a-200-does-not-mean-it-worked"),                     # backticks dropped
        ("\U0001f4a1 The hypothesis as it stood: **the tail may BE the overlap**",
         "-the-hypothesis-as-it-stood-the-tail-may-be-the-overlap"),   # colon + ** dropped
    ]
    bad = 0
    for text, want in cases:
        got = slug(text)
        if got != want:
            bad += 1
            print(f"  FAIL {text!r}\n       want {want!r}\n       got  {got!r}")
    # A heading inside a blockquote must still produce an anchor.
    if "-blockquoted" not in anchors_of("> ### ✅ Blockquoted"):
        bad += 1
        print("  FAIL blockquoted heading produced no anchor")
    # A '#' inside a fenced block must NOT produce an anchor.
    if anchors_of("```\n# not a heading\n```"):
        bad += 1
        print("  FAIL fenced '#' was read as a heading")
    print(f"selftest: {len(cases) + 2 - bad}/{len(cases) + 2} passed")
    return 1 if bad else 0


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    if "--selftest" in sys.argv:
        return selftest()
    if selftest():
        print("ABORT: selftest failed -- this tool's output would be meaningless.")
        return 2

    files = sorted(root.glob("docs/*.md")) + [root / "README.md"]
    files = [f for f in files if f.exists()]
    table = {f.name: anchors_of(f.read_text(encoding="utf-8")) for f in files}

    dead = 0
    for f in files:
        text = f.read_text(encoding="utf-8")
        for lineno, line in enumerate(text.split("\n"), 1):
            for path, anchor in LINK_RE.findall(line):
                if path and not path.endswith(".md"):
                    continue                       # external URL with a fragment
                target = pathlib.Path(path).name if path else f.name
                if target not in table:
                    continue                       # outside the checked set
                if anchor not in table[target]:
                    dead += 1
                    where = "" if not path else f" -> {target}"
                    print(f"DEAD  {f.name}:{lineno}  #{anchor}{where}")
                    for name, anchors in table.items():
                        if name != target and anchor in anchors:
                            print(f"      lives in {name} (cross-file link written as bare)")
                    if "️" + anchor in table[target]:
                        print("      target exists -- link is missing the invisible U+FE0F")

    total = sum(len(LINK_RE.findall(f.read_text(encoding="utf-8"))) for f in files)
    print(f"{total} anchors checked across {len(files)} files, {dead} dead")
    return 1 if dead else 0


if __name__ == "__main__":
    sys.exit(main())
