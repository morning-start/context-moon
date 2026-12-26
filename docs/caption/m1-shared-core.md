# Caption: M1 — 共享核心竖切

- Task: 继续 context-moon 实现：完成 [IMPLEMENTATION.md](../IMPLEMENTATION.md) 的 **M1 共享核心竖切**：`core/project`（projectKey/worktree）、`core/index`（分块 + FTS 写入/检索）、共享 daemon 与 RPC v1（`health`/`hook.post`/`tool.call`）、CLI/MCP/hook 入口、`ctx_index`/`ctx_search`/`ctx_resume(seq)`，并验证 fail-open、重启后数据仍在、会话隔离。本轮不做 M2 的完整 session/journal/状态块/`stats`/`purge`/`doctor`，也不改 `dsh-context-enhance`。
- Criteria: (1) `core/project` 对本仓库算出的 `projectKey=5cda1540e92d2396`、worktree 路径与上游一致，非 git 目录回退有测试；(2) `core/index` 在单事务中写 `sources/chunks/chunks_tri/line_units`，FTS 可检索、node:sqlite 可读、integrity ok；(3) `context-moon daemon` 可启动/单实例/端点工作，RPC v1 `health` 返回协议/schema/版本，`hook.post` 对 >4096 字节文本先入库再返回 replace，`tool.call` 支持三个工具；daemon 重启后索引仍在；(4) `context-moon`/`context-mode` 双名保持；`server|mcp` 的 MCP stdio 握手与 `tools/list`（含 3 个工具）/`tools/call` 通过；`hook --agent claude-code` 用录制的 PostToolUse fixture 走通替换；(5) hook 路径在 daemon 不可用/写入失败时保持原结果（fail-open），工具路径返回清晰错误；(6) `moon check`/`moon test` 绿，M1 笔记与验收证据落盘并提交。
- Gate: 每个计划项自带 gate；总 gate 为各项实测输出 + `moon check --target native` + `moon test --target native`。
- Flow: A (code)
- Approved: 用户在上一轮回复「继续」，且上一条回复已明确下一步就是 M1（core/project、core/index、daemon+RPC v1、server/mcp/hook 入口与三个工具）；本轮 follow-up 的两次 ask_user_question 等待均超时，按已明确的 M1 范围执行（未扩大范围）。

## Plan
- [x] 1. `core/project`：git common dir / worktree / projectKey（SHA-256 + realpath），非 git 回退 — gate: 本仓库 projectKey=5cda1540e92d2396，worktree=E:/Workplace/AI/context-moon；非 git 临时目录用例通过 | deps: 无 (entry 4)
- [x] 2. `core/index`：按行分块写入 sources/chunks/chunks_tri/line_units（事务、FTS、snippet 检索）— gate: probe 写入后 FTS 命中、行数与 spans 一致、`integrity_check=ok`、node:sqlite 读回 | deps: 无（实测不依赖 project，原 deps:1 撤销） (entry 3)
- [x] 3. 传输层产品化：Windows 命名管道 RPC 服务/客户端（含单实例、长度安全、优雅关闭、自动拉起所需 spawn）+ 数据目录/端点路径约定 — gate: daemon/client 最小往返测试通过，单实例拒绝，重启清理 | deps: 1 (entry 5)
- [x] 4. daemon + RPC v1：`health`、`hook.post`、`tool.call` 路由，日志、错误语义、自动启动握手 — gate: 通过 CLI 启动 daemon 后 RPC 三操作均返回正确响应，daemon 重启后数据仍在 | deps: 3
- [x] 5. `core/tools`：`ctx_index`（content/path）、`ctx_search`（queries/scope）、`ctx_resume(seq)` — gate: 三个工具经 `tool.call` 与 MCP 都可用；session 隔离测试通过 | deps: 2,4
- [x] 6. CLI 兼容入口：双名保留；`server|mcp` MCP stdio 握手 + `tools/list`/`tools/call`；`hook --agent claude-code`（录制 PostToolUse fixture）— gate: MCP 握手与工具调用通过；fixture hook 返回替换结果且原文可检索 | deps: 4,5
- [x] 7. 失败路径与验收：hook fail-open（daemon 不可用/写入失败返回原结果）、工具错误、`moon test` 覆盖 — gate: 两类失败注入均不改原结果；测试全绿 | deps: 5,6
- [ ] 8. M1 文档与提交 — gate: 更新 IMPLEMENTATION M1 勾选与 `docs/M1-FINDINGS.md`，`moon check`/`moon test` 通过，commit 完成 | deps: 1,2,3,4,5,6,7

## Dispatch
| item | owner | write scope | wave | gate |
|---|---|---|---|---|
| 1 | project-core | `core/project/**`（仅此目录） | 1 | 本仓库 projectKey=5cda1540e92d2396；非 git 回退；SHA-256 已知向量 |
| 3 | ipc-core | `core/ipc/**`、`spike/ipc_core_probe/**` | 1 | 命名管道服务/客户端往返、单实例拒绝、重连/清理通过 |

## 1. 调查：M1 起点与可用基础
- Saw: M0 已关闭（`2c32801`），当前 M1 清单 8 条均未开始；现有生产代码只有 `core/sqlite`（vendored SQLite 3.49.1 + FTS5）、`core/store`（v12 schema + Store::open）、`cmd/context-moon`（只做 help/version 的最小 CLI）；spike 里有 SQLite/并发/IPC 验证；`moonbitlang/core/json` 可用（parse/stringify + Json 类型）；core 没有 fs/process 包，路径/进程/stdio 需要走 native C shim。
- Decided: 先按 [IMPLEMENTATION.md] 的 M1 做共享核心竖切，不跳进 M2；本轮目标是一个真实入口跑通：CLI 启动 daemon → hook.post 入库 → tool.call 检索，并保留 M0 的双名与 schema 兼容。
- Did: 读取 M1 清单与文档、核对 core 包、计算本仓库的 projectKey；写本 ledger；未改代码。
- Evidence: `git rev-parse --path-format=absolute --git-common-dir` → `E:/Workplace/AI/context-moon/.git`；Node realpath+sha256 → `realpath=E:\Workplace\AI\context-moon\.git`、`projectKey=5cda1540e92d2396`（与上游 fixture 目录 `projects/5cda1540e92d2396` 一致）；`moonbitlang/core/json` mbti 有 `parse(StringView...)` 与 `Json::stringify`。
- Outcome: done
## 2. 方案确认与派发
- Saw: 用户上一轮回复「继续」，上一条回复已列明下一步 M1 范围；本轮两次 `ask_user_question` 等待（2 分钟、10 分钟）均超时未获选择。
- Decided: 按已明确的 M1 范围执行（不增加 M2 内容）：`core/project`、`core/index`、传输层、daemon/RPC、三个工具、MCP/hook 入口、fail-open、文档。第 1 项与第 3 项路径不相交，作为第一波并行派发；我自己做 `core/index`。
- Did: 更新 Approved、Plan owner 与 Dispatch 表；派发 `project-core`、`ipc-core`。
- Evidence: 本条 Dispatch 表；`list_agents` 随后显示两个子代理 running。
- Outcome: done
## 3. core/index 分块写入与 FTS 检索
- Saw: `core/index` 首次实现后 probe 在插入阶段挂死；用临时 stderr 追踪定位到自写的 helper `bind_text`/`bind_int` 与 `@store.Stmt` 方法同名，`stmt.bind_text(...)` 被解析成调用本地 helper 自身，无限递归。重命名为 `st_bind_text`/`st_bind_int` 并把方法调用改回 `stmt.bind_text(...)` 后恢复正常。另修正：`IndexError`/`StoreError` 需要 `pub(all)` 才能跨包构造；`iso8601` 参数应为 Int64；`to_bytes` 已弃用，统一用 `@utf8.encode`/`decode_lossy`。
- Decided: M1 分块采用最小可用策略：每个非空行一个 chunk（超过 4096 字节的行按 UTF-8 边界切分），每行同时写一条 line_units；同一 `sources` 行记录 chunk/unit 行号区间；写在单个 `BEGIN IMMEDIATE` 事务里。检索用 FTS5 `MATCH` + `snippet()`，scope 过滤在 SQL 中执行。暂不实现上游完整 Markdown/代码分块算法，列为 M1 未验证项/后续对齐项。
- Did: 新增 `core/index/{moon.pkg,index.mbt}`、`spike/index_probe/{moon.pkg,main.mbt}`、`tests/fixtures/verify_index_probe.mjs`；`core/store` 的 `StoreError` 改为 `pub(all)`；删除临时 `spike/index_debug` 与调试日志（core/sqlite/shim.c 恢复原状）。
- Evidence: `moon run --target native spike/index_probe -- _build/index-probe/index.db` 退出 0：`chunks=5 units=5 bytes=5088`，`PASS oversized_line_split_into_chunks`、`units_match_chunks`、`bytes_total_matches_utf8`、`source_chunk_count`、`source_chunk_lo_equals_unit_lo`、`source_chunk_hi_equals_unit_hi`、`fts_hit`、`snippet_has_term`、`hit_label`、`session_isolation`、`worktree_scope_finds_other_session`、`integrity_check_ok`、`INDEX_OK`；`node tests/fixtures/verify_index_probe.mjs _build/index-probe/index.db` → `PASS source_present ... INDEX_READER_OK`。
- Outcome: done

## 4. core/project 项目解析（子代理 project-core）
- Saw: `core/project` 实现并测过：`resolve(String)` 返回 root/worktree/project_key/common_dir；本仓库结果 `E:\Workplace\AI\context-moon`、common dir `...\.git`、projectKey=5cda1540e92d2396，与 Node `realpathSync.native` + sha256 一致；非 git 临时目录、真实 `git init` / `git worktree add`、不存在子路径、junction、大小写、正斜杠共 15 个路径与 Node 对比 `MISMATCHES=0`；SHA-256 用空串/abc/长串/中文等向量与 Node 交叉验证；`moon test core/project --target native` 14/14。
- Decided: 接受该实现；不调用 `git` 进程，只读 `.git`/`gitdir:`/`commondir` 元数据；realpath 用 `GetFinalPathNameByHandleW(VOLUME_NAME_DOS)` 对齐 `fs.realpathSync.native`。POSIX 分支已写但本机未编译验证（记入未验证）。
- Did: 子代理写 `core/project/{moon.pkg,project.mbt,path.mbt,sha256.mbt,shim.c,project_wbtest.mbt,pkg.generated.mbti,README.md}`；我修正了提交 `6b285c5` 中该子代理在制品被提前带入的问题（`shim.c` 当时是半成品，child 已修复；见 entry 6 的教训），并在合并树跑 `moon check`/`moon test`。
- Evidence: `moon test core/project --target native` 14 passed；全仓 `moon test --target native` → `Total tests: 30, passed: 30, failed: 0`；`moon check --target native` exit 0（11 warnings 均为 core/index 的冗余修饰，非本包）；probe 输出 `5cda1540e92d2396|E:\Workplace\AI\context-moon|E:\Workplace\AI\context-moon|E:\Workplace\AI\context-moon\.git`。
- Outcome: done

## 5. core/ipc 传输层（子代理 ipc-core）
- Saw: `core/ipc` 实现 Windows 命名管道（SID 派生端点 + 受保护 DACL）、单实例 `Local\` 互斥体、按行 UTF-8 协议（16 MiB 上限、跨缓冲行、EOF 语义）、`connect` 重试、`spawn_detached`/`quote_arg`、`ensure_dir`；gate 实测 A–F 全过（含 152016 字节长行、双客户端顺序、第二实例拒绝、重连、重启、detached spawn 带空格参数），`moon test core/ipc --target native` 8/8。
- Decided: 接受该包作为 M1 传输层；明确限制：`accept` 顺序服务一个 Conn（客户端可排队连接，但 daemon 一次只处理一个连接/请求），没有 accept/read/write 超时；README 已把这些写清。M1 的 daemon 按“客户端读完响应即关闭”的短连接模式使用；真正多路并发处理留到 M2/后续。仅 Windows；Unix 未实现。
- Did: 子代理写 `core/ipc/{README.md,ipc_stub.c,ipc.mbt,server.mbt,client.mbt,singleton.mbt,process.mbt,fs.mbt,ipc_wbtest.mbt,moon.pkg,pkg.generated.mbti}` 与 `spike/ipc_core_probe/**`；我在合并树独立跑 gate。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_core_probe\gate.ps1` → `GATE_OK (key=core-gate-32088)`，gate exit=0；`moon test core/ipc --target native` → 8 passed。
- Outcome: done

## 6. 合并教训与提交修复
- Saw: 子代理尚未结束时，我在提交 `6b285c5` 用了 `git add -A`，把 `core/project/shim.c` 的半成品（缺花括号/函数头）和 `core/ipc` 在制品一起带进提交；project-core 完成时在报告中指出 HEAD 上 `core/project/shim.c` 无法编译，并已在工作区修复。
- Decided: 子代理在跑时不再 `git add -A`；只为自己的文件显式 `git add`。等子代理完成后重跑全仓 check/test，并把修复补进提交。
- Did: 收集 project-core/ipc-core；在合并树重跑 `moon check`/`moon test`/`ipc_core_probe/gate.ps1`；把 `core/project/shim.c` 修复与 `core/index/pkg.generated.mbti` 重新生成的结果一并提交。
- Evidence: `git status --short` 只余 `M core/index/pkg.generated.mbti`、`M core/project/shim.c`；`moon test --target native` → 30/30；`GATE_OK (key=core-gate-32088)`。
- Outcome: done

## 7. daemon + RPC v1（health / hook.post / tool.call）
- Saw: 新增 `daemon` 包与 CLI 的 `daemon` 子命令；`daemon` 用 `core/ipc` 的 SID 端点与 `Local\` 互斥体做单实例，读 `CONTEXT_MODE_DATA_DIR`/`%USERPROFILE%` 确定数据根，项目库路径用 `core/project.project_key`；支持 `health`、`hook.post`、`tool.call`、`shutdown` 四个 op。`hook.post` 对 >4096 字节文本先 `@index.index_text`（事务）再写 cmd 事件，成功后才返回 replace；索引/事件失败或 store 打开失败返回 allow。`health` 实测返回 `protocol=1`、`schema=12`、`version=0.1.0`。
- Decided: M1 的 daemon 采用“顺序 accept/一次一个 Conn”的短连接模式（core/ipc 限制），客户端每次请求连接后关闭；未做协议版本拒绝/幂等/并发池，版本比较与并发处理记入未验证/后续。自动拉起放在 CLI 客户端：连接失败 → 读取自身 argv[0] → `spawn_detached(exe, "daemon")` → 5s 内重连；`CONTEXT_MOON_NO_AUTOSTART=1` 仅用于故障注入。
- Did: 新增 `daemon/{moon.pkg,daemon.mbt,stub.c}`；`cmd/context-moon` 增加 `daemon` 分支；新增 `spike/rpc_probe`（health/shutdown/raw）。
- Evidence: `tests/m1-gate.ps1` step 1：`health` 返回 `...protocol:1,schema:12...`；step 2 第二 daemon 被拒（exit 2、`SERVER_REFUSED`）；step 7 `shutdown` 后进程 exit 0；step 7 重启后 `ctx_search` 仍能找回 `portermarker`。`spike/rpc_probe health` 单独输出健康结果。
- Outcome: done

## 8. core/tools：ctx_index / ctx_search / ctx_resume
- Saw: `core/tools` 实现三个工具与 `list_tools()` schema：`ctx_index` 支持 content/path/source（path 用 `_wfopen` UTF-8 读文件），`ctx_search` 支持 queries/scope（session/worktree/project），`ctx_resume` 支持 seq 取单条事件、无 seq 返回最近 5 条事件摘要；未知工具/未知参数/错误类型都返回 ToolError。`spike/tools_probe` 全部 PASS：`ctx_index_content`、`ctx_index_path`、`ctx_search_session`、`ctx_search_session_isolation`、`ctx_search_default_worktree`、`ctx_resume_seq`、`ctx_resume_summary`、`unknown_argument_rejected`、`unknown_tool_rejected`、`integrity_check_ok`。
- Decided: 工具通过 `store` + 传入的 `(session_id, worktree, agent)` 工作；身份不从工具参数读取。`ctx_resume` 无 seq 只是 M1 的最小摘要，不是 M2 的有界状态块（后者要做确定性评分/整行指针）。
- Did: 新增 `core/tools/{moon.pkg,tools.mbt,stub.c}` 与 `spike/tools_probe/**`。
- Evidence: `moon run --target native spike/tools_probe -- ...` 输出 `TOOLS_OK`，10 个 PASS；`tests/m1-gate.ps1` step 3 经 MCP 调用 `ctx_index`/`ctx_search` 成功；`verify_m1_db.mjs` 读回 mcp source/chunks。
- Outcome: done

## 9. CLI 兼容入口：MCP stdio / bare-pipe / hook
- Saw: `cmd/context-moon` 增加 `runner.mbt` 与 `stdio_stub.c`：`server|mcp` 走 MCP stdio（initialize、notifications/initialized、tools/list 返回 3 个工具、tools/call 转发 `tool.call`），无参数且 stdin 非 TTY 时走同一 MCP 循环（bare-pipe），`hook --agent claude-code` 读 stdin PostToolUse JSON、提取 tool_response、调用 `hook.post`、按上游形状返回 `hookSpecificOutput.updatedToolOutput.stdout = pointer`（tool_response 无 stdout 时退化为 additionalContext）；短连接 RPC 每次连接后关闭；连接失败时 hook 静默放行。
- Decided: M1 的 hook 只覆盖 Claude PostToolUse 的 stdout/对象形状；其它事件、PreToolUse、错误输出细分与 DSH 适配留给 M2/M3。MCP `tools/call` 的会话身份来自 `CONTEXT_MOON_SESSION_ID`/`CLAUDE_SESSION_ID` 环境（进程级），不读工具参数；这是 M1 的桥接限制。
- Did: 新增 `cmd/context-moon/{runner.mbt,stdio_stub.c}`；`main.mbt` 接入 daemon/server/mcp/hook 与 bare-pipe 判断；`moon.pkg` 增加 daemon/tools/ipc/json/utf8 与 native-stub；保留 M0 的 `cli.mbt` 旧命令与 8 个测试。
- Evidence: `tests/m1-gate.ps1` step 3：MCP 输出包含 3 个工具名与 `Indexed`/`Matches in scope session`/`quillfeather`；step 4 hook 输出包含 `updatedToolOutput`/`indexed as` 且长度 < 2000；单独 bare-pipe 测试（stdin 管道、无参数）返回 `tools/list` JSON；`--version`/`--help` 旧行为未变（M0 gate 仍可用）。
- Outcome: done

## 10. 失败路径与验收
- Saw: 用 `tests/m1-gate.ps1` 做失败注入：step 6a 设 `CONTEXT_MOON_NO_AUTOSTART=1` + 独立 key（无 daemon）→ hook exit 0、stdout 为空（放行）；step 6b 在 `_build/m1-gate-fail/projects` 放一个普通文件使项目 dir 无法创建/打开 → hook exit 0、stdout 为空（放行）；step 7 关闭 daemon 再重启后索引仍在。全仓 `moon test --target native` → `Total tests: 30, passed: 30, failed: 0.`。
- Decided: 把 step 6b 记为“数据库打开/写入失败”的路径（实际注入在项目目录打开阶段，不是事务中途）；事务中途失败的回滚由 `core/index` 的 BEGIN/COMMIT/ROLLBACK 代码保证，未做单独故障注入。工具错误路径由 `spike/tools_probe` 的未知参数/未知工具用例覆盖。
- Did: 新增 `tests/fixtures/{hook-posttooluse.json,mcp-m1-input.jsonl,mcp-m1-restart.jsonl,verify_m1_db.mjs}` 与 `tests/m1-gate.ps1`；运行 gate 与全量测试。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m1-gate.ps1` → 全部 PASS，末行 `M1_GATE_OK`（exit 0）；`moon test --target native` → 30/30。
- Outcome: done

## 11. 固化 M1 结论并更新文档
- Saw: M1 的 7 个实现项均有实测证据；需要把结论、限制、未验证项写入新文档，并把 IMPLEMENTATION 的 M1 清单按真实状态勾选（不能把句柄池等未做项勾成完成）。
- Decided: 新增 `docs/M1-FINDINGS.md`；IMPLEMENTATION 的 `core/store` 条因“句柄池未实现”保留未勾选，其余按实现勾选并写限制；README 文档地图加入 M1-FINDINGS。
- Did: 新增 `docs/M1-FINDINGS.md`；更新 `docs/IMPLEMENTATION.md` 的 M1 条与状态行；更新 `docs/README.md`；清理 `core/index` 结构体字段冗余 `pub` 与 CLI 未使用的 `mcp_result`；重跑全量 check/test、M1 gate 与双名 gate。
- Evidence: `moon check --target native` exit 0（0 errors，1 warning）；`moon test --target native` → `Total tests: 30, passed: 30, failed: 0.`；`tests/m1-gate.ps1` → `M1_GATE_OK`（exit 0）；`cmd/context-moon/gate.ps1` → `GATE_OK dual-name ...`（exit 0，sha256=24F3EFE2...）；无残留 daemon 进程。
- Outcome: done

## Close
- Gate: `moon check --target native` exit 0；`moon test --target native` → 30/30；`tests/m1-gate.ps1` → `M1_GATE_OK`；`cmd/context-moon/gate.ps1` → `GATE_OK`；`spike/tools_probe` → `TOOLS_OK`；`spike/index_probe` + `verify_index_probe.mjs` → `INDEX_OK` / `INDEX_READER_OK`；`spike/ipc_core_probe/gate.ps1` → `GATE_OK`。
- Criteria: (1) core/project：本仓库 projectKey=5cda1540e92d2396、worktree=E:\Workplace\AI\context-moon，非 git/junction/worktree/不存在路径与 Node 对比 0 差异，14 个单测 ✓；(2) core/index：事务写入 sources/chunks/chunks_tri/line_units、FTS/snippet、spans、integrity、node:sqlite 读回 ✓；(3) daemon：单实例、health(protocol1/schema12)、hook.post 先入库再 replace、tool.call 三工具、shutdown、重启后持久化（MCP 自动拉起）✓；(4) 双名 gate GATE_OK；MCP 握手/tools.list/3 工具/tools.call；hook --agent claude-code fixture 返回替换且完整入库 ✓；(5) fail-open：daemon 不可用、项目库打不开两种注入均 exit 0 且原结果不变；工具错误路径在 tools_probe 覆盖 ✓；(6) check/test 绿、M1-FINDINGS/IMPLEMENTATION/README 更新并提交 ✓。
- Dead ends: `core/index` 自写 helper 与 `@store.Stmt` 方法同名（`bind_text`/`bind_int`）导致 `stmt.bind_text(...)` 递归挂死，重命名/改回方法调用解决；全局重命名 `method` → `meth` 曾把 MCP 的 `opt_string(map, "method")` 改成 "meth" 导致 method not found，已修；提交 `6b285c5` 在子代理未完成时用 `git add -A` 带入半成品 `core/project/shim.c`，已在 74fe857 修复（教训：子代理在跑时不 git add -A）；`moon run` 不能边运行服务端边重链同一 exe（用构建产物）；`conn` 的 HANDLE 与 `cm_conn*` 类型不一致曾导致崩溃（子代理已修）；PowerShell Start-Process 退出码需先缓存 Handle。
- Unverified: core/store 句柄池（daemon 每请求 open/close）；daemon 并发 in-flight（一次一个 Conn，客户端可排队）；daemon 空闲退出/强制版本握手；事务中途写失败的注入；上游 context-mode@2.2.25 fixture 仍未重生成；hook 仅 Claude PostToolUse stdout 形状且 fixture 为手工构造（非真实会话录制）；MCP 会话身份来自进程环境（非宿主可信上下文）；旧 `hook <platform> <event>` 无逐事件映射；DSH/Claude/Codex/Pi 真实宿主接入（M3）；Unix socket/跨用户 ACL/压力长跑未测。
