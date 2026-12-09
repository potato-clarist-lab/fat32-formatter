# TASK-009 report

Measured on the development machine (release builds, 200 % scaling, two USB drives attached):

| | Before | After |
|---|---|---|
| Executable | 10.6 MB | 9.0 MB |
| First device scan | 1.5 s | 1.0–1.2 s |
| Later scans and each write step | 1.5 s | 0.4 s |
| Window shown (warm start) | ~0.1 s | ~0.15 s |

Where the scan time went: starting Windows PowerShell took 0.36 s, importing the whole Storage module 0.66 s, and the disk, partition and volume queries 0.4 s.

- `storage.ps1` now loads only `Disk.cdxml`, `Partition.cdxml`, `Volume.cdxml` and the Storage type data. A `list` request returns byte-for-byte the same JSON as with the full module.
- The script answers one base64 request per input line with one marked JSON line, and stays open until stdin closes. `storage.rs` keeps one session behind a mutex. A request is resent to a new session only when writing it to the old one failed, so an action that may have started is never repeated; any read failure drops the session and reports the error.
- Release profile: `opt-level = "z"` and `panic = "abort"`, with `i-slint-core`, `i-slint-renderer-software`, `zeno`, `skrifa` and `swash` kept at `opt-level = 3` (all crates at `z` was 8.1 MB). With `panic = "abort"` a panic ends the app instead of leaving a stuck worker thread; the storage child exits when its stdin closes.

```text
> cargo fmt --all -- --check
  PASS
> cargo clippy --locked --all-targets -- -D warnings
  PASS
> cargo test --locked
  PASS
ALL CHECKS PASSED (3 ran)
```

- New test `storage_session_survives_errors_and_answers_repeated_requests` runs real read-only requests: first listing 1.38 s, a failing request, then a reused listing in 0.41 s.
- Not checked: a real format or rebuild through the persistent session (needs administrator rights and a scratch USB).
