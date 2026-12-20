# Projectstar · LR4.3 local controller

This is a separate local implementation of the supplied design. It does not replace any cloud ds-loop or supervise old LR3 turns. It is a foreground CLI. There is no daemon or automatic web scheduler. State files are for trusted project participants and are not an authentication boundary.

Run from the Projectstar main checkout. In a Mac terminal define the path once.

    cd /Users/eiji/Github/projectstar
    D=/Users/eiji/.devspace/cooperation/projectstar-v4
    "$D/ds-loop" bootstrap
    "$D/ds-loop" status
    "$D/ds-loop" pending

The web session uses the full absolute path in each separate tunnel command. WEB.md is the cloud instruction block. For Herdr, replace the web session with a local controller. Hand off the family, checkouts, outstanding answers and runner status explicitly. Never start a second controller or run the same assignment twice.

## Readiness

- Review and commit the project policy updates through the normal project workflow before dispatch. No automatic git commits. Missing LR4.3 headings and dirty policy files both block dispatch. The hash includes the CLI and roles.
- LR3 ledger matches are historical hints. Reconcile active turns and family attempts manually. Do not supply prior counts. The controller counts family records, preserving historical attempt numbers. Do not start an LR4.3 duplicate of existing work. Use fresh follow-up IDs in the same family. A planned record reserves its attempt until cancelled.
- The controller reads the current checkout. Keep .scratch ignored and private. Back it up before cleanup. This tool never launches jobs from status or bootstrap.
- Native jobs require the authenticated Mac DevSpace daemon. CLI model discovery can use a snapshot. A catalog alone proves no runtime capability. Keep credentials on the Mac. Keep the existing confinement.
- Ignored assets are not copied into worktrees. Report inaccessible packs as blockers.
- New Codex plans default to native for implementation, ui, diagnosis, optimization, test and language. Optional model and effort default to gpt-6.3-astra and medium. The controller runs devspace agents run codex with a unique request ID and branch, --worktree, and allowed for writes or read_only when both lists are empty. It never requests full_access. Support requires empty files and scratch. Native write access is enabled when either list is nonempty. Native workers may only delegate using the two scoped assistance tools. Check events for compliance. File scope is checked at review, not an OS per-file write sandbox.
- Native dispatch starts immediately. Before sending inspect the rendered plan via show. The controller persists starting before contacting the daemon. Repeated bootstrap, status, show, pending and review poll the existing turn. They never reissue a launch. Check at each decision checkpoint and at least every 300 seconds. A terminal event with dropped events, a failed turn or missing delivery cannot pass. A warning or unresolved starting state needs manual reconciliation with devspace agents show AGENT --json and the exact turn events. Never manually continue a controller-owned session. Keep the original worktree until reviewed. For follow-ups, account for the prior attempt and use a fresh plan after resolving existing work.
- Use the exact checkout in review for gate verification. Confirm the diff, scope and gate evidence. Codex executes tests. The controller does not execute arbitrary plan strings. The workflow verifies the branch, common repository, base and integration tree. Use another model for independent review.

## Parallel DeepSeek help

Native Codex may autonomously call ds_assist ask with a batch of independent
local evidence questions and collect them with results. Use this for work
that can overlap. A simple count or one-command scan is usually faster locally.
Only this one level of read-only delegation is allowed. The parent verifies
evidence and keeps ownership of engineering and delivery. Internal assistants
do not consume family attempts. Omit assist for autonomy or set it to false
on a native plan for a solo comparison. Inspect children in status and use
assistants ID for evidence. Keep the checkout available while they run.

The installed controller directory retains its original name. The versioned
source remains in tools/agents/lr42. Install assist.py alongside ds-loop and
codex-worker and restart the idle DevSpace daemon after launcher changes.
The engineering App Server registers the two stdio tools. The CLI fallback
and DeepSeek do not get them. No general agent runner is exposed by this tool.
The service checks the parent worktree, live DevSpace session and LR4.3 plan.

Example ask arguments for a native worker

    {"jobs":[{"key":"map","paths":["scripts/ui"],"question":"Cite touch handlers with lines."},{"key":"coverage","paths":["tests"],"question":"Which tests exercise joystick releases?"}]}

Use results with {"wait_seconds":20} after independent work. A repeated key
with identical arguments reuses its record. A changed question needs a new key.
A timeout never authorizes blind relaunch. Jobs run with ds-explorer read_only
from the main workspace and are directed to named paths in the parent checkout.
These paths scope the brief. Read-only enforcement is provided by DevSpace,
not a per-path read sandbox. Avoid secrets, links and files being rewritten.

Run ds-loop assistants ID to see the child replies. Records live under
.scratch/lr4/ID/assistants. The existing ds-watch observes each DevSpace turn
in the main workspace. Mac-side usage shows parent counters at the top level
and child counters under assistants. Cached input is included in input.
Use elapsed parent duration for critical path timing when all jobs finish
before the parent. Child time overlaps. Never add it to parent duration.

## DeepSeek support for web and Herdr

Use LR4.3 for new plans. Keep research, web search, source evaluation,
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

Historical turns keep their original protocol. The delivered C6-NX3 at
the LR4.3 upgrade boundary is pinned by assignment seal. Require normal
review on its original worktree and a gate rerun on moved-base integration.
Do not redispatch earlier jobs. Stale planned work needs fresh planning.
Run python3 -B test_lr43.py, test_lr42.py, test_lr41.py, test_native.py,
test_storage.py and test_offline.py for simulated regression coverage.
