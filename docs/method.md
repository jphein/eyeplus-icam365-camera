# Method hazards — checks that pass while measuring the wrong thing

This page is not about these cameras. It is about the ways the *investigation* went wrong, which
turned out to be more transferable than anything device-specific here.

The through-line of this project is stated in the [README](../README.md): **a `200` means
"request parsed", not "request honoured".** The same distrust has to be pointed at your own
instruments, because every failure below was a check that **reported success while measuring
something other than what it appeared to measure.**

> ## 🔴 The one to read first, because it is the only one that leaves no trace
>
> **A stranded *retraction* leaves the reader with an error. A stranded *hazard warning* leaves them
> with nothing where a warning should be — and nothing is not obviously wrong.** They do not sense
> the absence; **they simply are not warned.**
>
> ⚠️ **And removal is the only edit whose damage is invisible in the result.** It happens while
> *tidying* — the moment we are least alert, under a label that signals "safe". Every other mistake
> in this file left a wrong thing behind that somebody could find. **This one leaves nothing.**
>
> **"It's documented elsewhere" is a claim. Verify the destination before removing the source.**
> → [the full entry](#-its-documented-elsewhere-is-a-status--verify-the-destination-before-removing-the-source)

**And when a claim rests on a condition rather than an instrument, the register is
[premises.md](premises.md)** — this page is about checks that lie; that one is about premises that
expire.

---

## 🚫 `echo > /dev/tcp/host/port` is a port **write**, not a port scan

It connects **and sends a newline**. It reads as read-only and is not. See
[security.md](security.md) for what it did to a camera.

**Use instead:** `timeout 3 bash -c "exec 3<>/dev/tcp/host/port"` (connect, write nothing), or
`nc -z`. One port at a time.

**Why it is a rule and not a caution:** two different operators reached for the identical
construct against these cameras on the same day. One also aimed it at a device this project
already documents as dying from a *bare connect*, noticed the near-miss, and did not generalise
it to the technique. A hazard each person must re-derive is not a caution.

---

## 🚫 Any `-f` pattern match can match the process doing the matching

`pgrep -f 'tcpdump.*mycapture'` **matches its own command line** and reports the process as
running. So does `pkill -f`, which is how this first bit — it killed the shell that invoked it,
silently truncating two commands and losing a file append.

**It has now caught two different tools in one session**, so it belongs here as a general rule
rather than a footnote about `pkill`.

**Use instead:** the bracket trick — `pgrep -f '[t]cpdump'` — or match on a pid.

**The deeper fix is to stop checking the invocation and check the outcome.** "Is the process
running?" is a proxy question. "Does the output file exist, and is it *growing*?" is the real
one, and it is immune to this entire class of error:

```bash
ls -l capture.pcap; sleep 6; ls -l capture.pcap   # must grow
```

---

## 🚫 Backgrounding over SSH: `nohup … &` silently never runs

```bash
ssh root@host "nohup timeout 280 tcpdump -w /tmp/out.pcap … &"    # prints nothing, does nothing
```

The backgrounded child dies with the session and **the output file is never created.** Combined
with the `pgrep -f` trap above, this produced a capture that was confidently reported as running,
was not running, and had a "confirmation" to back it up. **An entire experiment was lost and
nearly written up as a result.**

**Use instead:**

```bash
ssh root@host "setsid sh -c 'exec timeout 900 tcpdump -U -w /tmp/out.pcap …' </dev/null >/dev/null 2>&1 &"
# then VERIFY the file exists and grows before believing the capture is live
```

Also: **write the capture to a file on the remote host and fetch it afterwards.** Streaming
`tcpdump -w -` over ssh silently dropped packets here and produced an empty capture that looked
like a meaningful negative result — "HA sent nothing to the camera" — which was false.

> ⚠️ `scp` does not work against OpenWrt (`/usr/libexec/sftp-server: not found`). Use
> `ssh host "cat /tmp/out.pcap" > local.pcap`.

> ⚠️ On Ubuntu, local `tcpdump -r` on a pcap under `$HOME` fails with `Permission denied` —
> that is **AppArmor**, not a corrupt capture. Read captures with `tshark`.

---

## 🚫 An instrument that is switched off looks exactly like a negative result

A WiFi scan for a camera's setup AP returned **zero networks**, and was very nearly filed as
"the camera is not broadcasting". The radio was **soft-blocked** — `nmcli radio wifi` disabled,
the interface `DOWN`, `ip link set … up` refused with `Operation not possible due to RF-kill`.

> **A scan from a disabled radio is indistinguishable from a scan that found nothing.**

Once the radio was enabled the AP appeared at **signal 100** — it had been there the whole time.

**Precondition check before trusting any WiFi negative:** `nmcli radio all`, and confirm the
interface is up. Generalise it: before recording an absence, confirm the instrument was capable
of detecting a presence.

---

## 🚫 "It rebooted" and "it went away" are indistinguishable — only **uptime** separates them

**[M] 2026-08-07.** A reboot command was issued over telnet; the connect **timed out**. The camera
was flapping at the time, so *"no response to the reboot"* and *"rebooting, therefore no
response"* produced **identical evidence**. A reboot was very nearly recorded that never happened.

What caught it: **`/proc/uptime` kept climbing** — 2049 → 2506 across the window. A device that
rebooted cannot have a rising uptime.

> **Ping, port checks and connection timeouts cannot distinguish a reboot from an outage.** All
> three are absent-response tests, and both states produce an absent response. **Uptime is the only
> instrument that separates them**, because it is monotonic and it *resets*.

Same shape as [verifying a revert by effect](#-verify-a-revert-by-observing-the-effect-not-by-grepping-for-what-you-deleted):
the action was checked by its *invocation* (the command returned / did not return) instead of by the
thing it was supposed to change.

⚠️ **And the inverse bit the same operator minutes later.** A *second* reboot attempt was believed
not to have run — the task was killed mid-flight to hand the job to a human — and **it had already
landed.** The camera rebooted from a command whose task had been cancelled, while a person was about
to power-cycle it. **Killing a task does not un-send what it already sent.** Caught only by reading
the killed task's output instead of assuming a stopped task did nothing.

**So the rule is symmetric, which is why it is worth stating as one:** *before* recording that a
reboot happened, check uptime reset. *Before* recording that one did not happen, check uptime too —
including after a cancelled attempt.

---

## 🚫 A control strict enough to fail on a healthy device manufactures false negatives

The rule above says *arm the instrument*. This is its mirror, and it is worse, because it fails
in the direction that **looks rigorous**. [M] — 2026-08-07, on a 47.x xmedia unit.

A PPCS probe was run with a positive control attached: fetch a snapshot first, and if that fails,
declare any negative below void. The control reported:

```
CONTROL snapshot FAILED: HTTP Error 501: Service Error  -> any negative below is VOID
```

**The camera was fine.** `501` is a *known camera answer* — `scripts/activate-icam365.sh` lists it
in the accept set (`200|400|401|405|501`) precisely because these HTTP servers **answer unknown
paths instead of dropping them**. ONVIF replied normally in the same second. The control had been
pointed at `:8001/snapshot`, an **Augentix** path, on a **47.x xmedia** unit that does not serve it,
and it demanded a >3000-byte JPEG.

The probe returned a **positive** (3/3 LanSearch replies), so nothing was lost. Reverse it and the
cost is clear: a negative result plus a "failed" control reads as *confirmed dead, and we checked* —
**two independent-looking signals that were one wrong path constant.**

> **A control shares the failure modes of the thing it controls for.** Both used a hardcoded path;
> one wrong constant broke both. A control is only independent evidence if it can fail *separately*.

Three habits, in order of cheapness:

1. **Accept what the device actually says.** The accept-set already existed in this repo; the
   control ignored it and applied a stricter rule invented on the spot.
2. **Sanity-check the control against a known-good target** before believing it — the armed-instrument
   rule turned on your own control.
3. **A control that fails should halt and be investigated, not silently void the run.** "VOID" is a
   conclusion; it deserves the same scrutiny as a finding.

**And note which way the error pointed.** The strict control was the *cautious* choice. Caution that
is miscalibrated is not conservative — it just relocates the error to a place where it wears the
costume of rigour.

---

## 🚫 "It rebooted" and "it went away" are indistinguishable — except by uptime

A reboot was commanded over telnet. The connect **timed out**, the camera stopped
answering ping, and both service ports went dark. Every available signal said *rebooting*.

**It had not rebooted.** The command never reached it — the connect failed, so nothing was
sent. The camera was mid-WiFi-flap, and a flapping camera and a rebooting camera present
**identically** from the network: no ping, no ports, no shell. [M] — 2026-08-07.

The only thing that separates them is on the device:

```sh
awk '{print int($1)}' /proc/uptime
```

**Uptime climbing across the event means no reboot happened**, however dead it looked.
Uptime *resetting* is the only positive evidence one did. Readings of `2049 → 2506` are
what stopped a reboot that never occurred from being written down as one — and everything
measured "after the reboot" would have been attributed to a fresh boot it never had.

> Generalises past reboots: **the absence of a device is not evidence about what the device
> did.** Any claim of the form "X restarted / reset / reloaded" needs a monotonic counter
> that resets, not an outage. This is [verify-by-effect](#-verify-a-revert-by-observing-the-effect-not-by-grepping-for-what-you-deleted)
> applied to a claim about state rather than config.

⚠️ **And note this sits opposite the flap itself.** On these cameras a WiFi flap is common,
so *"it went quiet"* is weak evidence for anything. Do not build on it in either direction.

## 🚫 Stopping a task does not undo what it already did

A background task was killed specifically to hand its job to a human and avoid doing it
twice. **It had already done it** — its own output said `reboot command sent`, logged in the
seconds before the kill. [M] — 2026-08-07, the same afternoon as the row above, in the
opposite direction.

Two reboots would have landed on one camera, and the uptime trace the whole measurement
depended on would have been quietly meaningless.

**Read a stopped task's output before assuming it did nothing.** A kill stops what comes
*next*; it says nothing about what already completed. The instinct is that cancelling
undoes — it does not, and the gap is widest for exactly the actions worth cancelling,
because those are the ones with effects outside the process.

---

## 🚫 Verify a revert by observing the effect, not by grepping for what you deleted

A DNS override redirecting the vendor's cloud names to a local address was recorded as
*"reverted and verified"*. **All three entries were still live**, pointing at an address where
nothing listened, so every cloud lookup the cameras made for a day was answered with a dead host.

It was found in a packet capture — the DNS *answers* came back wrong — not by re-reading the
config.

> **A grep for what you believe you deleted will agree with you.** Resolve the name and look at
> the answer.

The same shape as the [firewall closure check](../README.md#the-same-rule-one-level-up-config-is-not-behaviour),
which was verified three ways precisely because config is not behaviour. Removal deserves the
same standard as addition.

---

## 🚫 The dead camera looked *healthiest* — the failure mode optimises for the check we were using

**This is why every human check failed on the destroyed camera, and it is the part worth
carrying.** [M, 2026-08-07]

After `icam365-01` was physically destroyed, `/api/camera_proxy` kept serving **HTTP 200, a
correct-looking length, and byte-identical JPEG data forever.** A real driveway tile changes
constantly and *occasionally looks wrong* — glare, weather, motion blur, a truck mid-frame. A
frozen one is **always the same clean, well-exposed frame.**

> 🔴 **So on the only criterion anyone was actually applying — "does this tile look right?" —
> the dead camera scored better than the working ones.** Nobody was consciously scoring on
> image quality; that is exactly why it worked. The failure mode was optimising for the
> unstated check.

**The general shape, and it is not limited to cameras:** when a check is subjective, ask what a
*broken* system would score on it. A cache, a stub, a placeholder and a frozen buffer all tend
to produce output that is **cleaner than reality**, because reality is noisy. **Suspiciously
tidy output is evidence, and the instinct reads it as reassurance.**

**The fix is not vigilance.** Liveness is only observable **across time**, so it has to be
measured that way: two fetches and a diff. That is now a continuous check rather than a lesson
— `icam365.realm.watch`'s `camera.py` compares consecutive snapshots and warns on an identical
streak, so the one check that caught it once runs forever.

---

## 🚫 One concept, four grammars — `== "Yes"` silently deletes a real capability

`GET_FEATURE` (32804) encodes support **four different ways in one JSON object**, measured in
the captured payload: [M]

| value | means | note |
|---|---|---|
| `"Yes"` | supported | `DayNight`, `AlertSound`, `RotateVideo`, `AutoTracking` |
| `"No"` | not supported | `DoubleLight`, `AlarmLight`, `Cap-Zoom` |
| **`""`** | **not supported** | `Speaker` — **a third spelling of a negative** |
| **`"Muteable"`** | **supported** | `Microphone` — **affirmative, and not the word "Yes"** |
| **`"Yes,PresetPos,Reset"`** | supported **+ sub-capabilities** | `SupportPTZ` |
| `"Sensitivity,Zone"` | supported, **affirmative by content alone** | `MD-Capabilities` |

**So the obvious gate — `if features[k] == "Yes"` — reads `Microphone` as absent and silently
deletes a capability the camera is actively declaring.** It also throws away `PresetPos` and
`Reset` without noticing they were offered.

> **Parse the artefact, do not match the noun.** Same rule as
> [the `userid` grep](#-a-grep-for-a-name-can-land-in-a-different-subsystem-entirely), one
> layer in: a *value* is not a token either.

⚠️ **And `SupportPTZ` is the reminder that declared ≠ reachable** — it declares `PresetPos`
and `Reset` while `SetPreset`, `GotoPreset`, `SetHomePosition` and `GotoHomePosition` are all
present in the ONVIF dispatcher and **explicitly decline**. [M] Use the sub-capability list as
*inventory*, never as a prediction that an operation will work.

---

## 🔮 REGISTERED PREDICTION 2026-08-07 — is `GET_FEATURE` state-dependent, not a hardware map?

**Recorded before the measurement, deliberately.** This repo has an
[explicit precedent](driving-the-camera.md#43-illuminators--32788-set_doublelight--m) for
staking a prediction in advance and it being **refuted by the evidence** — and notes that a
prediction overturned by measurement is worth more to a reader than one that merely survived.

**The open contradiction:** the one captured capability map reports `"DoubleLight":"No"` while
`32788` is [M] measured driving a visible white illuminator. That was attributed to a
unit-of-origin ambiguity (which unit the map describes is unrecoverable from the record).

**A second candidate explanation now exists, and it does not require the attribution to be
wrong at all:** the captured sample came from an **unbound** camera. Four units have since
been **cloud-bound**. If the vendor's binding flow provisions capability flags — plausible,
since it demonstrably pushes timezone over the WebSocket — then **`GET_FEATURE` is reporting
*state*, not *hardware*.**

**Prediction, so it can be scored:**

1. **[I]** Re-reading `32804` on a now-bound unit will return a map that **differs** from the
   unbound sample in at least one `feature` field.
2. **[I]** If any field moves, `DoubleLight` is the most likely, because it is the field where
   the map already contradicts a measurement.
3. **[I]** `setting` will differ too — but that is **weak evidence**, since `setting` carries
   live values (`doubleLightStatus`, `DeviceStatus`) that change for ordinary reasons. **Only a
   change in `feature` supports the hypothesis.** Stated now so a `setting` diff cannot later
   be presented as a confirmation.

**If confirmed, the consequence is architectural, not cosmetic:** any consumer that reads the
map **once** and gates on it forever is snapshotting a mutable value. A capability that appears
after binding would never materialise.

**If refuted** — the maps match — then the map is a genuine per-unit hardware descriptor, the
unit-of-origin ambiguity stands as the only explanation, and the three-state gate remains
necessary for exactly the reason it was built.

> ⚠️ **Either outcome is useful, which is why it is worth writing down before looking.** The
> failure mode being guarded against is reading a diff and *then* deciding what it proves.

---

## 🚫 A citation is not a measurement — a doc that references an artefact is not the artefact

**Found 2026-08-07, and it nearly cost the most valuable thing in this project.** [M]

[`driving-the-camera.md §7`](driving-the-camera.md#7-reproducing) reads:

> `icam365_p2p.py` (client, 63 offline tests) · `phase2_probe.py` (gated live probe)

That sentence was believed for a day. **Neither file was in this repo, or in any repo.** Both
existed only in `~/.claude/projects/-home-jp/scratch/icam365-probe/` — a directory
`~/.claude/CLAUDE.md` instructs every agent to *"delete stale task dirs at conversation start."*
The 856-line PPCS client and its 63 tests — **the only executable form of everything in that
document** — were one housekeeping pass from deletion.

Nothing was wrong with the citation. It named the right files and described them accurately.
**The error was reading it as evidence they were preserved**, and the confidence came from the
document being unusually good in every other respect.

> **This is the `200`-means-parsed rule one level up, applied to documentation.** A `200` means
> the request was *parsed*, not honoured. A path in a doc means the file *existed when the
> sentence was written*, not that it exists now, and not that it is anywhere durable.

⚠️ **The asymmetry that makes this urgent:** a firmware dump can be re-taken from a live camera.
A reverse-engineered client **cannot be rewritten from the document that describes it** — the
document exists *because* the client was hard to derive. So when triaging what to rescue from a
scratch directory, **code outranks data**, which is the opposite of the instinct (the dumps are
bigger and look more precious). Both halves of that were live on 2026-08-06: firmware was
rescued to `~/camera-archive/` and **the code was not checked for.**

**Habit:** when a doc cites an artefact by path, `ls` it, and check it is inside a repo — not
merely on disk. `find`ing it is not enough; scratch directories are on disk right up until they
are not.

---

## 🚫 A cross-repo citation rots in two directions

A doc said *"this is now handled explicitly in `<other-repo>` `DESIGN.md §5c`"*. By the time it was
audited, **§5c had been corrected and this sentence had not** — so the citing page went on
advertising behaviour the cited page no longer described. **[M], found 2026-08-07.**

The usual worry is a citation going stale because the *target* changed. This is the other
direction, and it is worse: **the target was fixed first.** The reader who follows the link is fine.
The reader who trusts the summary — which is most readers, because the summary is why the link
exists — is misled by the pointer while the destination is correct.

> **When you correct a claim, re-read what you say about everything it cites.** The correction does
> not travel along your outbound links, and nothing in either repo will ever tell you.

**How it was caught:** by opening the cited file before committing a claim about it. The claim was
about to be *"§5c is downstream of a refuted premise and needs re-checking"* — which was false; it
had been fixed there a day earlier. **A false statement was about to be published inside the very
edit whose purpose was to stop false statements persisting.**

---

## 🚫 Your own infrastructure is the variable you will forget to vary

`PPCS_Listen()` returned `SID=-4` on every attempt, **0.3 ms after the listen thread started, on
attempt zero, identically forever.** That timing is the signature of a **rejected argument**, not a
network fault — nothing reaches a peer in 0.3 ms. **[M]**

The cause was **our own local cloud**, minting `p2p_id` as `LOCAL-<digits>-<chars>,<chars>` in
imitation of the vendor's shape. **The PPCS library validates the prefix.** Real prefixes on this
fleet are vendor-assigned and vary per device, so **no synthetic value could ever have worked.**

🔴 **And it was destructive:** the camera writes the issued DID into `/home/tange.dat` **over the
real one**. A unit that answered LanSearch 3/3 in the morning was silent by the afternoon, carrying
ours. **Minting an identity destroyed a working one.**

The reason it took so long is the transferable part:

> **The obvious suspect was not among the things being varied — because it was ours.** Boots,
> firmware, binding state and reachability were all cycled. The replacement cloud sat outside the
> experiment as *infrastructure*, not as a *subject*, and infrastructure is the category of thing
> you stop seeing.

**Two corollaries:**

* **A component you built is evidence, not background.** If you own part of the system under test,
  put it in the variable list explicitly — it will not occur to you otherwise.
* ⚠️ **The wrong interpretation invented a mechanism more elaborate than the evidence required.**
  From "socket bound but silent" came *"binding and serving must be separately gated"* — a second
  gate, hypothesised to explain a single cause seen at two points. **Prefer the explanation that
  adds no machinery**; and when a finding requires a new mechanism to exist, treat that as a cost
  to be justified rather than a discovery.

---

## 🚫 A before/after control needs the "before" to be a *series*, not a sample

Load average on `.223` read **7.04**, with 185 `PPCS_Listen` retries and 181 refused master dials
at ~2 s intervals. The inference — retry loops burning CPU — was mechanically plausible, and the
proposed confirmation was *"fix the DID, then re-read `loadavg`"*, offered as an **independent
second signal**.

Then the baseline was actually taken, with **nothing changed**: **[M]**

| t (s) | `load1` | runnable/total | `PPCS_Listen` | snapshot ms |
|---|---|---|---|---|
| 0 | **6.98** | **1/99** | 606 | 97 |
| 60 | 6.74 | 1/99 | 639 | 59 |
| 120 | **5.41** | 1/98 | 672 | **45** |

**Load was falling on its own at ~1.5 per two minutes, while the retry rate was exactly constant**
— 17/16/17/16 per 30 s, 0.55/s, perfectly linear.

> 🔴 **Anyone who fixed the DID and then re-read `loadavg` would have seen a lower number and
> credited the fix — for a decline that was happening anyway.**
>
> **And it would have been the most durable kind of false positive: it would have "confirmed" a fix
> that had genuinely worked, for the wrong reason.** A wrong confirmation of a wrong fix gets found
> when the problem persists. **A wrong confirmation of a *right* fix is never revisited by anyone.**

**The rule:** before proposing a metric as before/after confirmation, **sample it several times with
nothing changed.** A single "before" against a drifting metric confirms nothing, however plausible
the mechanism.

**The corollary that actually caught it: run the control you recommend to others.** This surfaced
only because the person proposing the check went and took the baseline themselves.

**✅ The replacement is strictly better:** use the **`PPCS_Listen` retry rate** — flat at 0.55/s,
already characterised, structurally incapable of drifting on its own, and **it drops to zero the
instant the DID is accepted.** *A rate pinned to the mechanism beats an aggregate that merely
correlates with it.*

**Two more things from the same measurement, both reusable:**

* **`1/99` runnable at every sample independently refutes the CPU reading.** Linux load average
  counts **uninterruptible sleep**, so 6–7 with one runnable task is not saturation. **Read
  `runnable/total`, never the load figure alone.**
* **Snapshot latency improved in step, 97 → 45 ms.** An *independent* instrument moving the same
  way is what makes a refutation trustworthy rather than an artefact — **it validated the
  measurement while refuting the interpretation.** Those two are separable, and separating them is
  what lets you keep the data after discarding the conclusion.

---

## 🚫 Causal claims hide in subordinate clauses, where review does not look

Two errors in one afternoon, both the same **grammatical** shape:

1. *"the PPCS layer, **having failed to listen**, falls back to dialling its master"* — the sequence
   is correct — followed by the conclusion that the unreachable master **caused** the listen
   failure. **Right sequence, wrong causality, same paragraph.** Refuted by a **0.2 ms** gap between
   `listen thread started.` and `SID=-4` — a figure the author had **transcribed personally** and
   never interrogated.
2. *"burning CPU on a device **whose mainstream already drops frames**"* — a causal link smuggled
   between two separately-measured facts.

> **Why review misses these: you check the sentence's claim, and the claim is not in the part you
> are checking.** A grammatically subordinate causal connective — *"having failed to X"*, *"which
> needs Y"*, *"whose Z"* — **inherits the credibility of the measured main clause it hangs from.**
>
> It is the same mechanism as [a false table row inheriting credibility from true
> neighbours](#-a-cross-repo-citation-rots-in-two-directions), **one level down in the grammar.**

**The check:** when tagging a sentence `[M]`, ask **which clause is measured.** If it contains a
measured fact *and* a causal connective, they need **separate labels** — the connective is usually
`[I]` and almost always unmarked.

⚠️ **And: a timestamp delta is evidence about mechanism, not decoration.** 0.2 ms was written down
and never asked about. **Nothing reaches a peer in 0.2 ms** — that number was the refutation,
sitting in plain sight in the author's own transcript.

---

## 🚫 Over-scoping costs capability as silently as it costs safety — and that direction is harder to see

Scope errors are usually discussed as a **safety** problem: a claim measured on one platform, applied
to another, tells someone to do the wrong thing to a working device. That is real, and it is the
direction everyone watches.

**It runs the other way too, and the other way leaves no trace.**

**The case:** *"never use the ONVIF integration for these cameras"* was correct — on **57.x**, where
two physically distinct units return a byte-identical `unique_id` and the second silently takes over
the first. It was then carried fleet-wide. **On 47.x, `GetNetworkInterfaces` returns a real per-unit
MAC and the collision does not exist.** **[M]** So a blanket rule derived from one platform's defect
was steering a working integration away from a platform that never had it.

| direction | what it costs | how it surfaces |
|---|---|---|
| **Under-scoped** ("measured on 57.x") | someone re-measures something already known | ✅ **self-correcting** — the measurement agrees, cheaply |
| **Over-scoped, unsafe** ("do X to these cameras") | someone acts on an untested platform | ⚠️ loudly — something breaks |
| 🔴 **Over-scoped, prohibitive** ("never do X") | **a capability is abandoned that was always available** | ❌ **never** |

> 🔑 **Nobody files a bug about a feature they were told not to use.**
>
> An over-scoped *prohibition* produces no error, no incident and no contradiction. **The missing
> capability looks like the design.** Every later reader inherits the restriction as a fact about the
> hardware, and the more carefully they follow the docs the less likely they are to discover it was
> never true of their unit.

**Practical consequence:** a **prohibition needs its scope stated at least as precisely as an
instruction does** — arguably more, because an instruction that is over-scoped gets tested by
someone following it, and a prohibition that is over-scoped is tested by nobody, ever.

⚠️ **And the asymmetry cuts against the cautious instinct.** When unsure, the safe-feeling move is to
widen a warning — *"just don't do it on any of them"*. That is not free. It is a permanent, silent
capability cost paid by everyone downstream, in exchange for avoiding a risk that may not exist on
their platform. **Widen the *measurement*, not the *prohibition*: say what was tested and where.**

---
## ❌ RETRACTED — the `Date:` header is NOT a clock check. It is a liveness check.

**This section previously offered `curl -sI http://<cam>/` as a free test of whether a camera had
completed its cloud time-sync.** ⚠️ **Withdrawn 2026-08-07 — it cannot work, and the obvious repair
is worse than the original.** How it failed is the useful part, so it is kept rather than deleted.

### The flaw: one equation, two unknowns

```
header_delta  =  TZ_offset  +  clock_error
```

**The header alone can never separate them.** The original `+8.00 h` was **entirely `TZ_offset`,
with `clock_error ≈ 0`** — and was presented as *proof the sync had worked*. It was merely
**consistent** with that.

### 🔴 And it is silently consumer-dependent

The header carries **camera-local** time with **no timezone designator**, so
`parsedate_to_datetime` yields a **naive** datetime and `.timestamp()` applies **the reader's** zone.

* On `.228` from a **PDT** workstation: **`+0 s`** — a PDT reader cancelling a PDT-rendering camera.
  **It looked like a perfect pass.**
* **The same code on a UTC HA VM reads 7–8 hours wrong**, and looks exactly like the drift it was
  written to detect.

> 🔑 **A machine-readable signal is not safer than an eyeball one if it is unlabelled.** It only
> moves the timezone assumption **from the reader, where it is visible, into the parser, where
> nobody looks.**

### 🔴 The obvious fix is a trap — the field carrying the authoritative label is the wrong one

Measured on `.224` against a shell epoch verified to 1 s. True UTC `22:13:10`: **[M]**

| field | vs true UTC | |
|---|---|---|
| shell `date +%s` | **+1 s** | ✅ ground truth |
| HTTP `Date:` | +8.00 h | ❌ local, unlabelled |
| ONVIF `LocalDateTime` | +8.00 h | ⚠️ correct **local** — usable *with* the TZ |
| 🔴 ONVIF **`UTCDateTime`** | **−8.00 h** | 🔴 **WRONG — offset applied backwards** |
| ONVIF `TZ` | `CST-8:00:00` | ✅ correct |

`LocalDateTime` reads `06:13:10` (✅ UTC+8); `UTCDateTime` reads `14:13:10` — **UTC minus 8 rather
than local minus 8. The two are 16 hours apart.**

> ## 🔑 The repo's signature failure in its purest form
>
> **`UTCDateTime` is *worse* than the unlabelled header**, because a **timezone-aware parser accepts
> it without question** and lands 8 hours wrong in the **opposite** direction. **Making the client
> more correct makes the answer more wrong** — and the two errors point opposite ways, so neither
> can be sanity-checked against the other.

### ✅ The replacement — still shell-free, and verified

```
timegm(LocalDateTime) − TZ_offset  =  1786169590 − 28800  =  1786140790
true UTC                                                   =  1786140791     ✅ 1 s
```

Both fields come from **one unauthenticated ONVIF call**, keeping the no-shell property while being
**explicit** about the zone rather than assuming it.

**Ranked:** shell `date +%s` (ground truth) → **`LocalDateTime − TZ`** (shell-free, verified) →
🔴 **never `UTCDateTime`, and never the raw `Date:` header as a clock.**

✅ **What the header IS for: liveness.** It proves the HTTP server answered. That is real and useful.
**It is not a clock.**

### ⚠️ Two corrections that ride along

1. **"A broken clock *drifts*; a wrong timezone is *exact*" — downgraded from discriminator to
   prior.** `UTCDateTime` is exactly `−8.00 h` **and is a genuine error**: an off-by-one-timezone
   bug is **exact by construction.** **Exactness narrows the candidates; it does not decide between
   a label and a bug.**
2. **The OSD-clock comparison is retracted for the same root cause.** OSD shows *displayed* time,
   offset by a **per-unit `/home/etc/TZ`** — comparing OSD across cameras **compares timezone
   labels, not sync state.**

### ✅ What survives

**`.224`'s clock genuinely is correct** — measured against true epoch over the shell rather than
inferred from a header. The substantive claim stands: **gate 1 completed fully; only the P2P
identity is broken.** Same conclusion, sound instrument.

## 🚫 First-found is a fact about the search, not about the system

The `firmware.bin` brick hazard was discovered at the **card root**, so the guard was written as
*"check the card."* On 47.x there are **four** trigger paths and **three are not on the card** —
including `/tmp`, where anyone would casually scratch a file. **[M]**

**The card was where it was *found*. That is a fact about how the search went**, not a boundary of
the behaviour. Nothing about the first instance says it is the only one, yet the guard inherited
its shape from the discovery rather than from the mechanism.

> **The general form, and it is the same argument as [501-vs-404](vendor-api.md):** *"we did not
> find it elsewhere"* and *"it is not elsewhere"* are different claims, and **the first is
> indistinguishable from not having looked.** A guard built on the first is a guard whose coverage
> equals whatever the original search happened to cover.

⚠️ **And an incomplete guard is worse than none, which is not obvious.** No guard leaves the reader
where they started — alert, and still looking. **A guard that passes moves them somewhere false and
stops them.** *A passed check ends the search rather than prompting one.*

---

## ✅ When a safety rule turns out to be wrong, move it UP a level of abstraction

Twice in one day, a rule that looked specific and rigorous was fixed the same way — **not by adding
cases, but by restating it as the property the cases were instances of.**

| the rule as written | what it missed | the rule restated |
|---|---|---|
| *"check the card for `firmware.bin`"* | three device-side trigger paths | ✅ **"never create a file named `firmware.bin` anywhere these devices can see"** — *guard the filename, not the location* |
| *"never write GPIO 14 or 15"* | the pins differ per board; a copied recipe guards the wrong ones | ✅ **"never drive both IR-cut pins"** — *guard the pair, not the numbers* |

**In both cases the enumeration was the accident and the property was the rule.**

> 🔑 **Why these survive review: they look *more* rigorous than the abstract version.** Specific pin
> numbers and specific paths read as evidence of careful work — so a reviewer's instinct is to
> approve them, and a reader's instinct is to trust them. **The precision is real; it is just
> precision about the wrong thing.**

**Practical test when writing a prohibition:** ask *"if the hardware or the layout changed, would
this rule still point at the danger?"* If it would point somewhere safe and leave the danger
uncovered, **it is enumerating instances and needs raising a level.**

---

## ✅ Do not filter the secret — never hold it

**A redaction allowlist failed because both secrets matched the "obviously safe" patterns it
allowed.** **[M]** The filter was correct code doing exactly what it was written to do; the design
was wrong.

> **Any redaction that inspects a secret has already loaded it**, and from that point every
> downstream path — a log line, an exception, a debugger, a scratch file, an error message quoting
> the input — can leak it. **The filter is the last line of defence and it is placed after the
> danger has begun.**

✅ **The construction that works: never bind the value to a printable variable.** Compute only the
properties you need and discard the rest at the earliest possible point.

The `GetUsers` measurement on `.224` was taken this way — **presence, length and charset class
only.** The finding recorded is *"`<tt:Password>` present, non-empty, 10 characters,
alphanumeric"*, and **the value never existed in a form anything could print.** That is a complete
security finding with nothing to redact, because there was nothing to hold.

⚠️ **The failure mode of the allowlist approach is specific and worth naming:** it fails *silently
and confidently*, because a secret that matches a safe-looking pattern is exactly the case the
filter was built to pass. **You cannot pattern-match your way to "this is not a secret"** — the
property is about provenance, not shape.

---

## 🚫 A zero from `grep` on a JFFS2 image is not an absence

**Searching the archived flash dumps for `firmware.bin` returned zero hits across all six
partitions.** It was nearly reported as *"57.x has no device-side trigger paths"* — **on the brick
hazard**, the most expensive thing in this project to be wrong about. **[M] 2026-08-07**

**The control that killed it:**

| string | lives as | hits in `mtd5.bin` |
|---|---|---|
| `custom_init.sh` | **filename** | 1 ✅ |
| `hardinfo.bin` | **filename** | 1 ✅ |
| `start.sh` | **filename** | 3 ✅ |
| `DeviceInfo` | **content** of `hardinfo.bin` | **0** ❌ |
| `BoardType` | **content** of `hardinfo.bin` | **0** ❌ |

`DeviceInfo` and `BoardType` are **known** to be inside `hardinfo.bin` — that file was read verbatim
off two live cameras. **Grep cannot see them.** JFFS2 stores directory-entry names in the clear and
**compresses data nodes**, so a raw image is searchable for *filenames* and blind to *contents*.

> **A zero here is indistinguishable from "the string is in a compressed node."** Extract the
> filesystem or do not claim an absence.

> ### ⚠️ Correction — the ARCHIVE is fine; **raw `grep` over it** is what is void
>
> An earlier phrasing of this entry read as *"the dump can't answer content questions."* **That is
> wrong and it would retire a genuinely useful resource on the strength of one instrument's
> limitation.** A parser that **decompresses the data nodes** reads contents perfectly well — that
> is how `start.sh`, `hwcfg.ini` and `hardinfo.bin` were recovered from this same class of image.
> *(`scratch/icam365-probe/jffs2_extract.py`, `jffs2_allversions.py`; `binwalk` identifies JFFS2 but
> will not extract it — `jefferson` will.)*
>
> 🔑 **"This tool cannot see it" and "it is not visible" are different claims** — the same
> distinction as [501-vs-404](vendor-api.md) and *first-found*, now pointed at our own toolchain.
> **The zero was correct *about raw grep*, and correctly not reported as an answer.**

### 🔑 The trap is sharper than "validate your instrument"

**The obvious validation is to grep for something you know is in the image — and a filename is
exactly what comes to hand.** It passes. **It proves nothing**, because filenames and file contents
live in different structures with different visibility.

> **Validate with a string you independently know is in the *content*, not merely in the image.**

### ✅ And it completes a pair with a rule already in this repo

| failure | rule |
|---|---|
| Control shares **too much** with the subject — same hardcoded path, so one wrong constant breaks both | *"a control shares the failure modes of what it controls for"* — it was never independent evidence |
| 🔑 Control shares **too little** — exercises a different mechanism (dirent names) than the measurement (compressed data) | **it never tested the failure mode at all**, and passes for a reason unrelated to the question |

> **A control must share the *mechanism* and not the *assumption*.** Both errors produce a control
> that passes while the measurement is meaningless, and they are opposites — which is why "add a
> control" is not by itself advice.

⚠️ **And the cheap route was not the archive.** A live 57.x unit with a root shell answers this with
`cat /bak/start.sh` — one command, plaintext, no extraction. **The forensic path was chosen because
it touched no hardware, which is a good instinct that pointed at the hard way round.** When a
hands-off route turns out to need a decompressor, check whether someone else's hands are already on
a device that just prints the answer.

---

## 🚫 A grep for a hazard string matches the *documentation* of the hazard

Searching a live 57.x unit for `firmware.bin` flagged **`/bak/custom_pre_init.sh`** — the **boot
hook**. It was nearly reported as a brick vector. **[M] 2026-08-07**

The only occurrence is a safety comment: *"Never writes anything named `firmware.bin`."*

> **The more carefully someone documents a hazard in code, the more likely their file is to appear
> in a search for it** — so a hazard sweep systematically surfaces the most safety-conscious files
> it can find. **Read the match before reporting the hit.**

⚠️ **And note the direction of the error: it accuses the careful.** A file with no comment about
`firmware.bin` would not have matched. **The author's diligence is what put them on the list**, and
a reviewer skimming filenames-with-hits would have flagged exactly the wrong file.

---
## 🚫 A partially-started system reports a complete one — and it fools the author's own check

Polling Home Assistant back after a restart: **[M] 2026-08-07**

```
t+ 60s   entities=  276   cameras= 1
t+ 80s   entities=  324   cameras= 1
t+140s   entities= 3260   cameras=14      <- settled
```

**A single sample at t+60 reports 276 entities and one camera — with no error, no partial flag, and
nothing that looks unfinished.** It is a complete-looking answer to a question asked too early, and
it was nearly filed as *"every camera has vanished."*

### 🔑 The part that makes it dangerous: it fools **both** directions at once

The YAML camera loads **first**. So a naive *"is my camera present?"* check answers **`True` at
t+60 while thirteen others are missing.**

> **The check you would write to confirm your own fix passes — while the system is broken in a way
> your check cannot see.** A "did it break?" reading gets a false alarm; a "did my thing work?"
> reading gets a false pass. **Same sample, opposite errors, and the reassuring one is the one you
> are more likely to be asking for.**

### ✅ The guard: assert the **magnitude** before trusting the **content**

`total entities > 3000` — **not** *"is my entity there"*. A count you already have, checked before
any conclusion is drawn from what the list contains.

⚠️ **Wait for a settle, and define it as two consecutive equal samples**, not as a fixed delay —
a timeout tuned on one machine is a startup race on another.

> **Same family as [a diff showing 158 deletions where 40 were
> expected](#-a-cross-repo-citation-rots-in-two-directions):** in both cases **the plausible-looking
> result is the dangerous one, and the sanity check is a number that was already sitting there.**
> **Scale is the cheapest instrument in this repo and the most consistently skipped**, because it
> answers a question nobody asked.

---
## 🚫 A special case in a config is a **fossil of a failure** — and the mechanism is probably still broken

A dashboard carried a hardcoded rule for one camera, `camera.10_0_10_223`, among rules that were
otherwise all patterns. **[M] 2026-08-07**

**The natural reading is *"someone handled an edge case"* — which sounds like diligence.** The
correct reading is *"someone hit the general failure, patched that instance, and the patch looked
like completion."*

> 🔑 **A hardcoded exception points forward, not back. It is evidence the general mechanism is
> broken *and still is*, because nothing about fixing the instance fixed the mechanism.**

**Confirmed by measurement:** HA derives a `generic` entry's entity_id from the **host**, so an
onboarded camera lands as `camera.10_0_10_<n>` and matches no dashboard rule. **The camera
registers, the script exits 0, the dashboard renders — and the camera is invisible.** One person
hit it, hardcoded around it, and camera #6 would have hit it again.

**The check:** on finding a hardcoded exception, do **not** ask *"is this still needed?"* Ask
**"what general failure produced it, and is that failure still live?"** *(Here the rule itself was
dead by then, harmlessly. **The mechanism that required it was not.**)*

Sits beside [first-found is a fact about the search](#-first-found-is-a-fact-about-the-search-not-about-the-system).

---

## 🚫 A redundant mechanism that is silently dead looks exactly like one that is working

The same dashboard's `auto-entities` OR'd several include branches: `label: icam365`,
`label: icam365-rtsp`, and name globs. The filters were verified to **resolve** — the right cameras
came out — and reported as robust.

**Measured: all 16 camera entities had `labels=[]`.** **[M]** Both label branches matched **nothing
at all.** The whole thing rested on the name globs. **The belt was never fastened; the braces were
doing all the work.**

> **Testing the output cannot distinguish a live redundancy from a dead one — both produce the
> correct set.** Only exercising each input path can.
>
> **The check: for any OR'd, fallback or redundant mechanism, verify that *each branch
> contributes*, not that the result is right.** A branch matching nothing is invisible to a test
> that asks *"does the right set come out?"*

⚠️ **The consequence was concrete:** every camera was **one rename from vanishing**, and an earlier
rename survived only because the new name happened to match a glob. **That was luck, reported as
robustness.**

### 🔑 These two entries are the same incident from opposite ends

**The labels were meant to be the general mechanism. They were dead. So a hardcode was needed.**

> **The fossil is the scar left by the dead redundancy** — and neither is visible to a test that
> checks the output. One is the failure that already happened; the other is the failure that has
> not happened yet **and will look exactly like the first one when it does.**

---

## 🚫 A safety test whose failure mode is the accident it prevents is not a test

Firing a set of write-guards, the payload was **`touch /tmp/guardtest_benign`** rather than a real
destructive command — **so a broken guard teaches you it is broken instead of demonstrating it** —
and the proof that nothing ran was a follow-up **`ls`**, not the raised exception.

> **An exception tells you the guard fired. Only the filesystem tells you the command didn't run.**

**Two corollaries:**

* ✅ **Every guard test needs a control.** Without one, *"everything was refused"* and *"the session
  was dead"* are the same observation.
* 🔑 **The rule generalises past guards, and it was applied unprompted today:** a live ONVIF
  `unique_id` collision could have been demonstrated in a production HA by starting a config flow —
  turning **[I]** into **[M]**. **But if it took over rather than aborting, it would have disturbed
  a working camera.** **The demonstration's failure mode was the accident it demonstrates**, so the
  two facts that establish it were reported instead. **Some things should stay `[I]`.**

---

## 🚫 One sample tells you the shape, not the set

A note recorded that camera entities expose *"only `access_token`, `entity_picture`,
`friendly_name`, `supported_features`"* — from inspecting **one** entity. **Across all 14, four more
appear on some.** **[M]**

> **State the behaviour, not the values.** *"No camera entity exposes a source URL"* survives a
> larger sample **and was the load-bearing part anyway.**

Same distinction as [GPIO pin numbers](#-when-a-safety-rule-turns-out-to-be-wrong-move-it-up-a-level-of-abstraction):
**the shape transfers, the numbers don't.**

---
## 🚫 An entity's state is the integration's model, not the device — and it is not a health signal

A camera entity read **`idle`** while Home Assistant was simultaneously logging **connection
failures** to that camera. **[M] 2026-08-07**

**`idle` is a resting default, not a measurement.** The state reflects what the integration
believes about its own object, and nothing in that path necessarily touches the device.

> ✅ **The only check that distinguishes a working registration from a decorative one is fetching
> the artefact through the whole path** — `camera_proxy` returning **200 with `ffd8` JPEG magic
> bytes.** Verified on three cameras.
>
> 🔑 **And note what it adds over a device-side probe:** a camera can serve a perfect snapshot on
> `:8001` while HA cannot fetch it. **A script that curls the camera verifies *the camera*, and
> never *the path to it*.** Both ends can be healthy and the middle broken, with every check on
> either side passing.

**Check the magic bytes, not just the status.** A `200` with an HTML error body is the
[`200`-means-parsed](provisioning.md) rule arriving one layer up, in our own stack rather than the
vendor's.

---

## ✅ A deliberate `[I]` is a different object from a neglected one — and must say so

This project spends most of its effort converting inferences into measurements. **It is worth
recording where that conversion should stop.**

Some measurements cost more than the knowledge is worth — most sharply when **the demonstration's
failure mode is the accident it demonstrates** (see
[the guard-test entry](#-a-safety-test-whose-failure-mode-is-the-accident-it-prevents-is-not-a-test)).
Proving a config-flow takeover in a live system risks taking over a working camera.

> **A deliberate `[I]` is a closed decision, not an open task.** But it earns that status **only if
> it records what would have measured it and why that was not paid.**
>
> ⚠️ **Without those two clauses it is indistinguishable, one week later, from an inference nobody
> got round to** — and the next reader will either re-derive the reasoning or, worse, run the
> experiment that was deliberately declined.

**Write it as:** *"`[I]` — deliberately unmeasured. `<the experiment>` would settle it; not run
because `<the cost>`."*

---
## 🚫 A flaky test reads as flaky hardware — most convincingly on hardware known to be flaky

**The bug.** `timeout 12 ffprobe … | grep -q .` under `set -o pipefail`. **`grep -q` exits on first
match, SIGPIPEs `ffprobe`, which returns 141, and `pipefail` propagates it.** A probe that
**succeeded** reports failure — **non-deterministically**, depending on which process finishes
first. It passed on one live run and failed on the very next invocation against the same camera.
**[M] 2026-08-07**

**The misattribution is the lesson.** The first hypothesis was that the camera was refusing rapid
RTSP connections — **entirely plausible**: these units *do* drop under load, *do* die from stray
bytes, and this repo documents both. The truth came only from probing the path directly three
times: **3/3 clean at ~2.9 s each.**

> ## 🔑 This is the mirror of every other entry on this page.
>
> Everything else here is **absence of complaint read as presence of result** — a `200`, a
> `DrwAck`, an empty capture, a passing guard. **This is the reverse: a complaint manufactured by
> the instrument and attributed to the subject.** Same error, pointed outward instead of inward.

> ⚠️ **And the prior does the framing before the evidence arrives.** A documented history of
> flakiness is exactly what makes this expensive: **the wrong explanation is already sitting there,
> pre-approved.**
>
> **The more honestly a system has earned its bad reputation, the more cover it gives a broken
> instrument.** Every accurate warning in this repo is also a ready-made excuse.

**The check: when a device behaves inconsistently, rule out the instrument before the subject —
especially when the subject has form.** One direct probe, repeated, is usually enough.

### ✅ Corollary: fixing an instance is not fixing the class

That pipe was fixed and the work moved on. A later sweep found **two more `| grep -q` sites in the
same script under the same `pipefail`** — including **the JPEG-magic check in the verification
step**, which is the worst possible location: a spurious failure there **reports a bad snapshot on
a good camera.** It manufactures precisely the misattribution above, **inside the code whose job is
to detect it.**

> **A bug found by symptom gets fixed at the symptom. Sweep for the pattern.**
> `grep -n "| *grep -q"` — one command, two more hits.

⚠️ **Two remaining hits are correct and must not be "fixed".** They run inside
`ssh "$GW" "… | grep -q …"`, so the pipe executes on the **remote** shell, which has no `pipefail`.
**Stated here because a pattern sweep will find them and they look identical to the bug.**

---

## 🚫 "Carries zero information" is a stronger claim than "is not a health signal"

A note was about to read *"camera state carries zero information."* Measured first: **12 `idle`,
2 `recording`.** **[M]**

**It varies. It just does not vary with *health*.**

> **The stronger claim would have been refuted by the first `recording` camera anyone looked at** —
> and it would have been refuted *publicly*, by someone with a counterexample, rather than
> privately by its author.

**Claim the narrowest thing that supports your conclusion.** *"Not a health signal"* was the
load-bearing part; *"zero information"* added reach, no support, and a refutation surface.

Companion to [one sample tells you the shape, not the set](#-one-sample-tells-you-the-shape-not-the-set)
— that one is **under**-sampling into over-specificity; this is **over**-claiming into an
unnecessary absolute. **Both are fixed by measuring before writing rather than after.**

---
## 🔑 A fossil and a forward-wire are both dead branches — and they are opposite things

A config carried three dead `auto-entities` include rules. **Two should be kept and one was
correctly deleted, and nothing about them from the outside says which is which.** **[M] 2026-08-07**

| dead branch | what it actually is | verdict |
|---|---|---|
| a **hardcoded per-camera `entity_id`** | 🔴 **fossil** — the general mechanism failed, someone patched the instance | ✅ **delete** |
| `integration: <not-yet-deployed>` | ✅ **forward-wire** — a mechanism not switched on yet, and the thing that will let discovery land with **no future edit** | ✅ **keep** |
| `label: <cannot-be-applied>` | ✅ **forward-wire** — the platform in question is a YAML entity with no registry entry, so it *cannot* carry a label | ✅ **keep** |

> **A fossil is evidence a mechanism already failed. A forward-wire is a mechanism not yet switched
> on.** They are **indistinguishable from the outside** — both are branches that match nothing.
>
> 🔴 **The fix is not deletion. It is that each says which it is.** Deleting a forward-wire trades a
> documented intention for a future edit. Leaving either unlabelled invites the next reader to
> **assume a redundancy that is not there** — which is how the fossil came to exist in the first
> place.

⚠️ **Note that the correct action is opposite for the two**, and the wrong one is defensible in both
directions: *"remove dead code"* deletes the forward-wire, *"it's documented intent"* keeps the
fossil. **Neither heuristic survives contact with the other case, so the classification has to be
written down rather than re-derived.**

---

## 🚫 Read state immediately before asserting it, not at the start of the analysis

**Three times in one session I reported something that had already changed** — twice carrying
questions as open after they were answered, once calling a config rule a live fossil **after it had
been removed.** Every one was a correct reading of a snapshot taken slightly too early, then
reasoned from as if it were current.

> **The failure is not "I read stale data". It is that reading and asserting were separated by the
> analysis**, and the analysis is exactly when things move — because other people are acting on the
> same system while you think about it.

**The discipline: re-read the state in the same breath as the claim.** A survey at the start of the
work is for *orientation*; it is not evidence at the end of it.

⚠️ **And this bites hardest for whoever is checking everyone else's claims**, because the checker's
work is *all* analysis between a read and an assertion, and their output is *only* claims about
current state. **The role most responsible for catching stale assertions is structurally the most
likely to make them.**

---
## 🚫 An unproven branch beside a proven one is not redundancy — it is a decoration

A dashboard matched cameras by **entity-name glob** *and* by **label**, and that was read as two
independent routes. **[M] 2026-08-07**

**It was one.** The onboarding script **labelled but did not rename**, so a new camera would land as
`camera.10_0_10_<n>` — **matching no glob.** Its only route was the label branch, which had been
verified to *resolve* but never shown to **render a camera on its own**, because every labelled
camera so far *also* matched a glob.

> 🔑 **Not redundancy. A single unproven mechanism wearing a spare.**
>
> And the failure runs the dangerous way: the reasoning had **two** mechanisms covering the new
> case. There was **one**, and it was **the untested one.** ⚠️ **The appearance of redundancy made
> the risk look lower than it was** — the opposite of what a spare is for.

**Redundancy is only redundancy if each branch has been shown to carry the load *alone*.** Until
then you have one mechanism and a decoration, **and you will reason about risk as though you had
two.**

### The check, and it is not "is the branch configured"

| question | what it establishes |
|---|---|
| Is the branch present? | nothing |
| Does it **resolve** to entities? | it is not dead — see [the dead-redundancy entry](#-a-redundant-mechanism-that-is-silently-dead-looks-exactly-like-one-that-is-working) |
| 🔑 **Would it carry a case the other branch misses?** | **the only one that makes it redundancy** |

**Construct the case the other branch cannot handle, and check this one catches it.** If no such
case exists yet, say so — *"verified to resolve; not verified to carry load alone"* — rather than
counting it.

⚠️ **This is the sibling of the dead-redundancy entry and strictly worse.** A *dead* branch
contributes nothing and the live one still works. An *unproven* branch may be the only thing
covering a case — so when it fails, it fails **alone and silently**, with a second mechanism on
paper that was never going to fire.

---
## 🚫 "It's documented elsewhere" is a status — verify the destination before removing the source

Three markdown cards carrying operator warnings were removed from a dashboard on the stated basis
that *"the knowledge isn't lost, it's in the repo."* **[M] 2026-08-07**

**It was not in the repo.** Measured afterwards: the poll hazard — **a failure that has already
destroyed two cameras** — had **zero** occurrences in `docs/` or `README.md`. **The only surviving
copies were a git commit message and the card that had just been deleted.**

> 🔑 **The mechanism was trust, not carelessness.** *"It's documented elsewhere"* **is a claim**, and
> deleting on the strength of it is **acting on an unverified status** — the same shape as every
> other entry here, applied to documentation instead of a device.

**Verify the destination exists before removing the source.** One `grep`, and it was skipped.

### 🔴 Two things that make this the most expensive version of the pattern

* **A stranded *retraction* leaves the reader with an error. A stranded *hazard warning* leaves them
  with nothing where a warning should be** — and nothing is not obviously wrong. The reader will not
  sense the absence; they will simply not be warned.
* ⚠️ **The deletion is done by whoever is tidying, and tidying is a low-attention activity.** The
  removal happens at the moment least likely to be reviewed, and it **looks like housekeeping.**

### ⚠️ And the verification itself has a trap — it took two tries here

The first check grepped for `502` and found hits in `README.md`. **They were part numbers** —
`XM72050200`, `XM72010300` — not HTTP statuses. **That false positive would have supported
"it's partly covered", which is the comfortable answer.**

> **Search by the hazard's *language*, not its most distinctive-looking token.** A short numeric
> string is not a search term; it is a substring. *(Third instance today of a grep matching
> something structurally different from the thing sought — after
> [JFFS2 filenames vs contents](#-a-zero-from-grep-on-a-jffs2-image-is-not-an-absence) and
> [a hazard string matching its own documentation](#-a-grep-for-a-hazard-string-matches-the-documentation-of-the-hazard).)*

#### 🔑 And the asymmetry is what makes short numerics dangerous rather than merely imprecise

The agent who *reported* the gap had checked with `grep -c "502\|poll"` and got **0** — the right
answer. **Had that page contained a single part number, the check would have returned non-zero and
they would have concluded "covered", leaving the hazard stranded while believing it verified.**
**One coincidence away from the comfortable answer, in the direction nobody would ever have
noticed.**

| error | effect |
|---|---|
| **False negative** ("not found" when present) | you look again — **self-correcting** |
| 🔴 **False positive** ("found" when absent) | **the investigation ends** |

**Short numeric substrings fail in the second direction**, which is why they are worse than a vague
search rather than merely sloppier. **The failure mode that stops you looking is the expensive
one.**

⚠️ **Note also *why* the weaker search was chosen:** it searched by **status code**, which is how
the *author* thought about the warning. The search that worked used the hazard's **language**,
which is how a *reader* would look for it. **Search the way the finder will, not the way the
recorder did.**

---

## ✅ A checker that only ever reports "missing" is as broken as one that only reports "fine"

Two audits on the same afternoon each ran a check that **could only return one answer**, and both
authors noticed only afterwards. **[M] 2026-08-07** It is the
[absent-control problem](#-a-safety-test-whose-failure-mode-is-the-accident-it-prevents-is-not-a-test)
pointed at verification itself: *"everything was missing"* and *"my instrument finds nothing"* are
the same observation.

> **A verification pass earns belief when it fires in *both* directions in the *same* pass.**

**Worked example, from restoring the stranded warning:** the same check found the poll hazard
**absent** (restored it) and the codec-lie warning **already present** (did not duplicate it).
**Two questions, one instrument, opposite answers** — which is what makes the "absent" result
evidence rather than a habit of finding fault.

⚠️ **The practical failure this prevents is duplication, not just false alarm.** A checker biased
toward *"missing"* re-adds things that were already there, and the second copy then drifts from the
first — **manufacturing precisely the divided-truth problem it was deployed to fix.**

---



---

## ✅ The pattern, and the habit that catches all of it

Every failure above passed a check. In each case the check tested the *invocation* rather than
the *effect*:

| the check that passed | what it actually measured |
|---|---|
| `pgrep -f` found the process | its own command line |
| the ssh command returned cleanly | that ssh exited, not that anything ran |
| the WiFi scan returned no APs | that the radio was off |
| the config grep found nothing | the wrong string, or the wrong file |
| `success: true` from the API | that the request parsed |
| the doc cited the file by path | that the file existed **when the sentence was written** |
| the snapshot fetch returned 200 at the right size | that *a* JPEG was served, not that it was **current** |

**Habit:** after any action, verify by observing the thing you actually wanted to change —
re-fetch and diff the config, resolve the name, watch the file grow, measure the image
difference. It costs one extra command and it is the only check the device cannot lie about.

## 🚫 A decompiled struct's field order is **not** the wire order

Found while extracting the vendor protocol from `com.tange365.icam365` 3.46.1. **[M]**

**jadx lists class fields alphabetically.** So a decompiled struct hands you a field list that
looks exactly like a wire layout and is not one:

| `SFrameInfo` as decompiled | the real wire order |
|---|---|
| `cam_index, codec_id, flags, frame_size, onlineNum, reserved, timestamp` | `codec_id` at offset 0, `cam_index` at 3, `frame_size` at 8, `timestamp` at 12 |

**The tell is that the decompiled order is a perfect A-to-Z run.** Once you see it, it is obvious;
until you see it, the list is indistinguishable from the answer, and a struct parsed in that order
produces plausible garbage rather than an error.

**Only trust a layout recovered from a *method body*** — the code that actually reads or writes the
buffer, where offsets are explicit.

> 🔴 **And the harder case: a struct with no such method has no recoverable field order at all.**
> `SAvExEvent`, the motion-event payload, is exactly that. There is nothing to be careful with —
> the information is simply not in the decompile, and any ordering you assign is a guess wearing
> the costume of a finding. It has to be settled against captured bytes.

This is the same shape as everything else on this page, one layer further from the device: **the
field list looks like the answer.** Compare the ONVIF `HwAddress` that
[looks like a MAC and is a pointer](../README.md#-retracted-2026-08-06-identify-these-cameras-by-unique_id),
and `GetServiceCapabilities` returning `200` for a service
that does not exist because the dispatcher ignores namespaces.

**Habit:** when a decoded structure comes out *almost* sensible, suspect the layout before
suspecting the data.

## 🚫 A parse failure reports as a measurement

`<tt:HwAddress >` — this firmware emits a space inside the tag. A regex for `HwAddress>` matches
**nothing**, and a script that then compares the empty result against a stored value prints
`CHANGED`. **[M]** — this happened, and the false result was one step from being written down as
a finding about the camera.

**An empty match and a changed value are different outcomes and must not share a code path.**
Assert that the extraction found *something* before comparing it, and when a result is surprising,
look at the raw bytes before believing your own parser.

## 🚫 Clustered failures accuse the instrument, not the subject

**This fired twice in one hour, on two different people, with two different tools.** [M]

| | what the tool reported | what was true |
|---|---|---|
| Link checker A | **8 broken anchors** | 6 were the checker: it indexed `line.startswith('#')`, which silently skips **every heading nested in a blockquote** — and this repo puts its retraction headings exactly there |
| Link checker B | **24 broken anchors** | **all 24** were the checker: it stripped the leading hyphen from a slug, but GitHub *keeps* it when it removes an emoji, so every `#-retracted-…` link looked broken |

In both cases the tell was available before the report was filed: **the failures clustered.**
Several pointed at the *same* heading; a whole class of link failed and no other class did. Real
breakage is scattered, because it comes from unrelated edits. **A tidy pattern of failures is a
property of the checker.**

Had either been believed, the "fix" would have **broken working links to repair imaginary ones** —
a net loss delivered with a clean report and a passing exit code.

> **The habit:** when a check reports many failures at once, spend one command confirming the
> checker can *pass* — point it at something known-good and watch it succeed. That is the
> [armed-instrument rule](#-an-instrument-that-is-switched-off-looks-exactly-like-a-negative-result)
> applied to your own tooling rather than to the device.

**A citation is an instrument too.** The same audit carried two off-by-one line references, each
pointing at a plausible-looking neighbouring row — the kind of error that survives review precisely
because the wrong line still reads sensibly. Re-read a citation against the file *after* drafting,
not while.

## 🚫 The observer was making the signal

**The hardest confound of the day, and it came from our own tooling.** [M]

A speaker command was sent to a camera and a human reported hearing sound. It was recorded as a
confirmation — **twice**, and withdrawn twice.

| what was **sent** | what the human **heard** |
|---|---|
| three 1 kHz beeps + one 440 Hz tone. Nothing else — verified by reading the generator, not from memory | music, tones, **and a spoken phrase containing his own name** |

**Three sounds reported, one emitted.** At least two other sources were live in the same room: a
*different camera* whose speaker was being worked on in a parallel session, and — the
uncomfortable one — **the agents' own text-to-speech narration playing through the workstation
speakers a few metres away.**

> ### 🔑 Occurrence is not attribution. Verify **location**, not just that the signal happened.
>
> Every version of *"did you hear it?"*, and even *"what did you hear?"*, asks the wrong question.
> The right one is **"did it come from the camera, or from the computer?"** — and the cheap
> instrument is a person putting an ear next to the device.

**What made this genuinely hard is that the second claim looked airtight.** The reported phrase was
content that had *never been described to the listener* — apparently perfect unleakable evidence.
It was still wrong, because:

> **Unleaked content is necessary and not sufficient. Evidence has to be tied to the transmitter as
> well as to the receiver — what was sent, and when.** Nobody checked that the described sound was
> the emitted sound. It wasn't.

**Three fixes, all cheap, and they compose:**

1. **Enumerate the other sources first.** Before trusting a human observer, list everything in the
   room that can produce the signal you are looking for — **including your own tooling.** An agent
   narrating its progress out loud is an experimental contaminant when the experiment is "does this
   device make a noise."
2. **Anchor in time.** These cameras expose a monotonic uptime counter, which places a transmission
   to the second. Ask the observer to say *"now"*, and *"I heard beeps"* becomes *"I heard beeps
   inside the 40-second window in which beeps were transmitted"* — which an ambient source cannot
   fake.
3. **Do not let the operator brief the content.** Whoever relays "listen for X" has leaked the
   answer key. Have the transmitter choose a pattern, withhold it from the relay, and compare
   afterwards.

**The pattern-not-yes-no protocol worked and is why this was caught at all.** The observer
volunteered the word *"music"* before any briefing — and nobody hearing three beeps and a tone
calls that music. **The mismatch was visible in his own words.** A yes/no question would have
returned "yes" both times.

⚠️ **And note who made the error: the person enforcing this rule on everyone else, twice in one
hour.** That is the argument for the guard being **procedural rather than a matter of care.**
Nobody is careful enough to catch this reliably.

## 🚫 A grep for a name can land in a different subsystem entirely

`p2pcam` contains **two unrelated things called `userID`**, and the one you want has far *fewer*
hits than the one you don't. **[M] 2026-08-07**

| | strings | what it is |
|---|---|---|
| **provisioning** | `userid` (a `/setwifi` field), `userid=%d`, `ssid:%s; key:%s; userid:%d; bind_token:%s` | the **cloud account id** submitted at pairing |
| **session** | `getMatchUserID`, `NO_ILDE_USER!`, `new login userID = %d`, `del userID=%d UserInfo` | a **P2P session-slot index** — bookkeeping for connected clients |

**Grep `userid` and the session subsystem answers first.** Acting on it would put a session slot
index where an account id belongs — and the value would look entirely plausible.

**Two hardware cases in this repo have the same shape:**

* **`SmokeAlarm` and `CallKey` share GPIO 17** in `hardinfo.bin` — one pin, two names, and neither
  name warns you. Do not infer a fitted smoke alarm from the descriptor.
* **`hardinfo.bin` declares `ALarmLight` on GPIO 10 while `GET_FEATURE` reports
  `"AlarmLight":"No"`.** The *pin map* and the *feature map* are different artefacts and they
  disagree: the board has the pin, the unit does not offer the feature. ⚠️ **Treating one as
  settling the other caused a correct hypothesis to be retracted and then un-retracted.**

> **The habit: match on the number, the call site, or the artefact — never on the noun.** A string
> is not an identifier; it is a word that may be reused. And **check which artefact you are
> holding** before letting it overrule another one.

## 🚫 The pty corrupts binary reads four ways, and `stty -opost` does not fix it here

Reading a binary file over this firmware's `telnetd` corrupts it in **four** distinct ways: ONLCR,
IAC-doubling, **lossy TAB expansion** (`tab3` is on by default), and **line wrapping at the
terminal column**. A 617-line file came back as **619 lines with all 356 TABs gone**. **[M]**

🔴 **The documented mitigation does not apply on these cameras.** `stty -opost` returns
`Inappropriate ioctl for device` — stdin is not a tty on this telnetd — so it silently does
nothing. **Three of the four modes are unavoidable for any file containing the affected bytes**:
`devParam.dat` holds exactly one TAB and comes back **1005 bytes for a 1004-byte file.**

**What works:** hash at both ends and compare, or fetch via a per-byte `md5sum` oracle. A
**zero-block skip** makes that cheap enough to be routine — hash 64-byte blocks, compare against
the hash of 64 zero bytes, and fetch per-byte only the remainder. `extraParam.dat` is 4 non-zero
blocks of 80, so **256 bytes are fetched instead of 5120.**

✅ **RETRACTED: "the pty swallows NUL bytes."** That was a probe parsing its own command echo —
raw `cat` is byte-exact for NULs. The claim reached a write-up with supporting arithmetic before
a second party failed to reproduce it.

## Pre-flight for any measurement claim

Questions to answer **before a number becomes a fact**. Each was learned by producing the
corresponding artifact — all in one day, on one subsystem, by three people **who each caught it in
someone else and not in themselves.** That is why this is a checklist and not a caution:
**remembering demonstrably did not work.**

### Is the measurement valid?

1. **ONE VANTAGE.** Were all the numbers taken through the same client, path and code route?
   Combining an on-device measurement with one taken across the network is not a comparison.
   *(Face: a "fixed overhead" derived from a loopback total and a LAN total, then reported as
   corroboration — "earlier data agrees".)*

2. **THE FAILURE CASE, IN THE SAME SERIES.** A margin between a success measured one way and a
   failure measured another is not a margin. *(Face: a success/failure comparison that was quietly
   cross-vantage — one level below the fit that had already been withdrawn for exactly that.)*

3. **ADEQUATE SPAN.** Slope error goes as `2 × noise ÷ span`. Replication tightens the **noise**;
   only span constrains the **shape**. **Replication is not span**, and neither licenses
   extrapolation past the measured range. *(Face: a two-point fit 0.286 s apart whose slope was
   anywhere in `[1.01, 1.71]`, and which missed the far cluster by five times the noise.)*

4. **ONE VARIABLE.** If several things changed, a passing result attributes to none of them.
   *(Face: three simultaneous changes, the system started working, and the obvious cause was the
   wrong one — isolating it took deliberately rebuilding the broken configuration.)*

5. **AGREEMENT IS NOT REPLICATION.** Several analyses of *the same data* agreeing is **subset
   stability** — worth something, but not confirmation. Independent replication means new
   measurements. *(Face: three fits over overlapping data, reported as "three fits, one slope,
   therefore robust".)*

### Is the claim stated honestly?

* **NAME THE AXIS A HEDGE COVERS.** A caution on the wrong axis reads exactly like diligence and
  buys false confidence. *"Only three samples"* guards the **statistical** axis and says nothing
  about a **systematic** one — and more samples will never touch a systematic error.

* **SIGN THE ERROR.** *"This estimate is unreliable"* is half a warning. The useful half is **which
  way it fails and what it would talk you into.** An artifact arguing for caution costs far less
  than one arguing for confidence, and they are equally "uncertain." *(Face: a warning about
  direction that itself had the direction backwards, caught in review before it was committed.)*

* **RIGHT-BY-ACCIDENT IS NOT RIGHT.** A number reached by a method you would reject is not evidence;
  it is a coincidence you have not noticed yet. **Record the method, not just the value** — the two
  come apart only when a third measurement arrives.

* **RE-SCOPE, DON'T BIN.** When an inference is withdrawn, **the measurement under it usually
  survives.** Over-correction that destroys data is not the opposite of over-claiming — it is the
  same information loss from the other side. *(Face: a data point discarded along with the wrong
  reading of it, which turned out to be the only same-vantage pair available.)*

* **`unknown` IS A TYPE, NOT A WORKAROUND.** If an instrument has a blind region, a boolean was
  always the wrong shape. Naming the region **ends** the work; leaving it boolean turns a known
  limitation into a bug nobody can close, because someone will keep trying to tune a threshold into
  a range where no threshold exists.

> 🔑 **Deliberately NOT on this list: "prefer data you took yourself."** It was considered and
> rejected — it would have discouraged exactly the pooling that produced the best fit available.
> **The problem was never using someone else's numbers. It was not asking where they came from**,
> which gate 1 already covers.

### ⚠️ Check hardest where the result would be satisfying

Every other failure catalogued here came from **evidence being misread** — a mixed population, a
narrow span, a misattributed channel. **This one came from the shape of the story.**

**Worked case.** A count was being closed: *fifteen findings, none caught by its author.* One case
looked like an exception, and the exception was **written up and nearly published** — until it turned
out the "unprompted" catch had in fact been prompted, **by a question sitting in the author's own
outbox.**

🔑 ***"Fifteen findings, none by the author — except this one"* is a better story than *"fifteen,
none, including this one."* The better story was the false one.**

⚠️ **And narrative pressure has no error bar to inspect.** You can interrogate a number's
provenance, its span, its population. **You cannot interrogate the appeal of an ending** — it does
not present as evidence at all, so none of the gates above fire on it.

✅ **The only tell available is the satisfaction itself: if a conclusion would make a good closing
line, check it twice.** Not because good endings are false, but because **the pull toward them is a
mechanism rather than a lapse**, and it operates hardest exactly when the work is nearly done and
the appetite for one more check is lowest.

> ### 🔴 This section's own commit skipped the gate that every other one passed
>
> **Every diff in the session went to a second reader before landing. The commit adding this section
> did not** — content was appended after the gate returned, and it went in ungated. It was checked
> afterwards and was clean; **the outcome was fine and the process was not.**
>
> 🔑 **The step that got skipped is the one the paragraph above predicts will get skipped**, at the
> moment it predicts — last commit, pure prose, both parties closing, and *"it's only wording"*
> available as a reason. **Not a lapse in care: the section forecast this, about the commit that
> contains it.**
>
> ✅ *"The standard held for fifteen rounds and slipped on the sixteenth, exactly where the page said
> it would"* is a better record than *"the standard held"* — **an unbroken record reads as an
> advertisement.**

### ⚠️ …and the mirror: an ALARMING reading gets no free pass either

The rule above says *check hardest where the result would be satisfying.* **The same pull operates
with the opposite sign.**

**Worked case.** A timing observation — *the caller's wait saturates at a ceiling* — was published as
*"audio beyond that point is not played, so replies are cut off mid-sentence."* **It was reported
upward as a live product defect and reached the end user before it was disproved.** The device was
in fact still playing; **only the report saturates.**

🔑 **A serious-sounding finding is compelling in the same way a tidy ending is** — it feels urgent,
it feels like diligence to escalate it, **and neither feeling is evidence.** ⚠️ *"I didn't check the
alarming reading as hard as I'd have checked a reassuring one"* is the same bias with the sign
flipped, and it is the more expensive direction: **a false reassurance sits quietly; a false alarm
spends other people's attention immediately.**

✅ **And the same discipline applies to the correction.** *"No speech is lost"* became the
comfortable reading the moment the alarm was withdrawn — so it earns the scepticism the alarm should
have had. **What was actually established was narrower than the relief it produced.** 🔑 **Do not fix
an over-claim with an under-claim pointing the other way.**

> ### 🔴 The reviewer verified the arithmetic and not the SEMANTICS — and that made it worse
>
> The false alarm was flagged for a second reader, **and the second reader confirmed it** — checking
> the numbers, agreeing, and escalating the language to *"decisively."*
>
> **The arithmetic was correct. The question never asked was what the quantity measured.** The
> reading was the *caller's wait*, not *device occupancy* — and the floor argument needs the second.
>
> 🔴 **A second reader who agrees adds confidence without adding evidence. That is worse than no
> second reader, because the claim now travels with two names on it** and the next person has no
> reason to look again. ⚠️ **A reviewer who checks the arithmetic and not the semantics has ratified
> nothing and signalled everything.**
>
> ✅ **So the gate question is not "do these numbers add up" but "what are these numbers OF."** Every
> failure in this section reduces to the second question going unasked — cross-vantage, mixed
> populations, mixed clips, a saturating channel. **Four times, by the person who had named the
> failure mode three times already.**
>
> ### ⚠️ The tell that was sitting in the data: **repeated identical values ARE a saturation signature**
>
> | audio | reported |
> |---|---|
> | 4.0 s | 7.90 |
> | 5.0 s | **8.02** |
> | 6.0 s | **8.02** |
> | 12.0 s | **8.02** |
>
> **Three of four points identical to two decimals while the input varies 2.4×.** 🔑 **That is not
> three measurements of a constant — it is one measurement of a ceiling, repeated.** They carried
> **one bit** between them, and were treated as three independent data.
>
> ✅ **Generalisable check: if varying the input stops varying the output, you are measuring the
> instrument's limit, not the phenomenon.** Same family as *[a scan that finds nothing in a populated
> corpus](#-the-checker-is-code-too--and-an-ad-hoc-one-is-unverified-code-carrying-authority)* — **the
> data is telling you about the apparatus, and it reads exactly like a result.**

### 🔑 When the instrument is the bottleneck, look for a different OBSERVABLE

**A question you cannot answer with the instrument you reached for is a reason to look for a
different observable — not only for a better instrument.**

**Two worked cases, both of which had been declared to need an ear:**

| stuck on | what actually answered it |
|---|---|
| *is the audio truncated?* — two recordings failed, both measuring room noise, one printing a confident wrong answer | **how long is the device occupied?** — needed no audio at all |
| *is it slow playback or a silent hold?* — indistinguishable by listening | **how does the excess SCALE with clip length?** — the two predict different scaling |

🔑 **In both, the conclusion was reachable through a channel that wasn't blocked.** The ear was
unavailable and noisy; occupancy and scaling each constrained the same conclusion without it.

⚠️ **Limit, or this becomes "never fix your tools."** Sometimes the instrument genuinely is the
answer, and improving it is the right move. **The point is narrower: the instrument is one variable
among several, and it is the one people vary first — because it is the one they can see.** ✅ **Ask
what else would have to be true, and whether anything else is already measurable.**

⚠️ **Distinct from *[check for telemetry you are already emitting](audio-media.md#-the-fit-re-derived--and-requirement-3-is-now-met)*, which is a different move.** That one changes **where you look** for the
same observable. This one changes **what you measure.** Keeping them separate matters: they fail for
different reasons and they are found by different questions.

### ⚠️ An inconclusive test should DOWNGRADE a claim, not be routed around

**Worked case.** The right experiment was identified, run, and returned an inconclusive result — the
instrument turned out to be measuring the room. **A different measurement was then allowed to carry
the conclusion anyway.**

🔑 **An inconclusive result is information about your confidence, not an obstacle to it.** Routing
around it converts *"we don't know"* into *"we know by another path"* **while the original
uncertainty is still live** — and the replacement evidence rarely covers the same question, or the
first test would not have been chosen.

### ⚠️ A retraction that later earns a cause: the cause is a separate act, not a reward

When a retracted claim is later explained, it is tempting to read the sequence as *retracting
carefully tends to produce explanations.* **It does not.**

**Worked case.** Two retractions stood on their own evidence and would have stood unexplained
indefinitely. **The mechanism arrived because someone ran a wider measurement than either retraction
required** — a separate act, at a separate time, that could equally not have happened.

⚠️ **And the sequel makes the point twice: the "cause" was itself retracted a few hours later.**
🔑 **So the narrative *"we retracted honestly and were rewarded with understanding"* is available,
satisfying, and false.** Retracting well leaves you with **an honest gap** — which is the correct
outcome and the whole of it. **Anything that fills the gap is new work.**

> ## 🔑 The through-line: **a different reader, or a different mechanism. Attention is not a third option.**
>
> Across **fifteen findings** in one session, on two files, by three people — **every catch came
> from one of exactly two sources:**
>
> | source | example |
> |---|---|
> | **a different reader** | each person found the other's; **none found their own** |
> | **a different mechanism** | `strings` on a binary · running a scan repo-wide · one `ps` · a regression suite · a deliberate anchor check |
>
> 🔴 **Not one came from an author re-reading their own work more carefully.** Not one.
>
> ⚠️ **The honest limit on that claim, because it matters:** this is a sample of findings that
> *surfaced*. A defect caught by re-reading and quietly fixed **never enters the record** — so the
> evidence is biased against re-reading **by construction**, and the true rate is unknowable.
>
> ✅ **It is still actionable, for a reason the bias doesn't touch: you cannot plan around the
> invisible ones.** A remedy you cannot observe working is not a remedy you can rely on — and of the
> catches anyone *can* point to, **the split is fifteen to zero.**
>
> 🔑 **So "be careful" is retired here as a remedy, with evidence rather than as an aphorism.** Care
> is what makes you *run* the check and *ask* the second person. **It is the thing that invokes the
> two mechanisms, not a third mechanism of its own.**

> ✅ **And the reason to run these even when you are confident:** *cheap checks find things they
> were not looking for.* A scan for one leak found a different, real one; a request to verify a
> teammate's arithmetic exposed an error in the requester's own. **Most of a check's value is not in
> confirming the suspicion that prompted it.**

### 🔑 The shape most corrections actually take: **scope, not reversal**

Across the whole set above, **the mechanism was usually right and the claim was too broad.** Almost
nothing had to be reversed; nearly everything had to be **narrowed.**

| the claim | what was right | what was too broad |
|---|---|---|
| *"the API is exactly two endpoints"* | 4826 paths really did return 404 | that was a fact about **the wordlist** |
| *"there is no upload path"* | the search was competently run | it covered **one channel** |
| *"the mixer reports no controls"* | the tool reported truthfully | about **what it could load** |
| *"there is no runtime volume control"* | **both premises were true** | they described **the paths enumerated so far** |
| *"there was no heavy tail, only clip-mixing"* | the pooled spread *was* inflated | **one real excursion survived** the retraction |
| *"those plays were self-preceded"* | four of them were | **the cluster has eight** |
| *"the two signals are independently derived"* | they genuinely can disagree | via **transport**, not derivation |

⚠️ **This is why "was it wrong?" is the less useful question.** It usually wasn't. **Ask instead:
*over what range does this hold?*** — and write that range down beside the claim, because the claim
will otherwise be carried, correctly, into a place where it is false.

🔑 **And note the direction runs both ways.** *"No heavy tail"* was an **over-correction** — a
retraction that took a real observation with the artifact. **Over-narrowing destroys information as
effectively as over-claiming, and it feels like rigour while doing it.**

### 🔴 The scope error that runs the other way: **a systemic property mistaken for a local defect**

Every case above is a claim that was too **broad**. This one was too **narrow**, and it is more
dangerous, because the fix looks like progress.

**Worked case.** A real host octet was found embedded in an identifier in one source file — a true
positive, and precisely the vector this repo documents as *surviving an address scrub*. The
conclusion drawn was *"amend that line."*

**A whole-corpus check showed it was the repo's own convention:** **33 bare-octet occurrences across
8 files**, used throughout the docs as camera *nicknames*, with the network prefix genuinely scrubbed
everywhere — and the flagged instance the **least**-used of them.

🔴 **So amending the one line would have left 32 in place while making the repo *look* scrubbed.**
That is [this repo's documented failure mode](../CLAUDE.md) — *the scrub can succeed and the
disposal still fail* — and it was proposed by someone citing that same rule elsewhere the same hour.

> 🔑 **A partial fix that reads as complete is worse than no fix, because it retires the question.**
> No-fix leaves a visible problem; partial-fix leaves an invisible one **plus** the belief that it
> was handled.

✅ **The test that separates them: before fixing an instance, count the instances.** If the count is
large and consistent, you have found **a convention, not a defect** — and the decision is a policy
one, made once on the full inventory, not an edit made where you happened to be looking.

> ### ⚠️ But the count does not tell you *what* to do — only that the decision isn't local
>
> Two people ran the identical count over the identical corpus and drew **opposite, and both
> correct, conclusions:**
>
> | asking about | count of 33 means | so the action is |
> |---|---|---|
> | **the corpus** | this is an established convention | 🔵 **a policy decision** — in or out, once, on the full inventory |
> | **the detector** | a form it never matched | 🔴 **a rule gap** — the bare form is the one that survives a scrub |
>
> 🔑 **Same number, same files, different object under examination.** The count is a signal about
> **scope**, not a verdict about **action** — so having counted, the next question is *"what am I
> asking about?"*, and a reader who takes *"count first"* as *"the count decides"* will
> confidently do one of these two things while the other stays undone.

### ⚠️ Ask the same question of the INSTRUMENT: gate on the diff, inventory on the file

**A scan of a file and a scan of a diff answer different questions**, and both are correct for their
own purpose:

| scanning | answers | used for |
|---|---|---|
| the **diff** | *"does this change introduce anything?"* | **gating** a commit |
| the **file** | *"does this artifact contain anything?"* | **inventory** of what already exists |

🔴 **Reading one as the other mis-attributes pre-existing findings to your own new text** — and it
fails in the **quiet** direction: *"a warning I caused"* needs no action, while *"a warning about
already-published content"* belongs on someone's list. **This was gotten wrong twice in one session,
both times landing on the reading that required nothing.**

✅ **State which one you ran.** *"The file warns"* and *"my change warns"* are different sentences,
and only one of them is about you.

### 🔴 The checker is code too — and an ad-hoc one is unverified code carrying authority

**Worked case.** A one-off script was written to verify another person's cross-references. It
reported **two of them broken. Both were correct.** Three consecutive fixes to the checker each
produced a **fresh** false negative — a stripped leading character, a pattern that missed every
target nested inside a block, and a substitution that collapsed runs where the real system
substitutes one-for-one. **Three confident corrections, all against work that was right from the
start.**

🔴 **A false positive from a gate is worse-shaped than a miss.** A miss leaves a defect where it
was; **a false positive sends the gated party to edit correct work**, and spends their time and the
gate's credibility at once. **The gate's errors are not symmetric with the gated party's.**

> 🔑 **The informality that makes an ad-hoc check cheap is exactly what exempts it from review.**
> Shipped as a rule it would have been read, tested and argued with. Run once, by hand, to check
> somebody else, **it is the only unreviewed artifact in the room — and it is the one making
> judgements about everything else.**

⚠️ **Tell you can act on: a scan that finds NOTHING in a populated corpus is a failure report, not a
result.** The checker above found **0 of 68** targets and that was read as an answer. **Zero is the
signal that the instrument is broken** — the same case as a scanner that examines no files and
reports no findings.

### 🔴 Fixing a defect in one artifact does not inoculate you against it in the next

**The zero-results bug above had been found, understood and fixed — in a different tool, by the same
person, hours earlier.** It then reappeared in a hand-written check by its own author, who read
*"found nothing"* as a result for the second time that day.

🔑 **A lesson lands in the artifact you were editing, not in you.** It stays fixed *there*, and the
next thing you write starts clean of it. **So the defence has to travel with the class of work —
a checklist, a shared helper, a test — because it demonstrably does not travel with the person**,
even across a few hours, even when the person is the one who wrote the fix.

⚠️ This is the same finding as *[a repair that repeats the flaw it
repairs](#-the-scope-error-that-runs-the-other-way-a-systemic-property-mistaken-for-a-local-defect)*
seen from one step further out: **not just a fix carrying its own defect, but a fixed defect
recurring in the next unrelated thing its fixer builds.**

> ### ⚠️ Scope of that claim — it is demonstrated for FAR transfer only
>
> **What the evidence covers: a different artifact, a different task, hours later.** That is where
> the lesson failed to travel.
>
> ⚠️ **One near-transfer case in the same session went the other way** — same task, two rounds and
> minutes apart, where the person did apply the lesson. **That is where personal learning is
> expected to work, and it is not evidence against the finding.**
>
> 🔑 **So the claim is: do not RELY on a lesson crossing to unfamiliar material. It is not: personal
> learning never works.** Stated the stronger way, a reader discounts the whole thing on the first
> counterexample — and takes the actionable half down with it.
>
> ⚠️ **And do not read a mechanism into this yet.** The two cases differ in **two variables at once**
> — near/far *and* specific-action/pattern-recognition — so **one observation each side cannot
> separate them.** *(That is the one-variable gate, applied to a claim about ourselves.)*

> ### ⚠️ And a note on the evidence class this rests on: **self-report about one's own reasoning**
>
> The near-transfer case is known only through the actor's account of why they acted. 🔑 **That is
> the weakest evidence anywhere on this page** — it is produced by the same process that would
> produce a flattering account, and *"I learned from the earlier mistake"* is a comfortable
> conclusion.
>
> ✅ **The person who raised this was the actor, discounting their own testimony.** Which is the
> right move and also the only one available: **there is no external check on why someone did
> something.** A second reader catches a wrong number, a dead link, a leaked value — **they cannot
> catch a false account of a motive, because they have strictly less access than the person giving
> it.** ⚠️ **So weight behaviour you can observe over reasons you are told** — including when the
> reasons are your own.
>
> 🔴 **And do not read this as a fourth mechanism alongside the other three.** A different reader and
> a different mechanism are checks *someone else* performs. **This one depends on the actor
> volunteering evidence against their own interest** — a materially weaker guarantee than anything
> else on this page rests on.
>
> ### ✅ But the loop reaches further into this than it first appears — at a different layer
>
> ⚠️ **An earlier draft called this "the one place the loop cannot help." Too strong.** What a second
> party cannot do is **check whether an account of a motive is true** — they have strictly less
> access. ✅ **What they can do is ask whether that account is carrying more weight than its evidence
> class supports** — and that is a real check, performed from outside, on exactly this material.
>
> 🔑 **In the case above, that is the check that fired.** The actor's discount of their own testimony
> reads like unprompted self-scrutiny; **the observable fact is narrower — a direct question got an
> honest answer.** The clause was already written and already gated; **it came out because someone
> asked whether it was load-bearing.**
>
> ✅ **Which is the cheaper mechanism, and the reproducible one.** *"Is this claim resting on your own
> account of your own reasoning?"* is a question anyone can ask of anyone, **including of a person
> who would never have raised it themselves** — and it needs no introspective virtue to work.
>
> ⚠️ **The distinction matters:** written the other way, the page implies self-correction works on
> motives unprompted. **There is no evidence for that here** — only that being asked produced a
> straight answer.

### ⚠️ And a condition cannot be swept for — unlike a value

*"Write the condition at the point of action"* sits beside *"find every consumer of a discredited
input"*, and a reader will assume both have the same backstop. **They do not:**

| | canonical form? | mechanical sweep? |
|---|---|---|
| a **value** (`0.059`, an address) | ✅ yes | ✅ grep — imperfect, but real |
| a **condition** (*"…on a modern client"*) | ❌ it is prose | 🔴 **none** |

🔑 **So this rule has no review-time check at all — it is a write-time discipline or it is nothing.**
That is the reason to state it as a habit rather than a step: **there is no later pass that catches
a condition you left where you justified it instead of where it is used.**

⚠️ **Note this is the same instrument in both roles.** The whole-corpus check found the string *and*
established that it was conventional. **Two differently-scoped views produced two wrong conclusions;
one unscoped view corrected both.**

### ⚠️ Inferring the CAUSE from the SYMPTOM

**When an observation is consistent with two mechanisms, naming the wrong one still gets you a
correct prediction — and a false model.** The prediction is what you check; the model is what you
reason from next.

Two instances, on unrelated subject matter:

* *"They can disagree, therefore they are independently derived."* They can disagree because they
  **travel** differently, not because they are **computed** differently. A shared origin with
  separate transport produces exactly that symptom.
* *"The excursions are upward, occasional, and the right magnitude — therefore a serialisation
  collision."* A **real** serialisation mechanism existed and matched every symptom. **It still
  wasn't the cause** — the excursion had 400 s of idle before it.

✅ **The check: for each mechanism the symptom is consistent with, what ELSE would be true?** Then
go and look at that. Both cases above were settled by one query against data already held.

### ✅ Two signals of the same fact — and which kind you have

A tool that prints its findings **and** sets an exit status gives the operator a free check: a
nonzero count with a clean exit cannot both be true, so **a mis-measured status is caught by
disagreeing with the printed output** rather than by anyone noticing. ⚠️ **Do not derive either from
the other** — that reads as removing duplication and silently destroys the property.

**But be precise about which variant you have built:**

| | catches | cost |
|---|---|---|
| same fact, two **channels** | transmission & observation errors — a pipe returning the pager's status, CI swallowing the return code | **near zero** |
| same fact, two **derivations** | the above **plus logic errors** — the two can only agree by both being right | real, and rarely worth it |

✅ **Practice: emit the same fact through two channels wherever the cost is near zero; derive it
twice only where a wrong answer is expensive enough to pay for it.**

🔑 **This is the only mechanism here that works without a second person present.** It is not a weaker
reviewer — it is a **differently scoped** one: it catches solely what the artifact can represent, but
it catches that **every run, when nobody is looking.**

## See also

* [security.md](security.md) — what the write-probe did to a camera
* [provisioning.md](provisioning.md) — the `200`-means-parsed rule at the HTTP layer
* [ai-and-events.md](ai-and-events.md) — `DrwAck`, and "an established session is not an
  authorised session"
* [audio-media.md](audio-media.md) — the timing work these gates were learned on
