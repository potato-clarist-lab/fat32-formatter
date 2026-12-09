# Project settings used by scripts/*.ps1. Edit per project.

# Commands run by `.\ai check`, in order. Each must exit 0. They run in cmd.exe on Windows.
# Scope linters to your own folders, not '.', so virtual envs and build output are never checked.
# Python example:  'ruff check src tests', 'ruff format --check src tests', 'basedpyright', 'pytest -q'
# At least one command must really run, or `.\ai check` fails. npm commands with --if-present are
# optional (skipped when package.json has no such script); without it the script is required.
# pytest exits 5 when it collects no tests, which also fails the check.
# [GUESS] Node project defaults below; replace with your own.
$CheckCmds = @(
  'npm run lint --if-present',
  'npm run typecheck --if-present',
  'npm test'
)

# Implementers. Pick one per run:  .\ai implement F001 TASK-001 -Implementer local
# or override the model only:       .\ai implement F001 TASK-001 -Model llamacpp/other-model
#   Agent:       opencode | codex | claude | gemini | script | manual (manual = only build the prompt file;
#                script = your own .ps1 adapter in Script, called with -Package -Feature -TaskId -Message)
#                opencode can also reach cloud APIs (DeepSeek, OpenAI, Anthropic, ...) by provider/model.
#   Model:       passed to the agent (opencode: provider/model from opencode.json)
#   Context:     context window in tokens; the Planner sizes tasks for the default implementer
#   HealthUrl:   optional; checked before starting. If the server is down and StartScript is set, it is started.
#   StartScript: optional; your own llama-server start script (.ps1, .cmd or .bat)
#   ServedModel: optional; model id the server must report at /v1/models (catches "wrong model loaded")
#   MetricsUrl:  optional; llama-server /metrics (start it with --metrics). `implement` logs the peak context of the run.
$Implementers = @{
  'local' = @{
    Agent       = 'opencode'
    Model       = $(if ($env:LOCAL_LLM_MODEL) { $env:LOCAL_LLM_MODEL } else { '' })  # empty = use ~/.config/opencode/opencode.json default
    Context     = 86016
    HealthUrl   = $(if ($env:LOCAL_LLM_HEALTH_URL) { $env:LOCAL_LLM_HEALTH_URL } else { 'http://127.0.0.1:8080/health' })
    StartScript = ''                       # e.g. 'C:\llm\start-local-llm.ps1'
    ServedModel = ''                       # optional model id expected at /v1/models
    MetricsUrl  = ''                       # [GUESS] e.g. 'http://127.0.0.1:8080/metrics' (llama-server --metrics) to log peak context
  }
  # [GUESS] cloud implementers. Each only works if its CLI is installed and logged in
  # (or, for opencode providers, the API key env var is set, e.g. DEEPSEEK_API_KEY).
  'codex'    = @{ Agent = 'codex';    Model = '';                       Context = 200000 }
  'claude'   = @{ Agent = 'claude';   Model = 'sonnet';                 Context = 200000 }
  'gemini'   = @{ Agent = 'gemini';   Model = '';                       Context = 1000000 }
  'deepseek' = @{ Agent = 'opencode'; Model = 'deepseek/deepseek-chat'; Context = 128000 }
  'manual'   = @{ Agent = 'manual';   Model = '';                       Context = 86016 }
}
$DefaultImplementer = 'local'

# Orchestrator settings (.ai/roles/orchestrator.md, `.\ai wait`, `.\ai ship`)
$MaxAttempts = 3              # implement rounds per task before the orchestrator gives up
$WaitMinutes = 8              # how long one `.\ai wait` call blocks (keep under the agent's command timeout)
$AutoMerge   = $false         # `.\ai ship` merges the PR after creating it (off by default: review diff in Orca GUI before merging)
$MergeMethod = 'squash'       # squash | merge | rebase

# Task size levels. Start at S; move up one level only when `.\ai metrics` says so (see
# "Task size levels" in .ai/README.md). A task may pin its own level with `size: M` in its frontmatter
# (used for A/B comparisons); otherwise $SizeLevel applies.
#   MaxLines: changed lines (added + removed) per task; MaxFiles: files changed per task
$SizeLevels = @(
  @{ Name = 'S'; MaxLines = 150; MaxFiles = 3 }
  @{ Name = 'M'; MaxLines = 250; MaxFiles = 4 }
  @{ Name = 'L'; MaxLines = 400; MaxFiles = 5 }
)
$SizeLevel = 'S'

# Context budget, as a share of the implementer profile's Context.
#   $PackageBudget: `.\ai pack-task` refuses (exit 4) when its estimate of the package is above this.
#     The package is only the start: the agent's own system prompt and tools (~10k tokens for OpenCode),
#     tool output and the model's answers come on top. 0.3 x 86016 = ~25.8k.
#   $ContextBudget: peak context a run may use before `.\ai metrics` tells you to step back (0.6 = ~51.6k).
$PackageBudget = 0.3
$ContextBudget = 0.6
$CharsPerToken = 3.2          # token estimate for ASCII text; every non-ASCII character counts as 1 token

# Promote / demote rules used by `.\ai metrics` (over the last $MetricsWindow reviewed tasks of a level)
$MetricsWindow  = 10
$PromoteMinTasks = 8          # reviewed tasks needed at a level before it can recommend the next one
$PromoteAccept  = 0.8         # first-pass ACCEPT rate needed to move up
$DemoteAccept   = 0.7         # below this: step back one level

# Files an implementer must never change unless the task lists them in `## Files` by exact path.
# `.\ai ship` refuses a diff that touches them (and any file outside `## Files`). ** matches any path.
$AlwaysForbidden = @('.ai/**', 'scripts/**', 'ai.cmd', 'AGENTS.md', 'CLAUDE.md', 'GEMINI.md', 'opencode.json', '.gitignore', '.github/workflows/**')

# Base branch for diffs in `.\ai pack-review`. It fetches origin/<branch> and diffs against
# whichever of origin/<branch> and local <branch> is newer, so a stale local main is fine.
$BaseBranch = 'main'
