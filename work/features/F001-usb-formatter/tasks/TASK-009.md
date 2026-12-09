---
id: TASK-009
feature: F001
title: Make the app smaller and faster
status: implemented
depends_on: [TASK-008]
attempt: 1
---

# Make the app smaller and faster

## Goal

Shrink the portable executable and cut the wait on device scans and writes, without changing what any storage action does.

## Files

- `Cargo.toml` (release profile)
- `src/storage.ps1`, `src/storage.rs`
- `README.md`

## Steps

1. Load only the Storage cmdlets the script uses (Disk, Partition, Volume and the Storage type data) instead of the whole module.
2. Keep one Windows PowerShell process open for the app's lifetime and send it one request per line. Resend a request only when it never reached a session, so no action can run twice.
3. Optimize the release build for size, keeping the renderer crates at full speed.

## Acceptance criteria

- [ ] The storage script answers `list` with output identical to before.
- [ ] Repeated requests reuse the session; a failed request does not end it.
- [ ] The release executable is smaller.
- [ ] The project check gate passes.
