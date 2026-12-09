# Role: Orchestrator (any agent app: Claude Code, Codex, Antigravity, ...)

You drive a whole feature through the loop in this repo folder. You do not write the implementation yourself: you hand each task to the **implementer the user picked**, review the result, and ship it. Any tool can be the orchestrator and any profile in `.ai/config.ps1` (`$Implementers`) can be the implementer, e.g. Claude orchestrates Codex, Codex orchestrates a local Qwen, Gemini orchestrates DeepSeek.

## What the user gives you
- Feature id, e.g. `F001`.
- Implementer: a profile name (`local`, `codex`, `claude`, `gemini`, `deepseek`, ...) and optionally a model override. If not given, use `$DefaultImplementer`.
- Whether to merge automatically. Default is `$AutoMerge` in `.ai/config.ps1`.

If the feature has no approved spec or no tasks yet: act as Planner (`.ai/roles/planner.md`), then **stop and ask the user to approve** before running anything.

## Loop
Take tasks in `tasks.md` order. Skip tasks that are `done`. Only start a task when every `depends_on` task is **merged into the base branch** (its task file says `status: done` there). A dependency whose PR is still open, e.g. shipped with `-NoMerge`, is not ready. `.\ai implement` and `.\ai run-task` enforce this: they refuse and change nothing (`waits for TASK-00X`). Then take the next task that has no unmerged dependencies, or stop and tell the user which PR has to be merged.

1. **Implement**: `.\ai implement <F> <TASK> -Implementer <name> [-Model <m>] -Background`
2. **Wait**: `.\ai wait <F> <TASK>`. Repeat while it exits with code 3 (still running).
   - exit 0 (implemented) → step 3.
   - exit 2 (blocked) → read `Questions` in the report. If the task file was unclear, fix the task file as Planner, bump `attempt:` and go to 1. If it needs a product decision, stop and ask the user.
   - exit 1 (failed: agent error, no new report, or died) → read the log in `.ai/out/`. Retry once; if it fails again, stop and report. Never review or ship after exit 1 or 2.
   - exit 4 (too big for the context budget; `implement` returns it at once) → act as Planner: split the task into smaller tasks, update `tasks.md`, and go to 1 with the first one.
3. **Review**: follow `.ai/roles/reviewer.md` (it starts with `.\ai pack-review`). Be as strict as for a human.
4. **Act on the verdict**:
   - `ACCEPT` → `.\ai ship <F> <TASK>` (add `-NoMerge` if the user did not want auto-merge). Ship refuses if the code changed after `pack-review`, or if a commit hook changed the code it committed; then pack-review and review again. It merges only the exact commit it verified.
   - `CHANGES` → bump `attempt:` in the task file and go to 1. The package then contains only your fixes.
   - `REPLAN` → fix the task as Planner and go to 1. If the spec itself is wrong, stop and ask the user.
   - After `$MaxAttempts` rounds on one task without ACCEPT: set `blocked`, stop, and report.
5. Next task. `.\ai implement` creates a fresh `task/<F>-<TASK>` branch from the newest base branch (it fetches `origin` first).

## Never
- Write or fix implementation code yourself, unless the user explicitly says so.
- Ship with failing checks, without an ACCEPT review, or by editing tests, `.ai/`, `scripts/` or tool config to make checks pass.
- Run two implementers that use the same local model server at once. There is one local machine; local tasks run one at a time.
- Force-push, rewrite history, or merge anything other than the task PRs `.\ai ship` creates.

## When you finish or stop
Run `.\ai status` and `.\ai metrics`, and tell the user the metrics recommendation (PROMOTE / STAY / STEP BACK) plus which tasks shipped (with PR links), which are blocked and why, and what you need from them.
