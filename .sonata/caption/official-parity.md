# Caption: 官方测试复刻三批执行
- Task: 按 `.sonata/plan/official-parity-batches.md` 推进：batch 0 总验收入口、batch 1 Journal 行语义、batch 2 大输出替换片段、batch 3 工具面完整性与 scope；不扩到宿主静态配置、setup/doctor、M4/M5 未实现功能。
- Criteria: (1) batch 0 总验收入口覆盖既有 5 个 M3 gate、`moon check`/`moon test` 且交叉检查 6 个 `ctx_*` 名称；(2) batch 1 replay gate 覆盖 `edit`/`index`/`cmd` 行与 key/path；(3) batch 2 大输出返回受预算约束的 BM25 片段且全文可检索；(4) batch 3 真实 DSH/MCP/Pi 路径实际调用 6 个工具并验证 session 隔离与 purge；每步有 gate 输出并 commit。
- Gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK`（含既有 gate、`moon check`/`moon test`），各批次另跑计划中列出的专项 gate。
- Flow: A (code)
- Approved: 用户“继续当前会话正在进行的任务”要求继续；按上一轮已展示的 `.sonata/plan/official-parity-batches.md` 三批计划执行。
## Plan
- [x] 1. 建立 `tests/m3-next.ps1` 总验收/交叉检查入口 — gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK`（entry 1）
- [x] 2. 补 `edit`/`index`/`cmd` Journal 行与 key/path — gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 1（entry 2）
- [x] 3. 大输出按 BM25 选片段替换（保留 pointer 回退）— gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 2（entry 3）
- [x] 4. 在真实 DSH/MCP/Pi 验 6 个 `ctx_*` 工具、scope 与 purge — gate: `tests\m3-dsh-sandbox.ps1` → `M3_DSH_SANDBOX_OK`；`tests\m3-tools.ps1` → `M3_TOOLS_OK` | deps: 1（entry 4）

## Dispatch
（本轮只有 batch 0 一个可执行项，不派子代理。）

## 1. 总验收入口
- Saw: 计划 batch 0 要求一个总 gate；当前已有 5 个 M3 gate（`tests/m3-hooks.ps1`、`m3-pi.ps1`、`m3-dsh.ps1`、`m3-dsh-sandbox.ps1`、`m3-upstream-replay.ps1`），`core/tools/tools.mbt:100-144` 列出 6 个 `ctx_*`，`tests/m3-dsh-sandbox.ps1:44` 也列出同一组名称，但此前没有统一入口。
- Decided: 新增只读编排脚本 `tests/m3-next.ps1`：串行跑 5 个 M3 gate，检查各自成功 token，交叉检查 `ctx_*` 名称，再跑 `moon check`/`moon test`；失败时报出 gate 名和日志尾部。
- Did: 写 `tests/m3-next.ps1`；在 `.sonata/plan` 记录批准状态；运行总 gate。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` exit 0；输出依次 `PASS m3-hooks`、`PASS m3-pi`、`PASS m3-dsh`、`PASS m3-dsh-sandbox`、`PASS m3-upstream-replay`、`PASS core ctx_* list`、`PASS DSH expected ctx_* list`、`PASS moon check`、`PASS moon test`、`M3_NEXT_OK`。
- Outcome: done

- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` exit 0；输出依次 `PASS m3-hooks`、`PASS m3-pi`、`PASS m3-dsh`、`PASS m3-dsh-sandbox`、`PASS m3-upstream-replay`、`PASS core ctx_* list`、`PASS DSH expected ctx_* list`、`PASS moon check`、`PASS moon test`、`M3_NEXT_OK`。
- Outcome: done

## 2. Journal 行语义补齐
- Saw: `handle_hook_post` 原先只对 `toolerr` 写元数据，其他成功结果超过阈值才写一条固定 `cmd` 行；`daemon/daemon.mbt:274-331` 没有 `edit`/`index` 分类，小 Bash/Edit 不写行，`cmd` 无 key。官方 2.2.25 要求 `cmd` canonical key、`edit` path、替换后的 clean 调用为 `index` 且 body 为空。
- Decided: 增加工具分类（shell/edit/其他）、canonical command、通用 `insert_journal_event`；小成功 Bash/Edit 也写行；大输出非 shell 非 edit 写 `index`；保留 pointer 回退与 error/toolerr 语义。
- Did: 改 `daemon/daemon.mbt`；新增 `tests/fixtures/official/claude-post-edit-small.json` 和 `claude-post-webfetch-big.json`；扩展 `tests/m3-upstream-replay.ps1` 与 `verify_m3_upstream_replay.mjs`；更新 DSH verifier、`docs/OFFICIAL-TESTS.md`、`docs/M3-HOOKS.md`。
- Evidence: `tests\m3-upstream-replay.ps1` exit 0，新增 `replay_small_cmd_event`、`replay_big_cmd_key`、`replay_edit_row`、`replay_index_row`、`replay_index_key`、`replay_index_body_empty`、`replay_index_fts` 全 PASS；`tests\m3-next.ps1` exit 0（5 个 M3 gate + moon check/test）；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Outcome: done

- Evidence: `tests\m3-upstream-replay.ps1` exit 0，新增 `replay_small_cmd_event`、`replay_big_cmd_key`、`replay_edit_row`、`replay_index_row`、`replay_index_key`、`replay_index_body_empty`、`replay_index_fts` 全 PASS；`tests\m3-next.ps1` exit 0（5 个 M3 gate + moon check/test）；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Outcome: done

## 3. 大输出 BM25 片段选择
- Saw: `handle_hook_post` 仍只返回 pointer；`core/index` 有 `chunks`/`line_units` FTS，但没有按 intent 取片段给替换结果。官方 2.2.25 的替换路径会先选 BM25 片段，再返回有界文本。
- Decided: 新增 `core/index/select.mbt` 的 `pack_lines` 与 `select_lines`；对 `line_units` 用 any-word FTS 取整行，选择部分按 `replace_return_bytes=96` 预算；无命中/无空间时回退现有 pointer；保留 pointer footer 以兼容现有宿主/测试。
- Did: 新增 `core/index/select.mbt`；`core/index/index.mbt` 增加 `LineHit`/`select_lines`；`daemon/daemon.mbt` 增加 `replace_return_bytes`、`tool_intent_of` 并在索引后拼接选中行；更新 big fixtures 的 intent；replay gate 要求结果含选中 token。
- Evidence: `tests\m3-upstream-replay.ps1` exit 0；`PostToolUse large Bash replaced with selected lines`、`PostToolUse large WebFetch replaced with selected lines` 均 PASS；`tests\m3-next.ps1` exit 0（5 个 M3 gate + moon check/test）；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Outcome: done

- Evidence: `tests\m3-upstream-replay.ps1` exit 0；`PostToolUse large Bash replaced with selected lines`、`PostToolUse large WebFetch replaced with selected lines` 均 PASS；`tests\m3-next.ps1` exit 0（5 个 M3 gate + moon check/test）；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Outcome: done

## 4. 工具面完整性与 scope/purge
- Saw: 真实 DSH 探针此前只实际调用 `ctx_search`；`tests/m3-dsh-sandbox.ps1` 只检查工具名与搜索；CLI/MCP 路径虽有 M1/M2 零散覆盖，但没有一个 M3 gate 同时验证 6 个工具、session 隔离与 source purge。
- Decided: 扩展真实 DSH 探针调用 `ctx_index/search/resume/stats/doctor/purge`，并新增 `tests/m3-tools.ps1` 通过 CLI tool bridge 覆盖 6 工具、session 隔离、resume 状态、doctor 与 purge 后 FTS 清理；纳入 `tests/m3-next.ps1`。
- Did: 改 `tests/fixtures/dsh-sandbox-probe/index.js`、`tests/m3-dsh-sandbox.ps1`；新增 `tests/m3-tools.ps1` 与 `tests/fixtures/verify_m3_tools.mjs`；改 `tests/m3-next.ps1` 增加 m3-tools；更新 `docs/M3-HOOKS.md`、`docs/OFFICIAL-TESTS.md`。
- Evidence: `tests\m3-dsh-sandbox.ps1` exit 0，PASS `ctx_index`、`ctx_search`（含 ctx_index 内容）、`ctx_resume`、`ctx_stats`、`ctx_doctor`、`ctx_purge removes source`、`ctx_purge removes FTS hits`；`tests\m3-tools.ps1` exit 0，输出 M3_TOOLS_OK；`tests\m3-next.ps1` exit 0，6 个 gate 全 PASS、`M3_NEXT_OK`；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Outcome: done

## Close
- Gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` exit 0 → `M3_NEXT_OK`（m3-hooks/m3-pi/m3-dsh/m3-dsh-sandbox/m3-upstream-replay/m3-tools + moon check/test）；`tests\m1-gate.ps1`、`tests\m2-gate.ps1` exit 0。
- Criteria: (1) batch 0 总验收入口覆盖既有 M3 gate、moon check/test 并交叉检查 6 个 `ctx_*` 名称 ✅；(2) batch 1 replay gate 覆盖 `edit`/`index`/`cmd` 行、key/path 与 canonical command key ✅；(3) batch 2 大输出返回受预算约束的 BM25 选行且全文可检索 ✅；(4) batch 3 真实 DSH/CLI 工具桥调用 6 个工具并验证 session 隔离与 purge ✅；每步均在 gate 绿后提交。
- Dead ends: `tests/m3-tools.ps1` 最初把 JSON 文本里的 `Indexed "..."` 当普通字符串匹配导致 `ctx_index` 断言失败，后改为分别检查 `Indexed` 与 label；旧测试 daemon 锁住数据目录导致 `Remove-Item` 报错，后改为按 PID 隔离数据目录。
- Unverified: 真实 Claude Code/Codex/Pi 安装加载、真实模型回合、DSH 管理页 locale/icon 渲染仍未验证；宿主静态配置/setup/doctor、M4/M5 功能与 `cost`/`decision` 行不在本计划；替换输出仍保留 pointer footer，与官方 48B chunk + handle line 的精确形状不完全一致。

