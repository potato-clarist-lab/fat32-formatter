---
id: TASK-002
feature: F001
title: FAT32 filesystem images and partition plan validation
status: implemented
depends_on: []
attempt: 1
---

# FAT32 filesystem images and partition plan validation

## Goal

FAT32 filesystem images and partition plan validation. The accepted scope and safety criteria are in F001.

## Files

- `src/main.rs`
- `src/fat32.rs`
- `src/plan.rs`

## Steps

1. Implement this slice and exercise its affected behavior.
2. Run `.\ai check` and record its real output in the task report.

## Acceptance criteria

- [ ] Repository check gate passes.
- [ ] The task's code remains confined to the paths above.
