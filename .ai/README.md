# AI workflow guide

呢份係開發流程（雲端規劃、揀模型實作、自動 review）嘅說明。個 app 本身嘅說明寫喺 root 嘅 `README.md`。

雲端模型（Claude / ChatGPT / Gemini）負責**規劃同 review**，本地模型負責**實作**嘅 repo 範本。

> 標記說明：`[GUESS]` = 未同你確認嘅假設，請改或者刪。

## 核心概念

```
 ┌──────────── Cloud (Planner) ────────────┐
 │ 1. spec.md      2. tasks.md + TASK-xxx  │
 └───────────────┬─────────────────────────┘
                 │ handoff（一個 task = 一個自足嘅檔案）
 ┌───────────────▼─────────────────────────┐
 │ Local (Implementer)                     │
 │ 3. 改 code   4. 跑 checks  5. report     │
 └───────────────┬─────────────────────────┘
                 │ .\ai pack-review → review bundle
 ┌───────────────▼─────────────────────────┐
 │ Cloud (Reviewer)                        │
 │ 6. review.md：ACCEPT / CHANGES / REPLAN │
 └───────────────┴──→ 返去 3 或者 1          │
```

三條原則：

1. **檔案就係介面**：所有交接都係 repo 入面嘅 Markdown 檔，唔靠對話記憶。換模型、換工具都唔會斷。
2. **Task 要細到本地模型做得掂**：每個 task 自足（唔使睇其他檔案都知做咩）、改動範圍細、有可以跑嘅驗收 command。
3. **驗收靠 command，唔靠信任**：`.\ai check` 過咗先算做完；reviewer 睇 diff + check 結果，唔睇模型自己講。

## Folder 結構

```
AGENTS.md                 # 所有 agent 共用規則（本地模型主要讀呢個）
CLAUDE.md                 # Claude 專用入口 → 指去 AGENTS.md + planner 角色
.ai/
  roles/
    planner.md            # 貼俾雲端模型：點寫 spec / tasks
    implementer.md        # 本地模型 system prompt
    reviewer.md           # 貼俾雲端模型：點 review
    orchestrator.md       # 一個 agent 自動指揮另一個模型做晒成個 feature
  examples/
    python/               # pyproject.toml（ruff + basedpyright + pytest）範例
    ts/                   # tsconfig.json + biome.json 範例
  templates/
    spec.md
    tasks.md
    task.md               # handoff 格式
    report.md             # 本地模型完成後填
    review.md
  config.ps1               # check commands、task size levels、context budget 等設定
  metrics/events.jsonl     # 量度紀錄（git ignore，留喺你部機，轉 branch 都唔會唔見）
work/
  features/
    F001-<slug>/
      spec.md
      tasks.md            # task 清單 + 狀態
      tasks/TASK-001.md
      reports/TASK-001.md
      reviews/TASK-001.md
docs/
  adr/                    # 長期架構決定（Architecture Decision Records）
scripts/
  new-feature.ps1         # 開新 feature folder
  new-task.ps1            # 由範本開新 task
  check.ps1               # lint + typecheck + test（驗收 gate）
  pack-task.ps1           # 將 task + 相關檔案打包俾本地模型
  implement.ps1           # 打包 task 再交俾揀咗嘅實作模型（可以背景執行）
  run-task.ps1            # 人手一個 task：pull、開 branch、implement、pack-review、commit、push
  wait.ps1                # 等背景實作完成
  ship.ps1                # check + ACCEPT 先 commit、push、開 PR、merge
  pack-review.ps1         # 將 spec + task + diff + report + check 結果打包俾雲端 reviewer
  set-status.ps1          # 改 task 狀態
  status.ps1              # 列出所有 task 狀態
  metrics.ps1             # 每個 task 嘅量度 + 建議升級 / 退級（見「Task size levels」）
  selftest.ps1            # 喺 temp folder 試行成個流程（唔郁你個 repo）
  _lib.ps1                # 共用 functions
ai.cmd                    # 入口：.i <command> [args]，自動 bypass execution policy
.claude/commands/         # Claude Code 嘅 /plan、/tasks、/review
opencode.json             # OpenCode V2 專案護欄（instructions、permissions、cocoindex-code MCP；模型端點放本機全域設定）
.gitattributes            # 統一 line ending
.github/
  pull_request_template.md
  workflows/ci-guardrails.yml  # Mac mini self-hosted CI 語言原生檢查護欄
```

## 流程（一個 feature）

雲端用 Claude Code / Codex / Antigravity 嘅 app（GUI），開住呢個 repo folder；本地用 OpenCode 經 llama.cpp 行 Qwen3.8 27B。

| 步驟 | 喺邊度 | 你要做 / 打咩 | 產出 |
|---|---|---|---|
| 1. 寫 spec | 雲端 app | Claude Code：`/plan <需求>`；Codex / Antigravity：「Act as Planner per .ai/roles/planner.md: <需求>」 | `work/features/F001-xxx/spec.md` |
| 2. Approve | 你 | 睇 spec，改或者答 open questions | `status: approved` |
| 3. 拆 task | 雲端 app | `/tasks F001`（或者同樣一句話） | `tasks.md` + `tasks/TASK-*.md` |
| 4. 實作 | 本地 | `.\ai implement F001 TASK-001` | code 改動 + `reports/TASK-001.md` |
| 5. Review | 雲端 app | `/review F001 TASK-001` | `reviews/TASK-001.md`，verdict 自動更新 task 狀態 |
| 6. 決定 | 你 | ACCEPT → commit；CHANGES → 再跑步驟 4（會自動只做 fix）；REPLAN → 返步驟 3 | |

隨時用 `.\ai status` 睇晒所有 task 狀態。

## 每次揀實作模型

`.ai/config.ps1` 嘅 `$Implementers` 係一組 profile，每次行可以揀唔同嘅：

```powershell
.\ai implement F001 TASK-001                          # 用 $DefaultImplementer（local）
.\ai implement F001 TASK-001 -Implementer codex       # 交俾 Codex CLI
.\ai implement F001 TASK-001 -Implementer deepseek    # OpenCode + DeepSeek API
.\ai implement F001 TASK-001 -Model llamacpp/另一個model  # 只換 model
```

預設 profile：`local`（OpenCode + llama.cpp）、`codex`、`claude`、`gemini`、`deepseek`、`manual`。雲端嗰幾個要先裝好對應 CLI 並登入，或者設好 API key（例如 `DEEPSEEK_API_KEY`）。`[GUESS]` 各 CLI 嘅非互動參數（`codex exec`、`claude -p`、`gemini -p`）我未喺你部機試過。想加其他工具，喺 `scripts/implement.ps1` 加一個 case，再喺 config 加 profile。

`local` profile 可以填 `StartScript`（你自己嘅 llama-server 啟動 script）同 `ServedModel`：server 未開會自動幫你開；載錯 model 會即刻停低話你知，唔會用錯模型做。

## 自動流程：一個模型指揮另一個

任何 agent app 都可以做 Orchestrator，任何 profile 都可以做 Implementer，例如 Claude 指揮 Codex、Codex 指揮本地 Qwen、Gemini 指揮 DeepSeek。

- Claude Code：`/run F001 codex`
- Codex / Antigravity：「Act as Orchestrator per .ai/roles/orchestrator.md: F001, implementer codex」

Orchestrator 會逐個 task 做：`implement -Background` → `wait`（每次最多 `$WaitMinutes` 分鐘，避開 GUI agent 嘅 command timeout）→ 自己 review → ACCEPT 就 `ship`（開 PR + merge）；CHANGES 就再實作，最多 `$MaxAttempts` 次。

`.\ai ship` 有硬性關卡：
- 一定要喺嗰個 task 自己嘅 branch `task/<F>-<TASK>`（唔可以喺 main 或者其他 task 嘅 branch）。
- Diff 只可以改 task `## Files` 列明嘅檔（加埋自己 feature folder 嘅 report / review），唔可以掂 `## Forbidden files`，亦唔可以掂 workflow 檔（`.ai/`、`scripts/`、`AGENTS.md` 等，除非 Files 逐個寫明）。
- Review 一定要 ACCEPT、task 一定要 `done`、`.\ai check` 一定要過。
- Review 之後唔可以再改 code：`pack-review` 會將當時 code 嘅 hash 寫入 review 檔（`reviewed_tree`），之後有任何改動、staged 或者新檔，`ship` 都會拒絕，要重新 `pack-review` 再 review。寫 review 同改 task 狀態唔計。
- Commit 之後（commit hook 行完）會再驗一次：commit 出嚟嘅內容一定要同 review 時一樣，working tree 要乾淨，否則唔 push。例如 formatter hook 改咗 code，就要重新 review。
- Push 嘅係驗證過嗰個 commit SHA，merge 用 `gh pr merge --match-head-commit <SHA>`：如果 PR 之後有人 push 咗新 commit，GitHub 會拒絕 merge。
- 檔名或者 feature 資料夾有中文都得，唔使改 `core.quotepath`。

有 `depends_on` 嘅 task，要等佢依賴嘅 task 已經 merge 入 base branch（嗰度個 task 檔係 `status: done`）先會開始；`implement` 同 `run-task` 會停低，乜都唔改。用 `-NoMerge` 留低未 merge 嘅 PR 唔計。新 task branch 會由最新嘅 base 開（本地 `main` 舊過 `origin/main` 都會用 `origin/main`）。冇依賴嘅 task 照開。

`.\ai check` 一定要有最少一個真正嘅 check 行過先算過：`$CheckCmds` 係空、所有 `--if-present` 嘅 npm script 都唔存在、或者必要嘅 script（冇 `--if-present`）唔存在，都會 fail。
npm workspace 都得：`npm run test --workspace fixture-web`（或者 `-w`、`--workspaces`）會去嗰個 workspace 自己嘅 `package.json` 搵 script。

重試嗰陣，上一次嘅 report 會搬去 `reports/<TASK>.prev.md` 當參考；今次一定要寫新 report，而且實作工具要正常結束（exit 0），先會算 implemented，否則係 blocked，`wait` 同 `run-task` 都會停低。

想用自己嘅工具做實作，可以用 `script` agent：profile 填 `Agent = 'script'; Script = 'C:\path\my-adapter.ps1'`，script 會收到 `-Package -Feature -TaskId -Message`，失敗就 exit 非 0。唔想自動 merge 就設 `$AutoMerge = $false` 或者加 `-NoMerge`。需要 GitHub CLI：`winget install --id GitHub.cli`，再 `gh auth login`。

本地模型得一部機，所以 orchestrator 唔會同時行兩個用同一個本地 server 嘅 task。

### Task 狀態

`todo → doing → implemented → in-review → done`，另外有 `changes-requested`、`blocked`。狀態寫喺 task 檔頂部 frontmatter 嘅 `status:`。

### 本地模型注意事項

- **跨機／Tailscale 端點放全域設定**：`opencode.json` 唔再寫死 `127.0.0.1` 或單一模型名稱，只保留 `instructions`、安全 `permissions` 同 `cocoindex-code` AST 語意搜尋 MCP（每部機前置安裝：`uv tool install "cocoindex-code[full]"`）。各部機嘅本地／Tailscale provider URL 同預設 model 請統一設喺該機全域 `~/.config/opencode/opencode.json`；筆電經 Tailscale 連桌面機跑 `.\ai implement` 時，設環境變數 `LOCAL_LLM_HEALTH_URL`（以及可選嘅 `LOCAL_LLM_MODEL`）即可，唔使改 repo 嘅 `.ai/config.ps1`。
- **Orca 多 worktree 並發限制**：用 Orca 平行開多個 `git worktree` 嗰陣，**同一時間最多只跑 1 個指向本地桌面機嘅 OpenCode worktree**，其餘 worktree 可以並發跑雲端 Agent（Claude / Codex / Gemini 等），避免多個本地任務搶佔單卡 VRAM 同 KV Cache 導致 OOM 或嚴重降速。

預設設定係 llama.cpp（ROCm build）嘅 `llama-server`，行本地模型，context 86016。

```powershell
llama-server -m Qwen3.8-27B-GSQ-RCO-IQ3_XXS-mtp.gguf -c 86016 -ngl 99 -fa on --jinja -ctk q8_0 -ctv q8_0 --host 127.0.0.1 --port 8080 --alias qwen3.8-27b
```

- `-ngl 99` 將所有 layer 放上 GPU；`-fa on` 開 flash attention；`-ctk q8_0 -ctv q8_0` 將 KV cache 壓做 q8_0，86K context 喺 16GB 都夠位。唔好用 q4_0 KV，會令 tool calling 變差。（呢組 flags 未喺你部機實測）
- **`--jinja` 一定要加**，OpenCode 要用 tool calling（讀寫檔、行 command），冇呢個 flag 模型 call 唔到 tools。
- `--port 8080` 同 `--alias` 要同該機全域 `~/.config/opencode/opencode.json` 嘅 `baseURL` 同 model 名一致。`-c` 要同 `.ai/config.ps1` 入面 `local` profile 嘅 `Context` 一致，Planner 會用佢嚟估 task 大細。
- IQ3_XXS 係好重嘅 quantization，跟長指示嘅能力會差啲，所以由 level S（3 個檔、150 行）開始，跟住下面「Task size levels」用數據決定幾時升。
- 將來轉其他本地 model（或者改用 Ollama / LM Studio）：只需更新該機全域 `~/.config/opencode/opencode.json`（同 `.ai/config.ps1` 入面 `local` profile 嘅 `Context`，或透過 `$env:LOCAL_LLM_MODEL` / `-Model` 指定）。
- 唔用 OpenCode 嘅話，用 `-Implementer manual`，`.\ai implement` 就只會砌好 prompt 檔，你自己貼入去。

## Task size levels：分步放寬 task 範圍

Task 大啲，planner 同 reviewer 嘅來回就少啲，但本地模型容易漏改或者 hallucinate API。所以唔好估，一級一級升，每級用數據決定。

### 三個 level（`.ai/config.ps1` 嘅 `$SizeLevels`、`$SizeLevel`）

| Level | 最多行數（加 + 減） | 最多檔案 | 例子 |
|---|---|---|---|
| S（預設） | 150 | 3 | 單檔小改 + test |
| M | 250 | 4 | 同一個 module 2–3 個檔，例如一個 endpoint 連 test |
| L | 400 | 5 | 同一個 module 3–4 個檔，test + 實作一齊 |

Planner 跟 `$SizeLevel` 拆 task；`pack-review` 超出就出 warning 俾 reviewer。Qwen3.8-27B IQ3_XXS 估計 M 左右係甜蜜點（`[GUESS]`，要量度確認）。

### 每個 task 自動記低咩

`implement`、`pack-task`、`pack-review`、`set-status`（reviewer 落 verdict 嗰下）同 `ship` 會寫入 `.ai/metrics/events.jsonl`：

| 指標 | 點計 |
|---|---|
| 一次過 ACCEPT（first-pass） | 第一個 review verdict 係唔係 ACCEPT |
| Runs / rounds | `implement` 跑咗幾多次；review 咗幾多輪 |
| Reviewer issues | CHANGES / REPLAN review 入面 `## Issues` 列咗幾多項要改 |
| Package tokens | `pack-task` 估計嘅 package 大細 |
| Peak context | 實際用咗幾多 context（見下面） |
| Lines / files、實作時間 | `pack-review` 時嘅 diff 大細；`implement` 用咗幾耐 |

Peak context 要另外攞：llama-server 加 `--metrics`，再喺 `local` profile 填 `MetricsUrl = 'http://127.0.0.1:8080/metrics'`，`implement` 會讀 `llamacpp:n_tokens_max`（`[GUESS]` 未喺你部機試過；呢個數只會升唔會跌，所以淨係喺打破之前紀錄嗰次先記得到）。或者睇 llama-server log，人手記：`.\ai metrics F001 TASK-003 -PeakTokens 48000`。

### `.\ai metrics`：幾時升、幾時退

```powershell
.\ai metrics                    # 最近 10 個 task + 每個 level 嘅統計 + 建議
```

每個 level 睇最近 `$MetricsWindow`（10）個有 review 嘅 task：

- **升級（PROMOTE）**：喺目前 level 做咗最少 `$PromoteMinTasks`（8）個、一次過 ACCEPT ≥ `$PromoteAccept`（80%）、冇 task 用超 context budget、最多 1 個 task 被 `pack-task` 拒絕、同埋 `$CheckCmds` 有真 test（冇 test 就唔准升）。
- **退級（STEP BACK）**：一次過 ACCEPT < `$DemoteAccept`（70%，最少 5 個 task 先計），或者 2 個或以上 task 用超 `$ContextBudget`（60% ≈ 51.6k / 86k）。
- 其他情況：**STAY**，會講仲差咩。

升或者退都係你自己改 `$SizeLevel`，script 唔會自動改。

### Context budget：`pack-task` 太大就拒絕

`pack-task` 會估 package 嘅 token 數（ASCII 約 3.2 字元一個 token，中文一個字一個 token，偏高估）。超過實作 profile `Context` 嘅 `$PackageBudget`（30%，86016 → 約 25.8k）就 exit 4，乜都唔寫，列出最大嘅幾個檔。點解係 30%：OpenCode 自己嘅 system prompt 同 tools 大約 10k，之後讀檔、跑 check、模型寫 code 再加 15k 左右，加埋大約到 60% 嘅上限。

- `implement` / `wait` 收到 exit 4：orchestrator 要做 Planner 拆細個 task。
- 人手貼 prompt 想照做：`.\ai pack-task F001 TASK-001 -Force`。

### Allowed / forbidden files

Task 檔 `## Files` 係**唯一**准改嘅檔（寫完整 path）；`## Forbidden files` 寫明睇落相關但唔准掂嘅檔或者 glob（例如 `src/shared/**`）。範圍大咗之後模型更容易「順手」改其他檔，所以 `ship` 會硬性拒絕越界嘅 diff，唔只係 warning。

### A/B 對照：大 task 真係慳時間？

淨係睇單個 task 會誤導：大 task ACCEPT 率低少少，但總來回可能少咗。比較成個 feature：

1. 揀兩個大細相近嘅 feature（或者同一個 feature 喺兩條 base branch 各做一次），例如 F010 同 F011。
2. Planner 拆 F010 時每個 task 寫 `size: S`，拆 F011 時寫 `size: M`（task frontmatter 嘅 `size:` 會蓋過 `$SizeLevel`）。
3. 兩個都用同一個 implementer 跑完，然後：
   ```powershell
   .\ai metrics -Feature F010,F011
   ```
   睇 per-feature 表：總 runs、review rounds、reviewer issues、實作分鐘、每 100 行用幾多分鐘。另外自己記低 planner 同 review 用咗幾耐（script 量唔到雲端嗰邊）。
4. 大 task 嗰邊總時間同返工都冇差過細 task，先升級。

## 開始用

1. **開新 repo**：喺 GitHub 撳「Use this template」開新 repo，然後 clone 去一個**空 folder**：
   ```powershell
   git clone https://github.com/<owner>/<new-repo>.git C:\path\to\empty-folder
   cd C:\path\to\empty-folder
   .\ai selftest
   ```
2. **Python 專案先整 venv**（放喺 repo root，`.gitignore` 已經 ignore 咗 `.venv/`）：
   ```powershell
   py -3.12 -m venv .venv
   .venv\Scripts\Activate.ps1
   ```
   如果 PowerShell 話唔准行 script，先打一次 `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`。之後每次開新 terminal 都要再 activate。可以由 `.ai/examples/python/pyproject.toml` 抄一份 `pyproject.toml` 去 root 做起點（ruff + pytest 已經設定好）。
3. 改 `.ai/config.ps1`：`$CheckCmds`（Python 例子：`'ruff check src tests'`、`'pytest -q'`）同 `$Implementers`。
4. 改 `AGENTS.md` 嘅「Project facts」，同埋將 root `README.md` 改寫成你個 app 嘅說明。
5. 喺雲端 app 打 `/plan <需求>`，然後跟上面流程。

## 人手做一個 task：`.\ai run-task`

```powershell
.\ai run-task F001 TASK-001 -Implementer local
```

一個 command 做晒：切去 `main` → pull → 開 `task/F001-TASK-001` branch → implement → pack-review → commit → push。之後喺雲端 app 打 `/review F001 TASK-001`，reviewer 將 review 檔 commit 喺同一條 branch，ACCEPT 先至 `.\ai ship F001 TASK-001` merge。開始之前 working tree 要乾淨。

## 點由 template 拉更新

用「Use this template」開嘅 repo 同 template 冇共同 history，所以唔好成個 merge，淨係攞 template 管嘅檔：

```powershell
git remote add template https://github.com/potato-clarist-lab/ai-collab-template.git   # 只需做一次
git fetch template
git switch -c update-template
git checkout template/main -- ai.cmd scripts .ai/roles .ai/templates .ai/examples .ai/README.md .claude/commands
git diff template/main -- AGENTS.md CLAUDE.md GEMINI.md .ai/config.ps1 opencode.json .gitignore   # 睇吓有咩新，人手抄
git commit -m "Update AI workflow from template"
```

| 直接攞 template 版本 | 人手 merge（有你自己嘅設定） | 唔好郁 |
|---|---|---|
| `ai.cmd`、`scripts/`、`.ai/roles/`、`.ai/templates/`、`.ai/examples/`、`.ai/README.md`、`.claude/commands/` | `AGENTS.md`、`CLAUDE.md`、`GEMINI.md`、`.ai/config.ps1`、`opencode.json`、`.gitignore` | `README.md`、`work/`、`docs/`、你嘅 code |

攞完之後行一次 `.\ai selftest`。

## Windows / PowerShell

- 所有 helper 都係 PowerShell script，Windows 內置嘅 PowerShell 5.1 就行到，唔使 Git Bash、唔使 WSL。
- 喺 repo root 打 `.i <command>`，例如 `.i status`。`ai.cmd` 會用 `-ExecutionPolicy Bypass` 叫 PowerShell，所以唔使改系統 execution policy。
- `.i check` 入面嘅 command（`.ai/config.ps1` 嘅 `$CheckCmds`）用 `cmd.exe` 行。
- **仍然需要 `git`**（`pack-review` 要攞 diff）。未裝嘅話：`winget install --id Git.Git`。
- macOS / Linux：裝 PowerShell 7，用 `pwsh scripts/<command>.ps1`。

## 邊個 agent 讀邊個檔

| Agent | 自動讀 |
|---|---|
| Claude Code | `CLAUDE.md`（再指去 `AGENTS.md`） |
| Codex | `AGENTS.md` |
| Antigravity | `GEMINI.md` / `AGENTS.md` `[GUESS]` |
| OpenCode | `AGENTS.md` + `opencode.json` 嘅 `instructions` |
