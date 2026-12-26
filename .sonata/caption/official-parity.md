# Caption: 官方测试复刻三批执行
- Task: 按 `.sonata/plan/official-parity-batches.md` 推进：batch 0 总验收入口、batch 1 Journal 行语义、batch 2 大输出替换片段、batch 3 工具面完整性与 scope；不扩到宿主静态配置、setup/doctor、M4/M5 未实现功能。
- Criteria: (1) batch 0 总验收入口覆盖既有 5 个 M3 gate、`moon check`/`moon test` 且交叉检查 6 个 `ctx_*` 名称；(2) batch 1 replay gate 覆盖 `edit`/`index`/`cmd` 行与 key/path；(3) batch 2 大输出返回受预算约束的 BM25 片段且全文可检索；(4) batch 3 真实 DSH/MCP/Pi 路径实际调用 6 个工具并验证 session 隔离与 purge；每步有 gate 输出并 commit。
- Gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK`（含既有 gate、`moon check`/`moon test`），各批次另跑计划中列出的专项 gate。
- Flow: A (code)
- Approved: 用户“继续当前会话正在进行的任务”要求继续；按上一轮已展示的 `.sonata/plan/official-parity-batches.md` 三批计划执行。
## Plan
- [x] 1. 建立 `tests/m3-next.ps1` 总验收/交叉检查入口 — gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK`（entry 1）
- [ ] 2. 补 `edit`/`index`/`cmd` Journal 行与 key/path — gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 1
- [ ] 3. 大输出按 BM25 选片段替换（保留 pointer 回退）— gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 2
- [ ] 4. 在真实 DSH/MCP/Pi 验 6 个 `ctx_*` 工具、scope 与 purge — gate: `tests\m3-dsh-sandbox.ps1` → `M3_DSH_SANDBOX_OK`；`tests\m3-tools.ps1` → `M3_TOOLS_OK` | deps: 1

## Dispatch
（本轮只有 batch 0 一个可执行项，不派子代理。）

## 1. 总验收入口
- Saw: 计划 batch 0 要求一个总 gate；当前已有 5 个 M3 gate（`tests/m3-hooks.ps1`、`m3-pi.ps1`、`m3-dsh.ps1`、`m3-dsh-sandbox.ps1`、`m3-upstream-replay.ps1`），`core/tools/tools.mbt:100-144` 列出 6 个 `ctx_*`，`tests/m3-dsh-sandbox.ps1:44` 也列出同一组名称，但此前没有统一入口。
- Decided: 新增只读编排脚本 `tests/m3-next.ps1`：串行跑 5 个 M3 gate，检查各自成功 token，交叉检查 `ctx_*` 名称，再跑 `moon check`/`moon test`；失败时报出 gate 名和日志尾部。
- Did: 写 `tests/m3-next.ps1`；在 `.sonata/plan` 记录批准状态；运行总 gate。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` exit 0；输出依次 `PASS m3-hooks`、`PASS m3-pi`、`PASS m3-dsh`、`PASS m3-dsh-sandbox`、`PASS m3-upstream-replay`、`PASS core ctx_* list`、`PASS DSH expected ctx_* list`、`PASS moon check`、`PASS moon test`、`M3_NEXT_OK`。
- Outcome: done

