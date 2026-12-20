# Projectstar · LR4.2 local controller

This is a separate local implementation of the supplied design. It does not replace any cloud ds-loop or supervise old LR3 turns. It is a foreground CLI. There is no daemon or automatic web scheduler. State files are for trusted project participants and are not an authentication boundary.

Run from the Projectstar main checkout. In a Mac terminal define the path once.

    cd /Users/eiji/Github/projectstar
    D=/Users/eiji/.devspace/cooperation/projectstar-v4
    "$D/ds-loop" bootstrap
    "$D/ds-loop" status
    "$D/ds-loop" pending

The web session uses the full absolute path in each separate tunnel command. WEB.md is the cloud instruction block. For Herdr, replace the web session with a local controller. Hand off the family, checkouts, outstanding answers and runner status explicitly. Never start a second controller or run the same assignment twice.

## Readiness

- Review and commit the project policy updates through the normal project workflow before dispatch. No automatic git commits. Missing LR4.2 headings and dirty policy files both block dispatch. The hash includes the CLI and roles.
- LR3 ledger matches are historical hints. Reconcile active turns and family attempts manually. Do not supply prior counts. The controller counts family records, preserving historical attempt numbers. Do not start an LR4.2 duplicate of existing work. Use fresh follow-up IDs in the same family. A planned record reserves its attempt until cancelled.
- The controller reads the current checkout. Keep .scratch ignored and private. Back it up before cleanup. This tool never launches jobs from status or bootstrap.
- Native jobs require the authenticated Mac DevSpace daemon. CLI model discovery can use a snapshot. A catalog alone proves no runtime capability. Keep credentials on the Mac. Keep the existing confinement.
- Ignored assets are not copied into worktrees. Report inaccessible packs as blockers.
- New Codex plans default to native for implementation, ui, diagnosis, optimization, test and language. Optional model and effort default to gpt-6.3-astra and medium. The controller runs devspace agents run codex with a unique request ID and branch, --worktree, and allowed for writes or read_only when both lists are empty. It never requests full_access. Support requires empty files and scratch. Native write access is enabled when either list is nonempty. The native no-delegation rule is in the worker instructions. Check events for compliance. File scope is checked at review, not an OS per-file write sandbox.
- Native dispatch starts immediately. Before sending inspect the rendered plan via show. The controller persists starting before contacting the daemon. Repeated bootstrap, status, show, pending and review poll the existing turn. They never reissue a launch. Check at each decision checkpoint and at least every 300 seconds. A terminal event with dropped events, a failed turn or missing delivery cannot pass. A warning or unresolved starting state needs manual reconciliation with devspace agents show AGENT --json and the exact turn events. Never manually continue a controller-owned session. Keep the original worktree until reviewed. For follow-ups, account for the prior attempt and use a fresh plan after resolving existing work.
- Use the exact checkout in review for gate verification. Confirm the diff, scope and gate evidence. Codex executes tests. The controller does not execute arbitrary plan strings. The workflow verifies the branch, common repository, base and integration tree. Use another model for independent review.

## DeepSeek support for web and Herdr

Use LR4.2 for new plans. Keep research, web search, source evaluation,
synthesis and recommendations with Codex even for text-only tasks. Use
DeepSeek support for substantial independent local inventories, log filtering,
file maps and bounded fact extraction. Pass checked facts to Codex. Skip
extra launches for small or inseparable lookups. Hints never block dispatch.

Use ds-loop plan FILE, show ID and dispatch ID once for either provider.
Support uses empty files and scratch and an optional gate. DevSpace starts
it read-only without a worktree. Status and pending follow both providers.
Only explicit Codex CLI fallback queues. Never silently change providers.

Name unmerged gate dependencies. Review the exact candidate and record
gate_override when accepting a delivered FAIL as pass. After integration
on a moved base, rerun the gate on the merged HEAD and record smoke before
the next merge. Keep docs/agents/env-facts.md concise and current at review.

Example support plan (supply a fresh id and the real family).

    {"id":"MAP-1","family":"web-export","role":"support","objective":"List references to .webp in scenes/ with counts and paths.","files":[],"scratch":[],"protected":[]}

The Mac and tunnel ds-explorer profiles use codex-ds, a separate Codex
App Server configuration pinned to deepseek-v4.1-flash via OpenCode Go
Responses. It reads the existing local DSH credential on the Mac only.
No shared ChatGPT config edits, proxy or Pi runtime. The dedicated launcher
uses the installed Codex binary, system Python and user PyYAML. It uses a private
persistent worker home. Keep profiles in ~/.devspace/agents
and ~/.devspace/agent-cli/agents identical. Check both target lists on upgrade.
Never copy credentials to the tunnel. DevSpace status remains authoritative.

## Explicit CLI fallback only

In the authenticated Mac terminal, run the following from the main checkout.
Use the same family ID as the web plan. The name below is an example.

    cd /Users/eiji/Github/projectstar
    D=/Users/eiji/.devspace/cooperation/projectstar-v4
    "$D/ds-loop" doctor
    "$D/ds-loop" serve phone-settings --minutes 60 --jobs 1

The operator authorizes the matching web controller to dispatch sandboxed
Codex work for this family during that window. Only enable this in a trusted
project with a trusted controller. Family selection does not authenticate
the writer of the shared queue. Anyone with write access to the checkout can
change the queued work. For individual prompt approval use the manual run
command after inspecting the brief instead of serve.

Start before dispatch. The listener stays in this terminal. The default
window admits one new Codex job for one hour. Limits are 1–480 minutes and
1–3 jobs. An in-flight turn may finish after the window. A changed base,
rule change, failed turn or closed terminal ends pickup. Ctrl-C interrupts
an active turn, so stop when idle if possible. No launch agent, login item,
network socket or credential forwarding is installed. Keep the Mac awake.

The web session checks the runner object returned by status and waits for
accepting=true, matching family, head and rules before dispatch. A true
local_pickup indicates a reserved slot. Wait for running or a terminal
state. Status is authoritative even after a web session reload. Only new
dispatches assigned during an accepting window are picked up. Other jobs
stay queued. For a previously queued job, inspect show TASK and run the
exact command from status in a signed-in local terminal. Do not re-dispatch.
A runner handles one turn at a time.

## Plan and execute

Use example.json for a short plan. Fields are id, family, role, objective,
files, scratch, protected and gate. Put the short plan into the objective.
Known facts, hypotheses, interface, counterexample and checkpoint are optional.
For goldens include reference_decision and use the ui role.

A gate has a nonempty list of commands, a pass condition and a produces array.
Use [] when no artifact is required. Validation checks declarations only and
never executes commands. A diagnosis may write probes and a report without
changing source. For example, use files [] and scratch ["report.md","probes/run.gd"]
with produces [".scratch/UX2/report.md"] for ID UX2. Create directories
relative to the worker checkout. Read-only workers must filter logs in memory.
No edits outside the exact lists. Avoid symlinks and ignored byproducts.
Support has no write permissions.

Bundle tests with implementation. Optional units contain id, outcome and the same
structured gate. A second Codex assignment in a family requires split_reason.
Each ID reserves one of three attempts. Cancelled unstarted tasks do not count.
Use low effort for mechanical probes where appropriate. No quota controls.

    "$D/ds-loop" plan .scratch/brief.json
    "$D/ds-loop" show TASK
    "$D/ds-loop" dispatch TASK

Check the approved model and prompt before dispatch. For native jobs inspect the returned agent, turn and worktree. Support starts on dispatch. Use the pickup guidance above for CLI fallback only. The CLI fallback uses an isolated clone with --no-subagents. Cancel an unstarted plan or queue with cancel TASK "reason".

    "$D/ds-loop" pending
    "$D/ds-loop" answer TASK 1 "Keep the original gate and give the measurement"
    "$D/ds-loop" review TASK

Pending numbers are per task. Read pending again before answering. An answer after completion is a record only. If the worker did not apply it, require a follow-up. On failed, interrupted or missing turns inspect .scratch/lr4/TASK/ including state.json, history.jsonl, messages.jsonl, runner.log and checkout when present. Do not assume that a missing runner means a remote process stopped. Recover partial work manually. No implicit retries. Use status for alerts and use the web scheduler for periodic checks.

## Review and integration

Review emits the patch, path, candidate digest, messages and violations. Review the original outcome, assumptions, exact diff, gate logs and visual evidence. A completed turn is insufficient. Use review-example.json only as a schema. The author is populated from the task model. If an adapter did not record it, verify the identity and use identify TASK MODEL "evidence" before approval. Supply reviewer, evidence, candidate, gate and objective. Include answer_evidence after decisions, visual_evidence for UI, and units keyed by each unit ID with gate and objective both pass for multi-unit plans. A different-model orchestrator can review directly. Check generated and ignored files. Review snapshots declared artifacts under .scratch/lr4/TASK/scratch and binds their hashes to the candidate. Keep the worktree through approval. Preserve failed output before cleanup. This CLI does not execute arbitrary gate strings or authenticate reviewer identities.

    "$D/ds-loop" approve TASK .scratch/review.json

Only integrate after separate authorization. On the original base the
reviewed tree must match exactly. On a descendant the first-parent diff
must match the stable patch ID and reproduce the exact reviewed changes,
including whitespace. A changed patch needs a new attempt. After rebased
integration state remains integrated until smoke passes on the merged HEAD.
Use accept TASK none for read-only work. Support without an assigned gate
still requires candidate, reviewer, evidence and objective.

    "$D/ds-loop" accept TASK ACTUAL_SHA
    # For every rebased integration or requested smoke
    "$D/ds-loop" smoke TASK pass "exact post-integration evidence"
    # Optional
    "$D/ds-loop" audit TASK .scratch/audit.json

On the original base with no requested smoke, accept verifies the task immediately. UI still
awaits owner approval. Technical verification never closes visual tickets.

## Worker storage on the Mac

Install the reviewed files outside the checkout in the controller directory D.
Keep ds-loop, codex-worker and codex-deepseek executable. In the Mac DevSpace
provider configuration use the absolute path to D/codex-worker as the command
for codex and D/codex-deepseek for codex-ds. Both use driver codex. Reload
only an idle daemon. Do not point the daemon at a mutable Git checkout.

Each launcher sets CODEX_HOME and CODEX_SQLITE_HOME to the same private
directory under ~/.devspace/worker-homes, named codex or codex-ds.
Keep this directory outside the tunnel. Engineering reuses the Mac login
via links to the local authentication file and locks. A detached link stops
launch so the owner can reconcile sign-in. DeepSeek uses its own credential.
The desktop retains the historical archived chats. Neither home should
be committed, copied to another machine or cleared during worktree cleanup.

Use bootstrap and status to recover controller state without redispatch.
Use the stored DevSpace agent and turn to identify the provider session.
A reopened session still needs its original checkout for file operations.
Do not manually continue a controller-owned turn. The Mac usage importer
requires one turn per session to prevent attributing another turn's tokens.
It looks up the exact provider session in its private home, with a desktop
fallback for pre-migration engineering sessions including archived chats.
Run python3 -B test_storage.py to check the storage and accounting fixtures.

## Usage and migration

Status shows duration, tool starts and available provider usage. Missing fields
are null. Cached input is included in total input. Tool counts are distinct from
model calls. For a terminal single-turn DevSpace task, an optional Mac-side
`ds-loop usage TASK` reads local logs and persists only aggregate counters.
Model calls are estimated from distinct metered usage increments. The tunnel
cannot read private Codex logs. Never copy them into the project. Usage is
informational and never changes effort, scheduling or admission.

Old LR4 tasks keep their original protocol. The two outstanding LR4.1
approvals are pinned to the exact state file hashes for C6-R3b and C6-WS1.
Do not edit those records. Integrate only with separate authorization,
R3b first. The LR4.2 docs commit moves the base, so each integration
requires its own gate rerun and smoke evidence before the next merge.
For WS1 rerun phone_fit_check with the pack and R3b, expecting at least
845 assertions. The earlier 624 is the baseline without R3b.

Inspect failed C6-R3 and C6-UX1
records and partial evidence before allocating another attempt. Never resubmit
an existing ID. Use bootstrap after migration. Run python3 test_lr42.py, python3 test_lr41.py,
python3 test_native.py and python3 test_offline.py in this package. They use
temporary Git repositories and simulated providers. test_usage.json contains
only event types, token count tuples and the old UX1 gate for replay.
