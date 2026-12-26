# Caption: M2 第一段 — 会话连续性、hook.pre 与管理工具

- Task: 继续 context-moon 实现：完成 M2 的第一条竖切——`session.start/prompt/compact/state/end` 与有界状态块、`hook.pre`（大文件整读拦截 / 有范围放行 / fail-open）、`ctx_stats`/`ctx_purge`/`ctx_doctor` 三个管理工具与 `doctor` CLI。本轮不做 daemon 空闲退出、句柄池、并发 in-flight、`ctx_execute`、真实宿主接入（M3）。
- Criteria: (1) 会话事件（prompt/edit/cmd/toolerr/index）可写入 `events`，`session.start/prompt/compact/state/end` RPC 可用；`ctx_resume` 无 seq 返回从 journal 生成的**有界（≤2048 字节）且确定性**状态块，重启后仍可重建，session 间不泄漏； (2) `hook.pre`：无 offset/limit 且 >16KB 的整文件读取返回 deny，有范围读取/小于阈值返回 allow；daemon 不可用或内部失败时 hook 放行；CLI `hook --agent claude-code` 的 PreToolUse fixture 返回 deny 形状且拒绝文案不推荐未实现的 `ctx_execute`； (3) 工具 `ctx_stats`/`ctx_purge`/`ctx_doctor` 经 MCP 与 `tool.call` 可用：stats 基于 DB 数据、purge 后 sources/chunks/chunks_tri/line_units/events 与 FTS 无残留、doctor 只读并报告 schema/integrity； (4) `doctor` CLI 只读、退出码 0/1 正确； (5) 新 gate 覆盖多会话隔离、100KB 级输出索引、purge 后完整性；`moon check`/`moon test` 绿； (6) 文档（M2-FINDINGS/IMPLEMENTATION/README）与提交完成。
- Gate: 每一项自带 gate；总 gate 为 `tests/m2-gate.ps1` 输出（另见各 probe）、`moon check --target native`、`moon test --target native`。
- Flow: A (code)
- Approved: 用户上一轮回复「继续」，上一条最终回复列明下一步是 M2（会话连续性、hook.pre、状态块、stats/purge/doctor、空闲退出与句柄池/并发）；本轮按该方向只做所列第一段，不扩大到 M3/执行工具。

## Plan
- [x] 1. `core/session` + daemon `session.start/prompt/compact/state/end` + `ctx_resume` 有界确定性状态块 — gate: session probe 写出事件、状态块 ≤2048 字节且两次/重启后字节一致、session 隔离
- [x] 2. `hook.pre` 策略 + CLI `hook --agent claude-code` 的 PreToolUse 映射 — gate: >16KB 无范围 read deny、有范围/小文件 allow、fail-open；fixture 输出宿主可接受的 deny 形状
- [x] 3. `core/admin`：`stats`/`purge`/`doctor` 及工具接入 — gate: stats 来自 DB、purge 后各表与 FTS 无残留、doctor 只读；经 MCP 与 tool.call 可用 | owner: admin-core
- [x] 4. `doctor` CLI 只读入口 — gate: 健康库 exit 0、损坏/不支持 schema exit 1、无写入副作用
- [x] 5. 验收 gate：多会话隔离、100KB 级输出索引、daemon 重启状态块、purge 后完整性 — gate: `tests/m2-gate.ps1` 全 PASS
- [x] 6. M2 文档与提交 — gate: 更新 IMPLEMENTATION M2 勾选与 `docs/M2-FINDINGS.md`，`moon check`/`moon test` 通过，commit 完成 (entry 7)

## Dispatch
| item | owner | write scope | wave | gate |
|---|---|---|---|---|
| 3（core/admin 包） | admin-core | `core/admin/**`、`spike/admin_probe/**` | 1 | stats/purge/doctor probe 通过；purge 后 FTS/表一致（已收集，见 entry 4） |

## 1. 调查：M2 起点
- Saw: M1 已关闭（`b6de7b8`），M2 清单尚未开始；现有 daemon 支持 health/hook.post/tool.call/shutdown，`ctx_resume` 无 seq 只是最近 5 条事件摘要；`events` 只有 hook.post 写 cmd 事件；CLI hook 只处理 PostToolUse；`ctx_stats/purge/doctor` 与 doctor CLI 未实现。
- Decided: 本轮只做 M2 第一段（session/状态块、hook.pre、stats/purge/doctor、doctor CLI、验收 gate）；空闲退出、句柄池、并发 in-flight、owner/cleanup 共存、真实宿主接入留下轮。`core/admin` 作为独立包派给 admin-core，其余由主代理实现。
- Did: 读 M1 close/当前源码布局；写本 ledger；派发 `admin-core`。
- Evidence: `git log -1` → `b6de7b8`；`docs/M1-FINDINGS.md` §4 列出 M2 待办；`core/tools/tools.mbt` 中 `ctx_resume` 无 seq 为 `SELECT ... LIMIT 5`。
- Outcome: done

## 2. 会话连续性 + 状态块（item 1）
- Saw: 新增 `core/session`：`start` 写共享 `meta` 的 `hint:<session>:resume-hint`，`prompt` 写 `events(kind=prompt)`，`state_block` 从当前 session 的 events（`seq DESC`）生成确定性的有界文本（≤2048 字节），prompt 短行整行内联，其他大事件只给 `ctx_resume(seq=N)` 指针，不截断行；daemon 新增 `session.start/prompt/compact/state/end` 五个 op；`ctx_resume` 无 seq 改走状态块。
- Decided: 状态块只基于 DB 的 journal，不依赖进程内存；同一 session 的事件按 `seq DESC` 固定顺序；事件行要么整行、要么指针，预算不足就停止追加（不切半行）。`session.end` 仅确认；session compact 直接返回同一状态块（M2 不做额外摘要）。
- Did: 新增 `core/session/{moon.pkg,session.mbt}`；`core/tools` 接入 `@session.state_block`；`daemon` 增加 session handler 与 op 列表；新增 `spike/session_probe`；新增 session 请求 fixtures（`tests/fixtures/session-*.json`）。
- Evidence: `moon run --target native spike/session_probe -- _build/session-probe/session.db` → `state bytes=370 lines=4`，`PASS start_notice`、`state_deterministic`、`state_bounded`、`state_has_prompt`、`state_has_pointer`、`state_does_not_truncate_big_event`、`state_session_isolation`、`SESSION_OK`；`rpc_probe rawfile` 对 `session.start/prompt/state/compact/end/other-state` 全部 `ok:true`；daemon 重启后 `session.state` 仍返回 `remember session A`（`tests/m2-gate.ps1` step 7）。
- Outcome: done

## 3. hook.pre + CLI PreToolUse（item 2）
- Saw: `daemon` 新增 `hook.pre`：仅对 read 类工具；`hasRange` 为 true 放行；无范围时用 Win32 `GetFileAttributesExW` 取文件大小，>16384 字节返回 deny + 只建议 ranged read 的文案（不出现 `ctx_execute`）；stat 失败/非文件放行。CLI `hook` 读取 PreToolUse 的 `tool_input.file_path`/`offset`/`limit`，调用 RPC 后输出 `hookSpecificOutput.permissionDecision=deny` 形状；任何 RPC 失败静默放行。
- Decided: 只拦截 `read`/`read_file` 且无 offset/limit 的整读；错误输出/其它工具放行；M2 未实现 `ctx_execute`，拒绝文案绝不推荐它。
- Did: `daemon/stub.c` 增加 `cm_daemon_file_size`；`daemon/daemon.mbt` 增加 `handle_hook_pre` 与 op；`cmd/context-moon/runner.mbt` 增加 PreToolUse 分支；新增 `tests/fixtures/hook-pretooluse-{big,ranged,small}.json`；M2 gate 在 step 3 生成 `_build/m2/big.txt`（20000 bytes）。
- Evidence: `tests/m2-gate.ps1` step 3：`PASS whole read >16KB denied without ctx_execute advice`、`PASS ranged read allowed`、`PASS small whole read allowed`、`PASS hook.pre fail-open when daemon unavailable`；大文件 hook 输出为 `permissionDecision=deny` 且 exit 0。
- Outcome: done

## 4. core/admin 与工具接入（item 3，子代理 admin-core）
- Saw: 子代理交付 `core/admin`（`stats`/`purge`/`doctor`；stats 全部 SQL 聚合；purge 单事务删除 events/sources/chunks/chunks_tri/line_units，contentless `chunks_tri` 用 FTS5 delete 命令、project 用 delete-all，提交前对三张 FTS 跑 integrity-check；doctor 只读检查 user_version/integrity/FTS5/表行数）并写了 `spike/admin_probe` + `verify.mjs`，实测 `ALL PASS (140 checks)`。我将其接入 `core/tools` 为 `ctx_stats`/`ctx_purge`/`ctx_doctor`，并加 `list_tools` schema。
- Decided: `ctx_purge` 只允许 `session=true`（当前 session，防越权）、`source=<label>`、`project=true`，且必须恰好一个；`ctx_purge`/`ctx_doctor` 保持 tool.call 的文本结果；admin doctor 保留 `raise AdminError` 签名但把 DB 问题转为文本，便于 doctor CLI 退出码判断。
- Did: 子代理写 `core/admin/**`、`spike/admin_probe/**`；我改 `core/tools/{moon.pkg,tools.mbt}` 增加三个工具与 `@admin` 依赖；`cmd/context-moon` 增加 `@admin`/`@store`/`@project` 依赖与 doctor 命令。
- Evidence: `node spike/admin_probe/verify.mjs` → `ALL PASS (140 checks)`；MCP 实测（`tests/m2-gate.ps1` step 4）：`PASS ctx_stats`、`PASS ctx_doctor tool`、`PASS ctx_purge`、`PASS purge removed FTS hits`；独立 DB 验证 `M2_DB_OK`（purge 后 session 五表为 0、FTS 无 `purgefeather`、其他 session 数据保留、integrity ok）。
- Outcome: done

## 5. doctor CLI（item 4）
- Saw: 新增 `context-moon doctor [--cwd <dir>]`：用 `core/project` 找项目库路径，文件不存在/非 v12/corrupt 返回 exit 1 并打印 `doctor:` 错误；健康库用 `Store::open_readonly`（新增 `Db::open_readonly`/`Store::open_readonly`）打开后调用 `@admin.doctor`，`result = OK` 则 exit 0，否则 exit 1。只读打开不创建 schema、不改 journal mode。
- Decided: doctor 不自动启动 daemon、不需要 daemon；只读打开已有 v12 库；测试同时覆盖健康库、损坏文件、错误 schema 版本（v11）。
- Did: `core/sqlite` 增加只读 open（shim + MoonBit wrapper）；`core/store` 增加 `Store::open_readonly`；`cmd/context-moon/{runner.mbt,stdio_stub.c,moon.pkg,main.mbt}` 增加 doctor；`spike/rpc_probe` 增加 `rawfile` 以支撑 session RPC 测试。
- Evidence: `tests/m2-gate.ps1` step 5：`PASS doctor healthy DB`（exit 0，输出 `result = OK`、`user_version = 12`）、`PASS doctor corrupt DB exit 1`；另测 `PRAGMA user_version=11` 的副本 → exit 1 且输出 `unsupported schema user_version 11`；`doctor` 没有 daemon 也能运行。
- Outcome: done

## 6. M2 验收 gate（item 5）
- Saw: 新增 `tests/m2-gate.ps1` 串起：daemon + session RPC/状态块、100KB PostToolUse 替换与检索、hook.pre deny/ranged/small/fail-open、admin 三工具、doctor CLI、独立 DB 校验、shutdown/重启后状态块；并新增 `tests/fixtures/verify_m2_gate.mjs`。
- Decided: 在 gate 中把“100KB”做成实际 2500 行（约 118KB）Bash 输出；DB 校验断言 `sources` purge 清零、FTS 无残留、`sess-A` 事件保留、`big-session` 2000+ chunks、`chunks_tri` 可查、integrity ok。
- Did: 初版 gate 因 verifier 设 `bytes > 100000` 而失败（2000 行实际 94892 bytes），改为 2500 行后通过；gate 的 Fail 清理 daemon 漏掉 `$script:daemonProc = $p`，导致失败时 daemon 残留使 wrapper 挂起，已补上；错误输出改为落文件避免管道被 daemon 继承而阻塞。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File tests/m2-gate.ps1` → 全 PASS，末行 `M2_GATE_OK`（exit 0）；`M2_DB_OK`；无残留 daemon；全仓 `moon check --target native` exit 0、`moon test --target native` → 30/30。
- Outcome: done

## 7. 固化 M2 文档并提交（item 6）
- Saw: M2 第一段的实现与 gate 已稳定；`core/store` 的句柄池、daemon 空闲退出/并发 in-flight、owner/cleanup 共存仍未做，不能在 IMPLEMENTATION 中勾成完成。
- Decided: 新增 `docs/M2-FINDINGS.md`，IMPLEMENTATION 的 M2 前四项（session、hook.pre、admin 工具、doctor CLI）勾选并附证据/限制；daemon 空闲退出/句柄池/并发压力/owner 共存与“更多错误分类”保留未勾选并写部分完成说明。
- Did: 新增 `docs/M2-FINDINGS.md`；更新 `docs/IMPLEMENTATION.md` M2 条与状态行；更新 `docs/README.md` 文档地图；清理临时测试数据脚本不进入仓库；运行最终 check/test。
- Evidence: `moon check --target native` exit 0（0 errors）；`moon test --target native` → `Total tests: 30, passed: 30, failed: 0.`；`tests/m2-gate.ps1` → `M2_GATE_OK`；`node spike/admin_probe/verify.mjs` → `ALL PASS (140 checks)`；无残留 daemon。
- Outcome: done

## Close
- Gate: `moon check --target native` exit 0；`moon test --target native` → 30/30；`tests/m2-gate.ps1` → `M2_GATE_OK`；`spike/session_probe` → `SESSION_OK`；`node spike/admin_probe/verify.mjs` → `ALL PASS (140 checks)`；M2 DB 独立校验 `M2_DB_OK`。
- Criteria: (1) `core/session` 写出 events、`session.start/prompt/compact/state/end` RPC 可用；`ctx_resume` 无 seq 返回 ≤2048 字节、两次调用一致、重启后仍可重建、session 隔离（session probe + gate step 1/7）✓；(2) `hook.pre` 20KB 整读 deny、ranged/小文件 allow、daemon 不可用 fail-open、文案无 ctx_execute（gate step 3）✓；(3) `ctx_stats`/`ctx_purge`/`ctx_doctor` 经 MCP 与 tool.call 可用；stats 来自 SQL、purge 后五表与 FTS 无残留且其它 session 保留、doctor 只读（gate step 4/6 + admin 140 检查）✓；(4) doctor CLI 健康 exit 0、损坏/不支持 schema exit 1（gate step 5 + v11 副本）✓；(5) M2 gate 覆盖多会话隔离、约 118KB PostToolUse 输出、重启状态块、purge 后完整性（gate step 2/6/7）✓；(6) `M2-FINDINGS`/IMPLEMENTATION/README 更新并提交 ✓。
- Dead ends: PowerShell 5.1 向原生 exe 传含引号的 JSON 参数会丢引号（session RPC 全部 `invalid JSON`）→ `rpc_probe` 增加 `rawfile` 从文件读请求；初始 M2 DB verifier 断言 `bytes > 100000` 而 2000 行实际 94892 → gate 输出改为 2500 行；gate 的 `Fail` 清理没有真正拿到 daemon 进程（`$script:daemonProc` 漏赋值），失败时 daemon 残留并继承管道使外层 `Out-String` 挂起 → 补 `$script:daemonProc = $p` 并改用日志文件重定向；`hook` 平台/事件全局重命名曾影响 MCP 的 `method` 字段（M1 已记）；子代理在跑时不可 `git add -A`（M1 教训）。
- Unverified: daemon 空闲退出、Store 句柄池、并发 in-flight、多进程 10 万级压力验收、上游 owner/cleanup 共存；`ctx_resume` 状态块只是最新事件优先的 M2 最小实现（非上游完整评分/衰减）；`session.compact` 返回同一状态块、`session.end` 仅确认；`hook` 只覆盖 Claude PostToolUse（stdout 对象）与 PreToolUse（read 整读），fixture 为手工构造非真实录制；MCP 会话身份来自进程环境；`doctor` 的真实磁盘损坏/`integrity_check != ok` 分支未实测；上游 context-mode@2.2.25 fixture 仍未重生成；DSH/Codex/Pi 真实宿主接入属 M3；Unix socket/跨用户 ACL 未测。
