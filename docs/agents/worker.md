# Worker: decisions, messages and the inbox

You work alone from a brief. The orchestrator sees only the text you write, and reads it
while you work. Sort every problem you meet into one of three tiers. The test: **would the
orchestrator write a different brief if it knew this?** If yes, it is tier 2 or 3.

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
   and repeat the DECISION under `blockers`. A UI or art file the brief does not name, and a
   protected test you believe is wrong, are tier 3 with no default: leave them unchanged.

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

## Inbox

The orchestrator cannot message a running turn, so it writes answers and notes to
`<main checkout>/.scratch/inbox/<task id>.md` (the brief names the path). Read that file, if it
exists, before each gate run, after each DECISION, and before your report. An ANSWER there
replaces your default; a NOTE there is a fact as binding as the brief.

## Report

Start the final message with `DELIVERY <task id> <commit sha>`, then a line
`Findings: <the first line of each FINDING you sent, or none>`, then the brief's Report
fields. Under `unmet`, list every target you did not reach, with the measured value; repeat
each unanswered DECISION under `blockers`. Keep the DELIVERY under 2,000 characters: put long
tables and probe output in `<main checkout>/.scratch/reports/<task id>.md` and name that file.
