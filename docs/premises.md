# Premises — the conditions this repo's claims rest on

**This page exists because prose has no forcing function.**

Code is re-executed, so a stale assumption in code eventually fails a test. **Nothing re-executes a
sentence.** A claim that was true when written stays confident indefinitely, and the usual defences
do not reach it:

* it is **not wrong when written**, so review at write time cannot catch it;
* it **does not change**, so a diff of the prose against itself never fires;
* it carries **no linguistic marker**, so no grep finds it.

> ## 🔑 The sentence didn't change. The referent did.
>
> *"These cameras"* was true when there were two, of one build. **The text is not where the change
> happened** — which is why the only instrument that works is **re-counting the referent.**

**This page is that instrument.** It lists the conditions claims depend on so that *"is it still
true?"* becomes a question someone can actually answer.

> Per the operating rules: *"When a decision rests on a condition, write the condition next to
> it."* **This is that rule applied to a whole repository.**

---

## How to use it

**Re-read this page when any of these happen** — they are the events that move referents:

| trigger | what to re-check |
|---|---|
| A unit is **added, destroyed or repurposed** | P1, P7 — fleet-size and inventory premises |
| A **new platform or firmware build** appears | P4, P11, P13 — scope premises |
| The **network shape** changes (VLAN, DNS, a new service) | P3, P4, P5 |
| An **integration or component** is deployed or removed | P6, P12 |
| Anything is **deleted** on the grounds that it exists elsewhere | ⚠️ **verify the destination first** — see [method.md](method.md) |

⚠️ **A premise marked ✅ is not permanently true.** It is *"true when last checked"*, and the date
is the load-bearing part of the row.

---

## The register

**Status as of 2026-08-07.** ✅ holds · ❌ false, corrected in place · ⚠️ conditional · 🔴 needs action

| # | premise | status | where |
|---|---|---|---|
| **P1** | `icam365-01` is the live production camera | ❌ **FALSE — destroyed 2026-08-06** | fixed in README + `home-assistant.md` |
| **P2** | `:32108` absence is per-boot nondeterminism | ❌ **FALSE — it is cloud reachability** | `driving-the-camera.md`, retracted in place |
| **P3** | The camera VLAN is default-deny to WAN | ✅ true (JP's explicit policy) | — |
| **P4** | ⇒ therefore cameras cannot reach **any** cloud | ❌ **the inference is dead** — a local cloud runs inside the boundary. **P3 is still true; P4 no longer follows from it** | `security.md` |
| **P5** | VLAN isolation + WAN deny are the **whole** control set | ❌ **FALSE** — a trusted, unauthenticated, state-mutating service now runs *inside* the boundary | `security.md` |
| **P6** | The codec misreport is load-bearing because HA's ONVIF integration is in use | ⚠️ **conditional** — the fleet now uses `generic`, so the ONVIF gate is off the critical path. **The warning stays valid for anything added via ONVIF** | `home-assistant.md` |
| **P7** | The fleet is two cameras | ❌ **stale** — five units, three platforms. The old section is marked superseded rather than deleted | README |
| **P8** | Both firmware families are current | ✅ true, and **armed** — the vendor was asked and pushed nothing while four other events arrived on the same channel | `firmware-update.md` |
| **P9** | Binding and serving are separately gated | ❌ withdrawn upstream — ✅ **verified never to have entered this repo** | — |
| **P10** | Per-device DIDs and real MACs stay out of this public repo | ✅ **clean** — re-scrubbed every commit, bare `grep`, never piped to `head` | — |
| **P11** | Different firmware ⇒ different ONVIF `unique_id`, so a mixed-build fleet is safe | 🔴 **`[I]`, n=1 — NOT measured.** Same build ⇒ collides **(measured)**; different build ⇒ **unknown** | `home-assistant.md` |
| **P12** | These cameras have no usable identity | ❌ **FALSE — a reporting defect with a workaround.** The real MAC is readable at `/sys/class/net/wlan0/address`; only ONVIF fails to surface it | `home-assistant.md` |
| **P13** | README § Specifications describes the fleet | ❌ **57.x only** — registered by its own author, not found in review | README |

### 🔑 P11 is the one to look at first

**It was never written down as a claim.** It sat in a table row waiting to be inferred: two rows
carried a measurement and a third carried a *temptation*. A reader would have derived *"mixed-build
fleets are safe"* themselves and never noticed they had inferred it.

> **A true row can license a false conclusion.** Per-row truth-checking passes cleanly, and no grep
> finds it — **because the false claim is not in the text.**

---

## The four ways a premise expires

Every correction on this page is one of these, and **none of the authors was careless — each wrote
a true sentence about the only world that existed at the time.**

| what expired | example |
|---|---|
| **Fleet size** | *"these cameras"* — true of two units of one build |
| **Device state** | *"`/setwifi` just works"* — true in AP mode only |
| **Network topology** | *"WAN deny ⇒ no cloud reachable"* — **the firewall clause is still true** |
| **A unit's existence** | a destroyed camera described in the present tense |

> ⚠️ **"Review the docs more carefully" is not the fix.** Carefulness at write time **cannot see a
> referent that moves afterwards.** Only re-counting can.

---

## Scope is a premise too

The most common expiry here is **scope**, and it is invisible because it is usually *unstated*
rather than wrong:

* **Unscoped and both-platforms look identical to a reader** — and only one of them is knowledge.
  Where a claim genuinely holds on both, say so.
* 🔴 **Never widen a claim to another platform on inference.** The cost is asymmetric: an
  under-scoped claim makes someone re-measure something already known; an **over-scoped** one makes
  them act on a platform it was never tested against.
* ⚠️ **And an over-scoped *prohibition* is worse than an over-scoped instruction** — *"never do X"*
  produces no error, no incident and no contradiction. **The missing capability just looks like the
  design**, and nobody files a bug about a feature they were told not to use.

---

## See also

* [method.md](method.md) — the instrument failures behind most of these corrections
* [home-assistant.md](home-assistant.md) — the fleet architecture and the collision rationale
* [security.md](security.md) — P4 and P5 in full
