---
id: TASK-000
feature: F000
title: <imperative title>
status: todo        # todo | doing | implemented | in-review | changes-requested | blocked | done
depends_on: []
size:               # S | M | L to pin this task's size level (A/B runs); empty = $SizeLevel in .ai/config.ps1
attempt: 1
---

# TASK-000: <title>

## Goal
<One or two sentences: what will be true when this is done.>

## Context
<Everything the implementer needs and cannot see elsewhere: relevant types, function signatures, constants, example data. Paste them; do not reference other docs.>

```
// existing code the implementer must know about
```

## Files
<The ONLY files that may be changed or created, as exact paths in backticks. Ship refuses any other change.>
- `path/to/file.ext` – modify: <what>
- `path/to/new_file.ext` – create

## Forbidden files
<Paths or globs in backticks that must stay untouched even though they look related (shared modules, other tests, fixtures); ** matches any path. Workflow files (.ai/, scripts/, AGENTS.md, ...) are always forbidden unless listed in Files.>
- `path/to/shared/**` – <why>

## Steps
1. Write the test for this task's behaviour and run it; it must fail.
2. 
3. Make the test pass; `.\ai check` passes.

## Acceptance criteria
- [ ] `.\ai check` passes
- [ ] <test name / command> → <expected output>

## Out of scope
- <things the implementer might be tempted to do but must not>

## Hints  (optional)
- <pitfalls, library function to use, etc.>
