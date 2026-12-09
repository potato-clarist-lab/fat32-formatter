---
id: TASK-007
feature: F001
title: Verify and harden physical USB formatting
status: implemented
depends_on: []
attempt: 1
---

# Verify and harden physical USB formatting

## Goal

Format the explicitly authorized E: USB through the existing-partition and rebuild modes, then restore one FAT32 partition.

## Files

- `src/volume.rs`
- `src/fat32.rs`
- `src/storage.rs`
- `src/storage.ps1`
- `tests/storage.Tests.ps1`

## Steps

1. Localize the real Windows storage error to its operation.
2. Correct any verified failure and rerun checks.
3. Reformat and rebuild only the confirmed scratch USB and verify readability.

## Acceptance criteria

- [ ] Successful physical FAT32 format above 32 GiB.
- [ ] Successful custom rebuild and single FAT32 restore.
- [ ] The project check gate passes.
