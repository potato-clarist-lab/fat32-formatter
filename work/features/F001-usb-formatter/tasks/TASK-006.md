---
id: TASK-006
feature: F001
title: Set up self-hosted PR checks and GitHub Windows releases
status: implemented
depends_on: []
attempt: 1
---

# Configure GitHub CI and release

## Goal

Check trusted PRs using the self-hosted label alone, and build and publish the portable Windows x64 executable on GitHub.

## Files

- `.github/workflows/ci-guardrails.yml`
- `.github/workflows/release.yml`
- `README.md`

## Acceptance criteria

- [ ] CI uses `runs-on: self-hosted` for portable Cargo checks.
- [ ] Windows release workflow builds and publishes a checked EXE for the pushed version tag.
- [ ] The repository check gate passes.