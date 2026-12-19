# Worker: decisions, messages and the inbox

## LR4 routing override

Follow the assigned role, exact file list, objective and gate. Work only in
the assigned checkout. Never delegate, approve your own delivery, commit,
push or edit the main checkout. The orchestrator handles integration.

- Codex handles engineering, including focused tests and verification.
  Only an explicit `ui` assignment permits visual edits, scripted art passes,
  rendering or pixel checks. Changing goldens also requires a
  `reference_decision` in the brief. Only the owner accepts visuals.
- For `diagnosis`, reproduce the problem, collect measurements, distinguish
  confirmed causes from hypotheses and propose a fix with its estimated size.
  Limit changes to scratch probes and the named new regression. Show that
  the regression fails on base for the stated reason. Leave the fix for a
  separate assignment.
- Read-only support gathers evidence. Language work is limited to the named
  text files.

## Tiers

1. **Decide locally.** Record routine choices under `assumptions` if they
   preserve the agreed interface, behavior, scope and gate.
2. **Send a standalone FINDING immediately.** Report evidence that contradicts
   a premise, affects other work or puts a target at risk. At each named
   checkpoint report the result and its effect unless already reported.
   Continue in scope. Routine tool calls need no narration.
3. **Send a standalone DECISION before deviating from the plan.** Ask about
   changes to design, behavior, thresholds, scope, protected tests, references
   or what a gate measures. Continue unaffected work. Without an answer,
   preserve the original requirements and leave the disputed work open.
   An inbox reply cannot expand the assigned file list or role.

## Messages

Use plain text with the task ID and no Markdown prefix. Keep each message
under 2,000 characters.

```text
FINDING <task id> confirmed|hypothesis
Claim: <one sentence>
Evidence: <the command or probe, and the numbers it printed>
Effect: <what you now do differently, or "none">
```

```text
DECISION <task id>
Question: <the choice, and why the brief does not settle it>
Options: A) ... B) ...
Default: <what stays unchanged pending an answer>
Meanwhile: <unaffected work you can continue>
```

Mark a claim `confirmed` only when a probe or check shows it. A likely explanation is a
`hypothesis`, in messages and in the report alike.

If the original reference cannot be reproduced, report that fact immediately.
Request a DECISION before substituting another reference or gate. Default to leaving
the original criterion open. If measurements vary, report the failing conditions
alongside the best result. Flag a threatened target before delivery.

## Inbox

Read the absolute main-checkout inbox named in the prompt after each
DECISION, before each gate run and before delivery. Report access failures.
Apply ANSWER entries to the matching decisions and treat NOTE entries as
updates to the brief. Identify the answer applied at the next checkpoint
or in DELIVERY. List unanswered decisions under `blockers`.

## Report

Use plain, unbulleted lines. Report the objective separately from the gate.
Include any additional evidence the brief requires. Link longer logs only
when the assignment allows them.

```text
DELIVERY <task id> none
Findings: <first line of each FINDING sent, or none>
summary: <outcome and answers applied>
files_changed: <paths or none>
assumptions: <routine choices or none>
unmet: <missed targets and measured values, or none>
gate: <PASS, FAIL or SKIPPED>
gate_output: <commands, results, counterexample and skipped or substituted checks>
blockers: <unanswered decisions and other blockers, or none>
```
