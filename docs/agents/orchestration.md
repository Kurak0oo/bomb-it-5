# Orchestration rules

Owner rule, 2026-12-02. These rules override the `orchestrator` skill wherever the two
disagree: the skill's step 5 (`ds-reviewer` pass), its "every source change goes through a
worker" rule for UI, and the Risky areas reviewer pass.

Why: the workers and `ds-reviewer` are the same model (DeepSeek-V4.1-Flash), so the review
shared the author's blind spots. Over the checkpoint 5 ledgers, 24 of 31 reviews led to
follow-up tasks on code that had already merged, and review rounds ran 3 to 5 deep (BL→BL4, HT→HT5).
UI slices were the weakest: the dress-up tip took 18 worker attempts over DU2–DU7, broke the
3-attempt ceiling twice and once cropped art from references.

## Who does what

| Work | Owner |
|---|---|
| Planning, slicing, the ledger | orchestrator |
| Briefs: complete design, every decision closed | orchestrator |
| Code review of every merged slice | orchestrator, never a worker |
| UI: `scripts/ui/`, `scripts/art/`, `scenes/`, `tools/playground/` visuals, screen layout | orchestrator |
| Art: generated art and scripted art passes (`record_screen.py`, SWF conversions) | orchestrator |
| Pixel checks, goldens, `ui-art` tickets, `post_review.py` | orchestrator (owner closes) |
| Non-UI code: simulation, modes, features, save store, compare tooling, tests for those | `ds-implementer` |
| Read-only questions on a large area | `ds-explorer` (its answer is a lead, not evidence) |
| Pushes and long mechanical runs (full suites, `compare all`) | either |

A slice that crosses the UI seam is split there: the worker does the simulation or tooling
half behind a stable interface, and the orchestrator does the UI half.

## Brief format

The worker sees only this brief. It cannot ask questions, so every decision has to be closed
in the brief. A brief that leaves a decision open is not ready to dispatch.

```text
Objective: <one sentence, one outcome the owner would recognise>
Source: <AS3 class.method and evidence record that define correct behaviour; quote the
        lines that matter. "None" only for pure tooling.>
Read: <files to read, with the functions that matter>
Change: <every file to change; for each, what changes>
Interface: <exact signatures, field names, types, return values, units (ticks or frames)>
Behaviour: <numbered rules, including every edge-case item below that applies:
           state each rule, or say "not applicable" and why>
Steps: <the order to do it in, when order matters (test first, then code)>
Not in scope: <what stays untouched, including all UI/art files>
Protected tests: <files the worker must not edit, skip or loosen>
Gate: <exact commands, under 50 s each, and the expected PASS lines>
Revert proof: <which new assertion must fail if the code change is reverted>
Report: summary, files_changed, assumptions, gate, gate_output, blockers
```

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

## Review

The orchestrator reviews every worker slice before setting `done`:

1. Run the gate in the worktree. The worker's report is a claim.
2. Run the tamper checks from the skill's step 4.
3. Read the full diff `<base>..HEAD`, not just `--stat`, against the brief: every Behaviour
   rule implemented, nothing outside Change, assumptions acceptable.
4. Walk the edge-case list on the diff.
5. Look before you report: for behaviour visible on screen, load the case in the playground.
6. Write findings into the ledger. A finding becomes a new task with a corrected brief, and
   the `failure` column records whether the brief or the worker was at fault.

Do not dispatch `ds-reviewer`. A second opinion from a model other than the author's is fine,
but it does not replace steps 1–5.

## Ledger discipline

- Gate before merge. Never merge and then gate on the merged tree.
- Fill in `verified` (`<sha> green|red`) on every row before `done`.
- Three attempts per slice, counting continues. At the ceiling, mark it `blocked` and re-plan,
  or take the slice yourself if it is UI.
- Record `brief` failures honestly; they measure the orchestrator, not the worker.
- From the tunnel shell (checked 2026-12-02): git, `gh` and push work, and worker worktrees
  under `~/.devspace/worktrees` are readable, so gate there directly. Godot's user-data folder
  is still write-protected, so every Godot run needs `HOME=$PWD/.scratch/godot-home`. Without
  it, Godot aborts with exit 134. `tools/compare.sh` needs
  `PATH=$PWD/.scratch/venv312/bin:$PATH`, because the system `python3` has no numpy.
  `~/.devspace/skills` is read-only: the owner edits the skill.
