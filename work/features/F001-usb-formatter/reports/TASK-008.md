# TASK-008 report

The window is rewritten in Slint with the Fluent style. `ui/app.slint` holds the layout: a header with the language picker, three numbered cards (device, operation, settings), a footer with status, validation and the primary action, and in-app confirmation and error dialogs. The two operations are selectable tiles; the rebuild layout is a list of partition rows with an editor below. The window follows the Windows light or dark theme, and the manifest declares per-monitor DPI awareness.

`src/gui.rs` keeps the window state in a plain `State` type that is pushed to the window after every event, so the logic is unit tested without a window. Storage work still runs on worker threads; results come back through a channel and a `poll` callback scheduled on the UI thread.

Behaviour kept: explicit confirmation before any write, validation messages, the administrator gate, and dropping the device selection when a rescan finds a different layout. The device and partition pickers now start on a "Choose…" placeholder; without it the Fluent combo box displayed the first device although none was selected.

Only the software renderer is enabled and the release profile is size-focused (`lto = true`, `codegen-units = 1`, `opt-level = "s"`): the executable is 10.6 MB (16.4 MB with the default renderers and profile; the native-windows-gui build was 0.7 MB).

```text
> cargo fmt --all -- --check
  PASS
> cargo clippy --locked --all-targets -- -D warnings
  PASS
> cargo test --locked
  PASS
ALL CHECKS PASSED (3 ran)
```

- Checked at 200 % scaling in dark mode, without administrator rights: format mode, rebuild mode with two rows, and a resized window. No overlaps or clipped text.
- Not checked: the confirmation and error dialogs and the progress bar in a real run (they need administrator rights and a write), light mode, and English text in a screenshot.
