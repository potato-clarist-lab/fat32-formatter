---
id: TASK-008
feature: F001
title: Modernize the GUI with Slint
status: implemented
depends_on: [TASK-004]
attempt: 1
---

# Modernize the GUI

## Goal

Replace the classic Win32 window with a modern, Windows 11-style interface that is sharp on high-DPI displays, without changing any storage behaviour. The user chose Slint for this.

## Files

- `Cargo.toml`, `Cargo.lock` (add `slint` and `slint-build`, remove `native-windows-gui`, size-focused release profile)
- `build.rs`
- `app.manifest`
- `ui/app.slint`, `ui/usb.svg`
- `src/gui.rs`, `src/main.rs`
- `README.md`
- `.github/workflows/ci-guardrails.yml`, `.github/workflows/release.yml` (longer timeouts for the larger build)

## Steps

1. Declare per-monitor DPI awareness in the manifest.
2. Write the window in Slint (Fluent style): numbered section cards, operation tiles, partition rows, a footer with status and the primary action, and in-app confirmation and error dialogs.
3. Keep the window state in a plain `State` type in `src/gui.rs` and push it to the window after every event.
4. Keep every confirmation, validation and admin guard. Device and partition pickers start on a placeholder so nothing destructive is preselected.
5. Use only the software renderer and a size-focused release profile to keep the portable executable small.

## Acceptance criteria

- [ ] Text is crisp at 200 % scaling and no controls overlap in either mode.
- [ ] The window follows the Windows light or dark theme.
- [ ] Unit tests cover language switching, layout editing and operation building.
- [ ] The project check gate passes.
