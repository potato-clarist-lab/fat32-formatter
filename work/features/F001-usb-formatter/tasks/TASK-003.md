---
id: TASK-003
feature: F001
title: Windows storage inventory and guarded operations
status: implemented
depends_on: []
attempt: 1
---

# Windows storage inventory and guarded operations

## Goal

Windows storage inventory and guarded operations. The accepted scope and safety criteria are in F001.

## Files

- `src/main.rs`
- `src/storage.rs`
- `src/storage.ps1`
- `src/volume.rs`
- `tests/storage.Tests.ps1`

## Steps

1. Implement this slice and exercise its affected behavior.
2. Run `.\ai check` and record its real output in the task report.

## Acceptance criteria

- [ ] Repository check gate passes.
- [ ] The task's code remains confined to the paths above.
