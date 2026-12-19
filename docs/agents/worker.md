# Worker: decisions, messages and the inbox

## LR4 routing override

For Protocol LR4 this section supersedes conflicting UI restrictions below
and in AGENTS.md. Follow the supplied role, exact file list and gate. Codex
owns engineering. Only an explicit ui assignment permits visual editing,
rendering or pixel verification. Changes to goldens require an explicit
reference decision in the brief. No worker approves UI or its own delivery.
Read-only support gathers evidence only. Language work is limited to the
named text files. Diagnosis returns evidence and a sized proposal, with
only the named new regression and scratch probes. No worker can delegate.
Send findings immediately. Ask before changing design, behavior, threshold,
scope, protected tests or evidence. Without an answer keep disputed work
open. Use the main-checkout inbox supplied in the prompt. Report actual
outcome separately from command status. Do not commit or push. The controller
handles integration. Use none for the delivery SHA when uncommitted.

You work alone from a brief. The orchestrator sees only the text you write, and reads it
while you work. Sort every problem you meet into one of three tiers. The test: **would the
orchestrator write a different brief if it knew this?** If yes, it is tier 2 or 3.

## One outcome

Work on the assigned outcome and its proof. An implementation includes its focused
tests. A diagnosis ends with reproduction, measurements, cause and a sized proposal.
Write only scratch probes and the named failing check for a diagnosis. Do not turn it
into a fix. Leave UI, scripted art, goldens and pixel checks to the orchestrator even
if named. Flag a conflicting assignment immediately and leave that portion untouched.

A UI ticket may contain a separate nonvisual assignment. Work only on the named
interface and its objective checks, such as a pure helper or save-data fixture.
If the gate needs rendering, visual judgment or a change outside that interface,
send a DECISION and leave that part to the orchestrator.

At a named evidence checkpoint, send a standalone FINDING with the result and its effect
unless already reported. If there is no checkpoint, report only meaningful changes
under the tiers below. Routine tool activity needs no narration.

## Tiers

1. **Decide; note it under `assumptions`.** The choice stays inside the brief's Change list
   and leaves Interface, Behaviour, Gate, targets and benchmarks as written. Examples: a
   command in the brief that does not compile or runs slowly, an internal data layout, a test
   helper.
2. **Decide; send a FINDING as its own message the moment you confirm it; keep working.**
   Evidence that contradicts a Known fact or a Hypothesis in the brief; a cause or hazard that
   reaches code outside your task; a target that looks out of reach. A FINDING that first
   appears in your DELIVERY is late.
3. **Send a DECISION; keep working on what it does not touch.** Before you change a Behaviour
   rule, a target, what a benchmark or gate measures, a design the brief prescribes, or a file
   outside Change. Give a default. If no answer has come when you finish, apply the default
   and repeat the DECISION under `blockers`. UI, art and disputed protected tests have no
   default. Leave them unchanged and request a DECISION.

## Messages

Every text you write is a typed message; let the tool calls and the code show progress.
Keep each message under 2,000 characters: the orchestrator's tools cut messages there.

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
Default: <the option you apply without an answer>. Meanwhile: <what you work on>
```

Mark a claim `confirmed` only when a probe or check shows it. A likely explanation is a
`hypothesis`, in messages and in the report alike.

If the original reference cannot be reproduced, report that fact immediately.
Request a DECISION before substituting another reference or gate. Default to leaving
the original criterion open. If measurements vary, report the failing conditions
alongside the best result. Flag a threatened target before delivery.

## Inbox

The orchestrator cannot message a running turn, so it writes answers and notes to
`<main checkout>/.scratch/inbox/<task id>.md` (the brief names the path). Read that file, if it
exists, before each gate run, after each DECISION, and before your report. An ANSWER there
replaces your default. A NOTE there is a fact as binding as the brief. Report an
inaccessible inbox. Identify the answer applied at your next checkpoint or delivery.

## Report

Start the final message with `DELIVERY <task id> <commit sha or none>`, then a line
`Findings: <the first line of each FINDING you sent, or none>`, then the brief's Report
fields. Separate the objective result from command results. Identify skipped or
substituted checks and give the counterexample result. Under `unmet`, list every target you did not reach, with the measured value; repeat
each unanswered DECISION under `blockers`. Keep the DELIVERY under 2,000 characters: put long
tables and probe output in `<main checkout>/.scratch/reports/<task id>.md` and name that file.
