---
id: TASK-001
feature: F001
title: Rust project and native check gate
status: implemented
depends_on: []
attempt: 1
---

# Rust project and native check gate

## Goal

Rust project and native check gate. The accepted scope and safety criteria are in F001.

## Files

- `Cargo.toml`
- `Cargo.lock`
- `.cargo/config.toml`
- `.ai/config.ps1`
- `AGENTS.md`
- `src/main.rs`

## Steps

1. Implement this slice and exercise its affected behavior.
2. Run `.\ai check` and record its real output in the task report.

## Acceptance criteria

- [ ] Repository check gate passes.
- [ ] The task's code remains confined to the paths above.
