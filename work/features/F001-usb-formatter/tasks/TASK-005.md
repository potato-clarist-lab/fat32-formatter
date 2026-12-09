---
id: TASK-005
feature: F001
title: Fix the portable executable launch
status: implemented
depends_on: []
attempt: 1
---

# Fix the portable executable launch

## Goal

The standalone Windows release starts without the GetWindowSubclass loader error.

## Files

- `Cargo.toml`
- `build.rs`
- `app.manifest`
- `tests/windows_manifest.rs`

## Steps

1. Detect the missing Common Controls v6 declaration on the produced PE.
2. Embed an application manifest in the Windows MSVC binary.
3. Run `.\ai check`, build a release, and launch the standalone EXE to verify the window opens.
4. Replace the local release artifact after verification.

## Acceptance criteria

- [ ] The native executable declares Microsoft.Windows.Common-Controls 6.0.0.0 in its application manifest resource.
- [ ] The standalone release opens on Windows.
- [ ] The project check gate passes.