---
feature: F000
---

# Tasks for F000 <title>

| ID | Title | Depends on | Status | Covers AC |
|---|---|---|---|---|
| TASK-001 | <slice 1>: test + implementation | – | todo | AC1 |
| TASK-002 | <slice 2>: test + implementation | TASK-001 | todo | AC2 |

## Notes for implementer order
Each task writes its own failing test first and makes it pass in the same task, so every task passes `.\ai check` and can be merged before its dependants start.
<Anything else about sequencing.>
