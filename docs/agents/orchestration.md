# Orchestration rules

## LR4 routing override

Use LR4 for new assignments. These rules override conflicting skill instructions.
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
- Use DeepSeek `ds-explorer` for read-only evidence. Verify leads before relying
  on them. Use the language role for writing and translation, currently via Codex.
  Workers never delegate.
- Define the smallest independently verifiable units. Give each a stable ID,
  outcome, gate, fit and reason. Bundle coupled work with its proof. For eligible
  units compare the cost of a separate dispatch with bundling related work.
  Use one focused outcome per assignment and avoid overlapping writes.

### Plan and dispatch

Use the JSON example from `bootstrap`. Include the family, prior attempts, exact
allowed files, protected tests, interface, relevant source evidence and hazards,
hypotheses, counterexample, checkpoint and exact gate with expected results.
Identify the first observation that could change the plan. Use a fresh ID for
each follow-up in the same family. At three attempts stop and re-plan with the owner.

- For an unknown cause, assign Codex `diagnosis`. Limit changes to scratch probes
  and the named new regression. Show it fails on base for the intended reason.
  Return a reproduction, measurements, confidence and a sized proposal. Plan
  the fix separately.
- For performance, specify representative load, paired base and candidate runs,
  repeats and the absolute target. Avoid competing heavy checks. Report relative
  improvement and absolute compliance separately. For tooling, test real inputs
  alongside fixtures.

Run `plan FILE`, then `show ID`. Inspect the rendered LR4 prompt, full worker
contract, role, base, scope, absolute inbox and gate. Run `dispatch ID` once.

- Omit `transport` for native Codex. Dispatch starts the worker directly.
  Confirm agent, turn and worktree via `status`. No family runner is needed.
- Read-only support and explicitly authorized `"transport":"cli"` fallback use
  the queue. Follow the installed `WEB.md` pickup instructions. Reconcile the
  original task before a fallback plan. Never change providers silently.

### While workers run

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
   tests, messages, assumptions and pending decisions. Have Codex verify the
   exact candidate in the returned checkout. Check the counterexample and
   applicable edge cases. Require review by a different model from the author.
2. Require a passing gate and independent proof of the objective before
   `approve ID FILE`. A skipped check, substitute reference, changed benchmark
   or unresolved assumption leaves the affected claim open. For UI inspect
   the exact failing state against the original, including non-default outfits.
3. Keep approval separate from permission to integrate. After authorized
   integration, use `accept ID SHA` with the actual integration commit on the
   approved base. Use `none` only for unchanged evidence. Have Codex run
   post-merge checks and record `smoke ID pass|fail "evidence"`.
4. Preserve independent delegation audits via `audit ID FILE` and record
   confirmed decisions. A routing audit cannot satisfy code review. Leave
   visual acceptance and UI ticket closure to the owner.

### Edge-case list

Address each applicable item in the plan and verify it against the diff.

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
