# TASK-005 report

The previous PE had no application manifest resource. Microsoft requires Common Controls v6 for GetWindowSubclass. The regression test failed on the old binary and passed with the manifest embedded.

```text
> cargo fmt --all -- --check
  PASS
> cargo clippy --locked --all-targets -- -D warnings
  PASS
> cargo test --locked
  PASS
ALL CHECKS PASSED (3 ran)
```

Launched the release executable, verified the main window, changed between Traditional Chinese and English, opened both modes, edited a partition draft, and closed normally. Extracted the embedded release manifest with the SDK tool and replaced the old portable executable.