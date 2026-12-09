# TASK-006 report

PR checks target the self-hosted label and run portable Cargo commands. Only same-repository PR heads run on the local runner. The separate GitHub-hosted Windows workflow checks the version tag, runs the Windows gate, builds the release executable, and publishes the EXE and its SHA-256 checksum.

```text
> cargo fmt --all -- --check
  PASS
> cargo clippy --locked --all-targets -- -D warnings
  PASS
> cargo test --locked
  PASS
ALL CHECKS PASSED (3 ran)
```