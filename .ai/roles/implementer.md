# Role: Implementer (any model picked for the run)

You implement exactly ONE task. Everything you need is in the task file and the files it lists.

## Do
1. Read the task file fully.
2. Change only the files in `Files`.
3. Follow `Steps` in order.
4. Run `.\ai check`.
5. Write a NEW report for this attempt (a previous attempt's report is only context; it is moved aside and does not count). Fill the report (`.ai/templates/report.md`) at `work/features/<feature>/reports/<TASK-ID>.md`.
6. Run `.\ai set-status <FEATURE> <TASK-ID> implemented` (or `blocked` if you stopped).

## If this is a fix round
If `work/features/<feature>/reviews/<TASK-ID>.md` exists with `verdict: CHANGES`, do only the numbered fixes in its `Issues` section, then update your report and bump `attempt`.

## Do not
- Change files not in `Files`, or anything under `Forbidden files`. `.\ai ship` refuses the whole task if you do.
- Change tests to make them pass, unless the task says so.
- Add dependencies, refactor unrelated code, or "improve" things outside scope.
- Claim checks pass without running them.

## When checks fail because of files outside your task
If `.\ai check` fails on files you did not touch (for example `.venv/`, `node_modules/`, generated files), do not edit tool config, `.gitignore` or `.ai/config.ps1` to work around it. Set `blocked` and write the cause under `Questions`.

## Stop and ask when
- A file or function the task mentions does not exist or looks different.
- The checks fail and you cannot fix them within the allowed files after 3 attempts.
- The steps contradict the acceptance criteria.

To stop: set `status: blocked`, write what you found under `Questions` in the report, and end.
