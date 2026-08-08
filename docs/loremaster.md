# The camera agent — `icamagent` + `loremaster`

A camera that documents itself. The work is split across two machines because
**one of them has 11 MB of RAM and the other has a GPU**, and pretending
otherwise produces either a useless agent or an unsafe network.

| | runs on | is | knows |
|---|---|---|---|
| **`icamagent`** | the camera, `:8088` | 187 KB static ARM binary | only this boot |
| **`loremaster`** | ubox0, `/opt/loremaster` | Python + a local LLM | every run ever made |

`loremaster` is **its own project** at `~/Projects/loremaster` — it is not
camera-specific. This page covers the camera side of the pairing.

`icamagent` measures and hosts the page. `loremaster` remembers and interprets,
then **POSTs the interpretation back so the device hosts the whole story**.

## 🔴 Every connection flows INWARD. This is the security property.

```
ubox0 ──GET  /api──▶ camera :8088     (VLAN10)
ubox0 ──POST /lore─▶ camera :8088     (VLAN10)
ubox0 ──POST────────▶ familiar :8091  (VLAN6, llama-server)
```

**The camera initiates nothing.** It was measured to have no route to VLAN6 at
all, and that was left in place rather than fixed.

The rejected alternative was a firewall rule letting the camera VLAN reach
the LLM host directly. It would have worked. It also would have granted
outbound access **from the least-trustworthy devices on the network** — units
that disclose their admin password to anyone who asks, unauthenticated
([`security.md`](security.md)) — **into the box holding the AI stack**. Reversing
the direction gets the same loop with none of that.

> ⚠️ The same reasoning killed a second convenience: ubox0 does **not** hold an
> SSH key to the cameras. Write-back is an HTTP POST whose entire power is
> *setting display text*. A compromise of ubox0 must not be a compromise of the
> fleet, and `/lore` must never grow the ability to run, write or configure
> anything without authentication arriving first.

## What "self-learning" actually means here — stated honestly

Not weight updates. The journal (`/opt/loremaster/journal.jsonl`) holds every
observation ever made; each run **diffs against the last** and puts the delta in
front of a model that can hold the history in context.

**The camera accumulates, the model interprets, and the journal is the only
reason tomorrow's run knows more than today's.** Lose the journal and the system
is memoryless again — it is the actual asset, not the code.

Fields that change every run (`uptime_s`, `loadavg`, `mem.available_kb`) are
excluded from the diff. They are real, and they would drown the signal.

## ⚠️ Suggest-and-log. Nothing proposed is executed.

The model is asked for **one** next probe plus what would confirm and refute it.
Nothing runs it. On a board where `4GCtrl` and `WifiCtrl` **share GPIO 9**, an
agent acting on a hallucination is an agent that severs its own network.

The prompt also carries an explicit prohibition list (`firmware.bin` under any
path, both IR-cut pins, GPIO 9, port 20202, filling `/home`). That is belt and
braces: the script cannot execute anything, but **a suggestion that reaches a
human's copy-paste is nearly as dangerous as one that auto-runs.**

Promotion from *suggested* to *automatic* should happen per-probe-type, after
that type has proven itself — never wholesale.

## 🔴 The empty-answer trap, caught on the first ever run

The model returned `content: ""` with `finish_reason: "length"` and **HTTP 200**.
It had spent all 1400 tokens inside `reasoning_content` — a field separate from
`content` — and never reached an answer.

**A truncated answer and a model with nothing to say are the same empty string.**
One is a bug and one is a result, and the transport reports success for both.
This is the repo's central lesson wearing new clothes: *a `200` means parsed, not
honoured.*

The fix is not just a bigger budget (now 6000). It is that **empty is never
treated as a result**: `finish_reason == "length"` triggers one retry at double
the budget, recorded in the journal as `healed`. Bounded at one — a model that
cannot answer in 2× its measured reasoning cost has a different problem, and an
unbounded retry loop against a shared GPU makes that problem worse.

## Running it

```sh
ssh ubox0 'cd /opt/loremaster && python3 loremaster.py'          # once
ssh ubox0 'cd /opt/loremaster && python3 loremaster.py -i 900'   # every 15 min
```

Site configuration lives in `/opt/loremaster/loremaster.env` (mode 600, never in
a repo). `LOREMASTER_DEVICES` is a comma-separated `host:port` list; it and
`LOREMASTER_LLM` have **no defaults and the process refuses to start without
them** — a default is the exact mechanism by which a real address reaches a repo
that later goes public.

**The poll interval has a hard floor of 300 s** — these units have one core, the
vendor app already owns most of it, and aggressive polling has driven cameras on
this fleet unresponsive. Snapshot GETs count as interference too.

## The curriculum, and why the order is a dependency chain

| phase | goal | why it must follow the last |
|---|---|---|
| **1 · software** | what is installed, and the invocation that works *here* | until you know what can RUN, every later probe is a guess about tooling |
| **2 · hardware** | what peripherals exist and how to operate them | you cannot drive a peripheral without knowing which tool touches it |
| **3 · optimise** | improve the firmware and software | you cannot improve what you have not baselined |
| **4 · self** | improve what the agent measures | "better" needs a measurement to be better *than* |

Phase 1 exists because of a measured miss: **the model's first-ever suggestion
was `v4l2-ctl`, which is not on this device.** It was reasoning about a generic
embedded Linux instead of this one.

Advancement requires **two consecutive `complete` verdicts**, because the cost of
advancing early is asymmetric — phase N+1 silently inherits every gap phase N
skipped. Phases 3 and 4 propose *changes* and stay gated behind
`LOREMASTER_ALLOW_PHASE`; the model cannot promote itself out of read-only work.

## Deploying a new `icamagent`

`make static` (both platforms — see [`../dev/README.md`](../dev/README.md) for
why static is mandatory), then push over SSH and relaunch with **`nohup`**:

```sh
cat build/icamagent | ssh -p 2222 -o PubkeyAcceptedKeyTypes=+ssh-rsa root@<cam> \
    'cat > /tmp/icamagent.new && chmod +x /tmp/icamagent.new'
# verify md5 on BOTH ends before swapping — a completed pipe is not proof
```

🔴 **`setsid` is not compiled into this BusyBox.** The obvious detach idiom fails
*after* the old process is killed, so the failure mode is **an agent that is
simply gone**. Use `nohup`. Verify by fetching `:8088` from another host after
the SSH session has closed — not by reading a pid.

## Related

- [`../dev/README.md`](../dev/README.md) — toolchains, the musl symlink trap, the
  `firmware.bin` shutdown trigger
- [`security.md`](security.md) — why the camera VLAN is isolated
- [`method.md`](method.md) — checks that pass while measuring the wrong thing
