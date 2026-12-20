# Orchestration rules

## LR4.3 routing override

Use LR4.3 for new assignments. These rules override conflicting skill instructions.
Keep existing turns on their original protocol and preserve their ledger and outcomes.
One controller owns each family. Keep its state local under `.scratch/lr4/`.

### Recover the session

From the main checkout, use `/Users/eiji/.devspace/cooperation/projectstar-v4/ds-loop`
for the commands below. Run `bootstrap` on startup, reconnect, compaction, transfer
or a change of checkout, HEAD or rules. Read the returned instructions and the
files in `read_first`. Reconcile open turns, worktrees, attempts, inboxes and
reviews. Check legacy work separately. Resolve pending questions and ambiguous
launches before dispatch. Uncommitted rules block dispatch.

### Assign work

- The orchestrator owns requirements, design, implementation and test plans,
  scope decisions, independent review and integration. It delegates engineering.
- Native DevSpace Codex handles implementation, tests, debugging, diagnosis,
  optimization and verification. Use the `ui` role for visual work, including
  layout, art passes, rendering, goldens and pixel checks. Changing a golden
  requires an explicit `reference_decision`. Only the owner accepts visuals.
- Use DeepSeek `support` for independent local inventories, log filtering,
  file maps and factual extraction. Verify cited evidence. Codex owns research,
  external search, source evaluation and conclusions, even for text-only work.
  For mixed tasks pass checked facts to Codex for analysis and measurement.
  Use the language role for writing and translation, currently via Codex.
  Native Codex may independently use ds_assist to parallelize read-only
  evidence gathering. Only the parent may use these tools. A separate
  support assignment still counts as an attempt. Internal assistants have
  no worktree, write access, downstream delegation or independent approval.
  Keep the parent accountable for the evidence, decisions and final gate.
  Omit `assist` for autonomy. Set `"assist":false` for a solo native run.
- Bundle a change and its test, a reproduction and its measurement, or related
  edits to one interface. Use optional `units` for separate outcomes, each
  with an ID, outcome and gate. Select low effort for routine probes or edits
  when appropriate. Skip extra workers for trivial or tightly coupled lookups.

### Plan and dispatch

Use the example from `bootstrap`. Supply `id`, `family`, `role`, a short `objective`,
exact source `files`, relative `scratch` names, `protected` paths and a structured
`gate`. Read-only support may omit the gate. Specify exact `commands`, a `pass`
condition and `produces` paths for each gate. Use
`[]` for no required output files. Each deliverable must match a source file or
`.scratch/<ID>/<declared name>` in the worker checkout. Include optional
context, counterexamples or checkpoints when useful.

Set thresholds against the dispatch base or name the unmerged dependency.
Routing hints are advisory. A report alone does not make research a support job.

Give each follow-up a fresh ID. The controller counts attempts by family.
Include `split_reason` for another Codex assignment in that family. Stop at
three attempts and re-plan with the owner. Usage never blocks dispatch.

- For an unknown cause, assign Codex `diagnosis`. Limit changes to scratch probes
  and any named new regression. Show that regression fails on base as expected.
  Return a reproduction, measurements, confidence and a sized proposal. Plan
  the fix separately.
- For performance, specify representative load, paired base and candidate runs,
  repeats and the absolute target. Avoid competing heavy checks. Report relative
  improvement and absolute compliance separately. For tooling, test real inputs
  alongside fixtures.

Run `plan FILE`, then `show ID`. Inspect the rendered LR4.3 prompt, full worker
contract, role, base, scope, absolute inbox and gate. Run `dispatch ID` once.

- Omit `transport` for native Codex. Dispatch starts the worker directly.
  Confirm agent, turn and worktree via `status`. No family runner is needed.
- For support, leave files and scratch empty. Dispatch starts ds-explorer
  through DevSpace read-only in the main checkout. Status follows its turn.
  Only an explicitly authorized `"transport":"cli"` Codex fallback queues.
  Reconcile the original task before fallback. Never change providers silently.

### While workers run

`status` groups assistants under their parent. `assistants ID` shows evidence
and individual run IDs. Use `usage ID` on the Mac for separate token counters
after completion. Inspect warnings and keep the parent checkout until child
turns finish. Assistance never adds a mandatory review or budget step.

Run `status` and `pending` each working turn, at checkpoints and at least every
300 seconds during active supervision. Reconcile missing events, warnings or
uncertain terminal state with the actual agent and turn before acting.
Never resubmit an ambiguous launch or manually continue a controller-owned turn.

- **FINDING** — Evaluate the evidence and update affected plans. Record confirmed
  cross-task risks in Hazards with the source task. Keep hypotheses labelled.
- **DECISION** — Read the pending number and use `answer ID NUMBER "choice and reason"`.
  Verify the worker applied the inbox answer at the next checkpoint or delivery.
- **Failure** — Inspect the worktree and preserve partial progress. Distinguish
  infrastructure failures from brief, instruction, implementation or gate defects.
  Record the earliest supported cause and reassess the plan before a follow-up.

### Review and integration

1. Use `review ID` to inspect the full candidate patch, file scope, protected
   tests, scratch snapshot, messages and pending decisions. Rerun the gate
   on the exact candidate. Review relevant assumptions and counterexamples.
   Record gate and objective per unit. The orchestrator reviews when its
   model differs from the author. Otherwise obtain a different-model review.
2. Check independent proof of the objective and every assigned gate before
   `approve ID FILE`. Overriding a delivered `gate: FAIL` requires a written
   `gate_override` explaining the evidence and any outstanding verification.
   A skipped check, substitute reference, changed benchmark
   or unresolved assumption leaves the affected claim open. For UI inspect
   the exact failing state against the original, including non-default outfits.
3. Keep approval separate from permission to integrate. After authorized
   integration, use `accept ID SHA` with the actual integration commit on the
   approved base or a descendant with the unchanged reviewed patch. Use
   `none` only for unchanged evidence. If status shows `integration: rebased`,
   rerun the gate on the merged HEAD even when smoke was omitted. Record
   `smoke ID pass|fail "evidence"` for rebased or smoke-requested work before
   the next merge. Changed patches need a fresh review attempt.
4. At review keep [environment facts](env-facts.md) short and current.
   Add confirmed reusable findings and remove obsolete ones. The controller
   snapshots them at plan time. Commit updates with normal documentation work.
   Optionally audit delegation via `audit ID FILE` and record
   confirmed decisions. A routing audit cannot satisfy code review. Leave
   visual acceptance and UI ticket closure to the owner.

### Edge-case list

Check applicable items against the actual diff.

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

### Mac test environment

Godot may write to `~/Library/Application Support/Godot`. Plain headless runs
do not require a substitute `HOME`. For `tools/compare.sh`, use the project's
`.scratch/venv312/bin` on `PATH` for NumPy. Check that required local assets
and dependencies are available in the candidate environment before reporting a pass.
