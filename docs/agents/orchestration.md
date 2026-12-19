# Orchestration rules

## LR4 routing override

For LR4 sessions this section supersedes conflicting LR3 and skill instructions.
One controller owns a family. On startup, reconnect, compaction or controller
transfer run the installed Projectstar v4 ds-loop bootstrap from the main
checkout. Read the project rules, reconcile open turns, answers and review
state with actual execution, and resolve pending questions before new work.
Run status on each working turn. Reload on rule or checkout change.

* Reserve design, implementation plan, test strategy, decisions, review and
  integration for the orchestrator. No self engineering. The owner confirms UI.
* All engineering including UI, layout, art passes, tests, debugging, diagnosis,
  profiling and verification runs goes to Codex. DeepSeek ds-explorer is
  read-only support. Route writing and translation to the language role
  (Codex initially). Keep coupled proof with the change. For eligible work
  compare separate dispatch against bundling with a compatible assignment.
* Use plan and dispatch for new units. Preserve stable IDs, exact allowed
  paths, protected tests, base, counterexample, checkpoint, objective and gate.
  Use a fresh ID per follow-up under the same family. Count prior attempts.
  At three attempts stop and re-plan with the owner. Never switch providers
  silently. LR4 state lives under .scratch/lr4 in the main checkout. Keep it
  local. Preserve the ledger and LR3 outcomes without relabelling old work.
* Monitor pending decisions, findings and failures at least every 300 seconds
  while supervising. Use answer for a pending question. Check that the answer
  was applied. Missing events or terminal state require reconciliation.
* Review the exact candidate diff and evidence with a different model from
  the author before integration. Require a clean gate and objective proof.
  An independent routing audit does not replace review. Record confirmed
  cross-task hazards and decisions. Keep technical integration, smoke tests
  and owner acceptance separate. No automatic issue closure.

Project rules take precedence over the generic skill. On resume, reconcile the ledger
with live turns, saved briefs, worktrees and unanswered decisions before dispatching again.

Why: the workers and `ds-reviewer` are the same model (DeepSeek-V4.1-Flash), so the review
shared the author's blind spots. Over the checkpoint 5 ledgers, 24 of 31 reviews led to
follow-up tasks on code that had already merged, and review rounds ran 3 to 5 deep (BL→BL4, HT→HT5).
UI slices were the weakest: the dress-up tip took 18 worker attempts over DU2–DU7, broke the
3-attempt ceiling twice and once cropped art from references.

## Who does what

| Work | Owner |
|---|---|
| Planning, slicing, the ledger | orchestrator |
| Briefs: design, acceptance criteria and known decisions | orchestrator |
| Code review of every merged slice | orchestrator, never a worker |
| UI: `scripts/ui/`, `scripts/art/`, `scenes/`, `tools/playground/` visuals, screen layout | orchestrator |
| Art: generated art and scripted art passes (`record_screen.py`, SWF conversions) | orchestrator |
| Pixel checks, goldens, visual acceptance of `ui-art` tickets, `post_review.py` | orchestrator (owner closes) |
| Non-UI implementation and related tests | choose `self` or `ds-implementer` below |
| One unresolved technical cause | `ds-diagnoser` for a bounded probe, orchestrator for design decisions |
| Read-only questions on a large area | `ds-explorer` (its answer is a lead, not evidence) |
| Pushes and mechanical runs (full suites, nonvisual comparisons) | either |

## Choose the owner before writing a brief

Before choosing an owner, break every ticket, including UI work and takeovers, into
the smallest independently verifiable units. For each, name its input or stable
interface, one observable outcome and a check that would catch a wrong result.
Stop splitting when the parts need the same decision or cannot be checked separately.
Keep a change and its focused test together unless the test independently establishes
the contract on base.

On UI tickets check for pure helpers, fixture data, nonvisual regressions and
mechanical runs. Keep visual thresholds, rendering and acceptance local. A single
consumer or shared file does not prove coupling. Use separate helpers or sequential edits.

Apply steps 1–4 to each unit. Record the owner and reason on the ledger and the
unit details in LR3. Revisit on scope change, a failed premise or a takeover.
Keep the original family and attempt count. Splitting does not bypass the attempt
ceiling. At the ceiling follow the blocked/re-plan rule before any new dispatch.

1. Keep visual or semantic judgment with the orchestrator. Split mixed tasks at a stable
   interface. Naming a UI file or a rendering command never transfers ownership (DU1, DU3).
2. If the cause is unknown, isolate the smallest discriminating probe. Use a diagnosis
   brief for independent investigation. The orchestrator settles architectural choices
   before implementation. Use an explorer only for a specific read-only question.
3. Compare direct work including independent review with briefing, context transfer,
   review, integration and likely rework. Use `self` for a bounded change when direct work
   costs less, regardless of line count. Record the gate and different-model reviewer.
   If independent review is unavailable, delegate a well-defined implementation or leave
   review pending. Never approve your own change.
4. Delegate when the worker can finish independently behind a stable interface and a
   cheap check can distinguish success from failure. Useful parallel work strengthens
   the case. If you would need to repeat the investigation to review it, narrow the task
   or keep it. Avoid dispatch just to occupy a slot.

Give one primary outcome per assignment. Keep the implementation, focused regression
test and its proof together. Separate open-ended diagnosis from fixing, and standalone
benchmarking from optimization. For a measurement-only assignment use the diagnoser
when a named failing check is appropriate, otherwise run it yourself. The orchestrator
always owns acceptance. Do not split coupled steps just to create more turns.

## LR3 protocol tracking

Start each new worker prompt (including explorer questions) with a standalone
`Protocol: LR3` line. Keep that original line in continuations. For a task begun
before LR3, keep the previous protocol and never label its continuation LR3.
Record the version, owner and reason on the ledger row. A version marks the
intended process. It does not guarantee the worker followed it.

On dispatch or direct start append a one-line JSON record to the main checkout's
`.devspace/loop-outcomes.jsonl`. Use the actual agent ID for delegated work.
For direct work use a unique `self:<family>:<task>` key. At review append the
complete updated record with that same key. Preserve earlier records. Example:

```json
{"key":"self:sample:S1","task":"S1","family":"sample","protocol":"LR3","start":"2026-12-14T15:00:00Z","reason":"Bounded edit with cheaper direct review","review":"pending"}
{"key":"agt_EXAMPLE","reason":"Independent regression behind a stable API","review":"accepted","gate":"pass","objective":"met","first_pass":true,"evidence":"reviewer and gate log path","merge":"actual SHA","answers":{"trn_EXAMPLE:42":"2026-12-14T15:10:00Z"}}
```

Use actual UTC times and references. Log each inbox answer against the decision's
`turn:sequence` as you send it. At review distinguish gate (pass/fail/unknown),
objective (met/unmet/partial/unknown), review (accepted/rejected/pending) and merge.
Include evidence and any failure `cause`. Set `first_pass` only when known. Count
corrections against first pass, not transport resumes that changed no work.
Record `units` once, before implementation, on the actual owner's row. Omit unchanged
units on review. Update only changed or discovered units by stable ID in `unit_updates`.
Each unit has `id`, `outcome`, `gate`, `fit` and one short `reason`.

1. Decide feasibility first. Reserve UI, art and acceptance (`reserved`). Can a
   worker prove a result from fixed inputs with a fixture or isolated check?
   If yes use `eligible`, even for trivial work. Otherwise use `coupled` and name
   the shared decision or dependency.
2. For eligible work compare briefing, integration and review against direct effort
   and parallel benefit. Delegate if worthwhile. For retained eligible work set
   `worth` true or false when known. Use the reason for the tradeoff. Omit if unknown.

LR3 queues retained coupled and eligible work for separate review. No second
justification or repeated plan is needed from the orchestrator.
See [LR3 reporting](../../tools/agents/LR3.md) for coverage and comparison rules.

## Brief format

Save each dispatch and continuation in `.devspace/briefs/<id>.md` with attempt boundaries.
Complete the design for implementation. Label unresolved questions in a diagnosis.
For both, append the **full text** of [worker.md](worker.md) to the outgoing prompt,
including continuations. Inspect the rendered prompt for the contract, correct absolute
inbox path, scope and gate. A profile or link alone does not establish receipt.
If behavior diverges, check the actual saved turn prompt before assigning fault.

```text
Protocol: LR3
ID: <unique task id>   Family: <feature family>   Type: implement | diagnose
Unit: <stable LR3 unit ID and interface>
Objective: <one sentence, one outcome the owner would recognise>
Source: <AS3 class.method and evidence record that define correct behaviour; quote the
        lines that matter. "None" only for pure tooling.>
Known: <facts, each with its source (probe, check, commit); the ledger's relevant Hazards>
Hypotheses: <claims to test, each with who proposed it; "none">
Read: <files to read, with the functions that matter>
Change: <every file to change; for each, what changes>
Interface: <exact signatures, field names, types, return values, units (ticks or frames)>
Behaviour: <numbered rules, including every edge-case item below that applies:
           state each rule, or say "not applicable" and why>
Steps: <the order to do it in, when order matters (test first, then code)>
Not in scope: <what stays untouched, including all UI/art files>
Protected tests: <files the worker must not edit, skip or loosen>
Counterexample: <one real input or state that must fail if the premise or fix is wrong>
Checkpoint: <first observation that could change the plan, or none for routine work>
Gate: <exact commands, under 50 s each, and the expected PASS lines>
Revert proof: <which new assertion must fail if the code change is reverted>
Inbox: <main checkout>/.scratch/inbox/<id>.md
Report: DELIVERY, summary, files_changed, assumptions, unmet, gate, gate_output, blockers
```

For performance, specify representative load, repeat count, paired base and candidate
runs and the absolute threshold. Avoid competing heavy checks. A relative speedup
does not prove the target was met (HC5). For tooling, include a real input alongside
fixtures, such as a direct commit with no merge and a ledger note between rows (LR1).

### Diagnose briefs

Use `Type: diagnose` when the cause is unknown or the requirements depend on real data
(performance, memory, real-screen data). The deliverable is evidence, not a fix: a
reproduction, the probes, the cause marked `confirmed` or `hypothesis`, measured numbers, and
a proposed fix with its size. Change is limited to probes under `.scratch/` and a new check;
the gate is that check failing on `base` for the stated reason. You then decide who writes the
fix. Dispatch diagnose briefs to `ds-diagnoser`.

### Edge-case list

These are the review findings that recurred in the ledgers. Each brief's Behaviour section
answers every item that applies:

1. **Lifecycle:** what is created, who frees it, what happens on scene change, retry, quit and
   exit (W13, HT5).
2. **Timeouts and failure:** what happens when a load, parse or capture never finishes or
   fails; watchdog length; whether late results are used or dropped (HT2–HT5, DX4).
3. **Tick order:** which tick an input, release or callback lands on, and same-tick ordering
   against other commands (WK2, WK3, BL).
4. **Seams:** state crosses `command_boundary.gd` and the round snapshot only; name the field
   (WK3).
5. **Bounds:** caps on caches, pinned memory and failure lists (BL3, BL4).
6. **All modes and sets:** whether the rule applies to every mode or only the one named; quote
   the AS3 condition (S1→S1b).
7. **Test strength:** new assertions fail on revert; skips are not counted as passes (BL2, T13).

## While workers run

Each `devspace agents wait --timeout 300` round also reads the workers' typed messages:

```bash
devspace agents events <agent-id> --turn <turn-id> --json | python3 -c 'import sys,json; [print(e.get("seq"), e["at"][11:16], e["text"]) for e in json.load(sys.stdin)["events"] if e["type"]=="message" and e.get("text","").lstrip().startswith(("FINDING","DECISION"))]'
```

Check terminal status each round. Record the last processed event per turn and deduplicate
on resume. A missing checkpoint or dropped event means unknown. Inspect the available
report or worktree before drawing conclusions. The wait interval is for polling only.

- FINDING: log it on the row. Add one that reaches other code to Hazards. Start any work it
  unblocks.
- DECISION: append `ANSWER <id>: <option and reason>` to the named inbox. Confirm the
  next checkpoint or delivery reflects the answer. Preserve earlier entries.
- When your own work changes a fact a running worker relies on, write `NOTE <id>: <fact>` to
  its inbox; stop the worker if the fact invalidates its direction.

`devspace agents events` cuts each message at 2,000 characters; read a full DELIVERY with
`devspace agents show <id>`. `devspace agents continue` cannot reach a running turn: it fails with `AGENT_CONFLICT`
(checked 2026-12-10). The inbox file is the only channel to a running worker; workers read it
before each gate run and before reporting.

On a failed turn update status, inspect committed and uncommitted work and preserve
useful progress. Classify connection failures as infrastructure. Reassess ownership
before continuing a terminal turn. Follow the family limit below.

## Review

The orchestrator reviews every worker slice before setting `done`:

1. Run the gate in the worktree. The worker's report is a claim.
2. Run the tamper checks from the skill's step 5.
3. Read the full diff `<base>..HEAD`, not just `--stat`, against the brief: every Behaviour
   rule implemented, nothing outside Change.
4. Sort every assumption: accept, reject or escalate, written on the row. An assumption that
   changes a benchmark, a target, a Behaviour rule or a prescribed design makes the slice red,
   whatever `blockers` says (HS1d merged one; it became HS1g). Unmet targets stay open on the
   row; merging does not meet them.
5. Walk the edge-case list on the diff.
6. Record command results, objective met or unmet, and merge disposition separately.
   Check the counterexample. A skipped check, substitute reference or changed measurement
   leaves the original claim open until explicitly resolved. For UI inspect the exact
   failing state against the original, including non-default outfits (DU3). The owner closes UI.
7. Record the evidence and earliest failure in the ledger. Distinguish a bad brief,
   missing instructions, implementation defect, inadequate gate and infrastructure failure.
   Leave uncertain causes as hypotheses. Reassess the route before any follow-up.

For `self`, record the independent different-model review and gate before marking done.
Do not dispatch `ds-reviewer`. A second opinion from a model other than the author's is fine,
but it does not replace steps 1–6.

## Ledger discipline

- Gate before merge. Never merge and then gate on the merged tree.
- Fill in `verified` (`<sha> green|red`) on every row before `done`. The cell starts with the
  merged sha; earlier attempts follow it (`tools/agents/loop_report.py` reads the first sha).
- Three attempts per feature family, counting continues and follow-up slices (StateImage ran
  seven rounds as separate ids). At the ceiling, mark it `blocked` and re-plan, or take it
  yourself if it is UI. The ledger carries a `family` column after `id`.
- Ids are unique across the ledger. Update a row when its work merges, stops or fails.
- A cause is `hypothesis (<who>)` until a probe confirms it, in the `failure` column and in
  briefs (HS2's "looks like" art timing became HS2c's premise and was wrong).
- The ledger opens with **Hazards**: findings that reach beyond one slice, each with its source
  row. Copy the relevant ones into each brief's Known.
- Record `brief` failures honestly; they measure the orchestrator, not the worker.
- From the tunnel shell (checked 2026-12-02): git, `gh` and push work, and worker worktrees
  under `~/.devspace/worktrees` are readable, so gate there directly. Godot may write
  `~/Library/Application Support/Godot`, so a plain headless run no longer needs a substitute
  `HOME`. `tools/compare.sh` needs `PATH=$PWD/.scratch/venv312/bin:$PATH`, because the system
  `python3` has no numpy. `~/.devspace/skills` is read-only: the owner edits the skill.
