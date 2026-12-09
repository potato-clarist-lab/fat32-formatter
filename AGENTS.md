# AGENTS.md

Rules for every AI agent working in this repo (cloud or local). Keep this file short: local models have small context windows.

## Project facts  <!-- fill in per project -->

- Language / framework: Rust and native Win32
- Build: `cargo build --release --locked` with the Rust MSVC toolchain and Visual Studio C++ Build Tools
- Checks: `.\ai check` (must pass before a task counts as implemented)
- Run every helper as `.\ai <command> [args]` from the repo root (it calls `scripts/<command>.ps1`). Commands: new-feature, new-task, check, pack-task, implement, run-task, wait, pack-review, ship, set-status, status, metrics, selftest. On macOS/Linux use `pwsh scripts/<command>.ps1`.
- Source code: `src/`  Tests: `tests/`
- AI workflow guide (for humans): `.ai/README.md`. Root `README.md` describes the application; keep it up to date when a task changes setup or usage.

## Roles

| Role | Who | Reads | Writes |
|---|---|---|---|
| Planner | cloud model | `.ai/roles/planner.md` | `work/features/*/spec.md`, `tasks.md`, `tasks/*.md` |
| Implementer | the model picked for the run (local or cloud) | `.ai/roles/implementer.md`, one task file | code, `reports/<TASK>.md` |
| Reviewer | cloud model | `.ai/roles/reviewer.md`, review bundle | `reviews/<TASK>.md` |
| Orchestrator | any agent app | `.ai/roles/orchestrator.md` | runs implement / wait / review / ship for a whole feature |

Any model can take any role. The implementer is chosen per run: `.\ai implement <F> <TASK> -Implementer <profile>` (profiles in `.ai/config.ps1`).

If you were not told your role, assume **Implementer**.

## Hard rules (all roles)

1. Work on exactly one task at a time. The task file is the source of truth.
2. Only change files listed in the task's `Files` section. Need another file? Stop and write it under `Questions` in the report.
3. Never edit `spec.md`, `tasks.md`, or another task's files unless you are the Planner.
4. Never delete or weaken a test to make checks pass.
5. Do not add dependencies unless the task says so. Virtual envs and dependency folders (`.venv/`, `node_modules/`) are never part of a task; never edit or lint them.
6. Run `.\ai check` and paste the real output in the report. Never claim a check passed without running it.
7. If the task is ambiguous, stop and ask. A wrong guess costs more than a question.

## Code conventions

- Follow the style of nearby code.
- Small functions, explicit names, no clever tricks.
- Every behaviour change gets a test.

## Commit message

`<TASK-ID>: <imperative summary>` e.g. `TASK-003: add email validation to signup form`
