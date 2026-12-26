# Caption: Context Mode 原生化开工（M0 技术底座验证）

- Task: 按 `docs/` 的设计启动 context-moon 实现：完成 [IMPLEMENTATION.md](../IMPLEMENTATION.md) 的 **M0 技术底座验证**——native 构建、内嵌 SQLite+FTS5、读取/写入上游 schema v12 样本库、本机 IPC 与单实例锁，并把选型与证据记录下来，为 M1 共享核心竖切铺路。本轮不做 M1 的完整 daemon/MCP/工具实现。
- Criteria: (1) `moon.mod` 目标改为 native，`moon build --target native` 退出 0 并产出可运行 exe；(2) 选定的 SQLite 绑定在本机 native 构建中跑通 FTS5（porter + unicode61、trigram、fts5vocab）、WAL、busy_timeout、事务、参数绑定；(3) 打开上游生成的 schema v12 `context.db` 读取 events/sources/chunks，写入的记录能被上游 reader 读回（或证明同一 schema 下的等价读取）；(4) 当前用户级命名管道 IPC 跑通，单实例锁阻止第二个 daemon，两个并发客户端都能拿到响应；(5) 选型结论与证据写入文档，M0 清单更新，`moon test`/`moon check` 绿，git 提交。
- Gate: 每个计划项自带 gate；总 gate 为本表各 gate 的实测输出 + `moon test` 全绿 + M0 笔记/清单落盘并提交。
- Flow: A (code)
- Approved: 用户于 2026-12-26 批准 M0 五项计划（ask_user_question 选择「批准，按此执行 M0」）

## Plan
- [x] 1. 把模板切到 native 目标并验证最小可执行文件 — gate: `moon.mod` 为 `preferred_target = "native"`，`moon build --target native` 退出 0 且产出 exe
- [x] 2. 选定并跑通内嵌 SQLite + FTS5 绑定（倾向 `moonbitstack/moonsqlite`，不满足则 vendored amalgamation + C FFI，记录取舍）— gate: spike 程序退出 0，打印 sqlite 版本并证明 FTS5 porter/trigram/fts5vocab、WAL、busy_timeout、事务、参数绑定全通过 | deps: 1
- [x] 3. 用上游 context-mode 生成/固化 schema v12 样本库并验证双向读写 — gate: 样本 `user_version=12`；我们的读取程序读出 events/sources/chunks；我们的写入经上游 reader（或上游 CLI/内部查询）读回；`PRAGMA integrity_check` ok | deps: 2
- [x] 4. 跑通当前用户级本机 IPC（Windows 命名管道）+ 单实例 + 并发连接 — gate: 两个并发客户端均收到正确响应；第二个 daemon 启动被单实例锁拒绝；退出后锁/端点可清理 | deps: 1
- [x] 5. 从空库按上游 DDL 建到 schema v12，并加 `core/store` 初始化接口 — gate: 新建空库后 `user_version=12`、必需表齐全、`integrity_check=ok`，能写入并读回 event/source/chunk | deps: 2
- [x] 6. SQLite 跨进程并发写不损坏 — gate: 两个进程各写 N 行均成功、总数=2N、`integrity_check=ok` | deps: 5
- [x] 7. 双名入口 `context-moon` / `context-mode` 启动到同一实现 — gate: 两个可执行名运行均 exit 0 且 `--version`/`--help` 行为一致 | deps: 1
- [x] 8. 固化 M0 结论并更新文档 — gate: 新增 `docs/M0-FINDINGS.md`、勾选 IMPLEMENTATION M0、`moon check`/`moon test` 通过、commit 完成 | deps: 3,4,5,6,7 (entry 11)

## Dispatch
| item | owner | write scope | wave | gate |
|---|---|---|---|---|
| 4 | ipc-spike | `spike/ipc_probe/**`（仅此目录） | 1 | 两个并发客户端收到正确响应；第二个服务启动被单实例锁拒绝；退出后端点/锁可清理（已收集，entry 6） |
| 7 | cli-entry | `cmd/context-moon/**`（仅此目录） | 2 | 两个可执行名 run 均 exit 0 且 `--version`/`--help` 一致（已收集，entry 10） |

## 1. 调查现状与工具链
- Saw: 仓库只有 MoonBit 模板 + 设计文档（最新提交 `5e90818`）；[IMPLEMENTATION.md] 的 M0 有 6 个验收点；`moon 0.1.20261029`、`moon build --target native` 已在本机通过并产出 `main.exe`；PATH 中没有 `cl`/`gcc`/`clang`/`sqlite3`/`python`，有 `node v26.13.1`、`npx`、`git`；`~/.moon/registry` 可见 `moonbitstack/moonsqlite 0.4.2`（vendored amalgamation on native）、`moonbit-community/sqlite3 0.2.5`、`mizchi/sqlite 0.3.1` 等候选；npm `_npx` 缓存中有上游 `context-mode@2.2.24`（含 `cli.mjs`、`fixtures/`）可作为生成样本库的来源。
- Decided: 先按 IMPLEMENTATION.md 做 M0，不直接进入 M1；SQLite 首选 `moonbitstack/moonsqlite`（原生 vendored amalgamation，减少系统依赖），以 spike 结果为准；样本库优先用缓存的上游 2.2.24 生成，schema 基线仍按文档的 v12 / 2.2.25。
- Did: 阅读 caption 规则、IMPLEMENTATION.md、STORAGE.md 与候选包元数据；探测本机工具链；写本 ledger。未改任何源码。
- Evidence: `moon build --target native` → `Finished. moon: ran 29 tasks, now up to date`，产物 `_build/native/debug/build/cmd/main/main.exe`；`Get-Command cl/gcc/clang/sqlite3/python` → 均 MISSING；`node --version` → `v26.13.1`；registry index 最新元数据 `moonbitstack/moonsqlite 0.4.2 ... preferred-target native`。
- Outcome: done

## 2. 方案获批
- Saw: 用户通过 `ask_user_question` 选择了「批准，按此执行 M0（Recommended）」。
- Decided: 按台账计划执行 M0 的 5 项；范围限定 M0，不进入 M1。
- Did: 把 head 的 `- Approved` 改为批准记录；未改代码。
- Evidence: `ask_user_question` 返回 `{"id":"approve-m0","selected":["批准，按此执行 M0（Recommended）"]}`。
- Outcome: done

## 3. 切 native 目标并验证构建
- Saw: 模板 `moon.mod` 为 `preferred_target = "wasm"`；`moon.pkg` 为空库包；`cmd/main/main.mbt` 打印 `Hello`。
- Decided: 只把 `preferred_target` 改为 `native` 并验证产物可运行，模板代码保持不动（M0 只验证底座）。
- Did: 编辑 `moon.mod`；运行 `moon build --target native` 并执行生成的 exe。
- Evidence: `moon.mod` → `preferred_target = "native"`；命令输出 `Artifacts: morning-start/context-moon/cmd/main native ... main.exe`，build exit=0；exe 174592 bytes，运行输出 `Hello`。
- Outcome: done
## 4. 内嵌 SQLite + FTS5 选型与验证
- Saw: `moon add moonbitstack/moonsqlite` 解析到 `moonsqlite 0.5.3` → `moondb 0.5.3` → `moonbase 0.8.0`，构建报 `Cannot find import 'moonbitlang/core/simd'`（本机 core 无 `simd`）；降到 `moonsqlite 0.4.2` + `moondb 0.3.2` 报 `#derive` 语法错误（旧语法与当前编译器不兼容）；`moondb 0.4.0/0.4.6/0.5.2` 均经 `moonbase 0.5.2–0.7.0` 报同一个 `core/simd` 缺失。`moonbit-community/sqlite3@0.2.5` 能编译运行（`sqlite_version=3.49.1`），但 `PRAGMA compile_options` 只有 `THREADSAFE=1`，`CREATE VIRTUAL TABLE ... USING fts5` 报错，未启用 FTS5。
- Decided: 按 IMPLEMENTATION.md 的备选路线走 **vendored SQLite amalgamation + 自写最小 C FFI**；把 `moonbit-community/sqlite3` 里的 SQLite 3.49.1 公有领域 amalgamation 复制到 `core/sqlite/`，用 `amalgamation.c` 以 `SQLITE_ENABLE_FTS5` 编译，`shim.c` 提供最小 native FFI，MoonBit 侧 `sqlite.mbt` 做薄封装；不依赖 moonbase/moondb。
- Did: 新增 `core/sqlite/{sqlite3.c,sqlite3.h,amalgamation.c,shim.c,sqlite.mbt,moon.pkg,README.md}`；新增 probe `spike/sqlite_probe/{main.mbt,moon.pkg}`；`moon.mod` 移除临时第三方依赖；删除旧 `spike/sqlite`。
- Evidence: `moon run --target native spike/sqlite_probe -- _build/spike-sqlite.db` 退出 0，输出：`sqlite_version=3.49.1`、`PASS fts5_porter_unicode61`、`PASS fts5_trigram`、`PASS fts5vocab`、`journal_mode=wal`、`PASS wal`、`PASS busy_timeout`、`PASS user_version`、`PASS tx_rollback`、`PASS tx_commit`、`PASS param_binding`、`SPIKE_OK`。
- Outcome: done
## 5. 上游 schema v12 样本库与双向读写
- Saw: 缓存的上游 `context-mode@2.2.24`（`cli.mjs`）用 `hook --agent claude-code` 可以生成真实 `context.db`：首轮 `SessionStart` 得到 `user_version=12` 与 `chunks`/`chunks_tri`/`chunks_vocab`/`line_units`/`events`/`sources`/`meta` 等表；`UserPromptSubmit` 写入 1 条 prompt 事件；`PostToolUse`（>4KB 的 Bash 输出）自动写入 1 个 source、120 个 chunk、120 个 line_units，并生成 FTS 行。第一次用我们探针执行 `SELECT body FROM chunks_tri WHERE chunks_tri MATCH ?` 失败，原因是 `chunks_tri` 是 contentless FTS5，取不到 `body`；`verify_with_upstream.mjs` 首次也有一个字符串引号语法错误。
- Decided: 把上游生成的库作为固化 fixture 放到 `tests/fixtures/upstream-v12/context.db`，生成脚本与 `node:sqlite` 读回脚本一起提交；我们的探针在副本上验证：读上游行、FTS、写入 event/source/chunk/chunks_tri/line_unit、事务提交、integrity_check，再由 `node:sqlite`（上游使用的同一 SQLite 引擎）读回我们的行。
- Did: 新增 `tests/fixtures/upstream-v12/context.db`（233472 bytes，生成于 2026-12-26）、`tests/fixtures/make_upstream_fixture.mjs`、`tests/fixtures/verify_with_upstream.mjs`、`spike/schema_probe/{main.mbt,moon.pkg}`；修正 trigram 断言为 `count(*)`，修正读回脚本引号；清理临时 `spike/upstream-data` 与检查脚本。
- Evidence: `moon run --target native spike/schema_probe -- _build/schema-probe/context.db` 退出 0：`PASS user_version_12`、`PASS read_upstream_events`、`PASS read_upstream_prompt`、`PASS read_upstream_sources`、`PASS read_upstream_chunks`、`PASS fts_query_upstream_chunks`、`PASS fts_trigram_upstream_chunks`、`PASS own_event_written`、`PASS own_source_written`、`PASS own_chunk_fts_written`、`PASS integrity_check_ok`、`SCHEMA_OK`。`node tests/fixtures/verify_with_upstream.mjs _build/schema-probe/context.db` 退出 0，输出 `UPSTREAM_READER_OK`，其中 `PASS our_event_readable`/`our_source_readable`/`our_chunk_fts_readable`/`our_chunks_tri_readable`/`our_line_unit_readable`。
- Outcome: done
## 6. 本机 IPC + 单实例锁 + 并发连接（子代理 ipc-spike）
- Saw: 子代理在 `spike/ipc_probe/**` 实现并跑通 Win32 命名管道验证；我复核时 `gate.ps1` 通过。关键事实：管道名 `\\.\pipe\context-moon-<user>-<key>`（非 Global），受保护 DACL 只允许 SYSTEM/Administrators/当前用户 SID；`CreateMutexA(Local\...)` 单实例，第二实例 `SERVER_REFUSED` 并 exit 2；accept 后每连接一个线程、`nMaxInstances=16`；按行协议 ping/pong + shutdown。
- Decided: 接受该 spike 作为 M0 的本机 IPC 可行性证明；记录其限制（仅 Windows、未做跨用户 ACL 实测/压力测试、协议解析在 C 线程、生产需迁回 MoonBit 或换并发原语），不把 spike 代码直接当生产 RPC 实现。
- Did: 子代理写入 `spike/ipc_probe/{moon.pkg,main.mbt,ipc_stub.c,gate.ps1,README.md,.gitignore,pkg.generated.mbti}`；我在合并树上独立重跑 gate；清除残留进程检查为空。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_probe\gate.ps1` → `GATE_OK (key=gate)`，gate exit=0；输出含 `CLIENT_OK nonce=c1 ...`、两个并发客户端 b/a 均 CLIENT_OK 且日志显示 b 在 a 两次 ping 之间完成、`SERVER_REFUSED reason=already-running ... exit=2`、`SHUTDOWN_OK resp=[bye]`、`SERVER_STOPPED`、重启后 `CLIENT_OK nonce=c4`、强杀后重启 `CLIENT_OK nonce=c5`；无残留 ipc_probe 进程。
- Outcome: done
## 7. 核对 M0 验收清单，补齐计划缺口
- Saw: 重读 `docs/IMPLEMENTATION.md` 的 M0 六条，发现已完成的 1–4 项只覆盖了 native 构建、SQLite/FTS5、上游样本读写、IPC；还缺三条真实验收：双名入口（两个名字启动到同一行为）、从空库建到 schema v12（我们目前只是打开上游已有的 v12 库）、SQLite 并发读写（只测过单连接 WAL/事务）。
- Decided: 不把 M0 勾成完成；把计划拆成 5/6/7 三项补齐上述验收，原「固化结论」顺延为第 8 项；第 7 项与第 5 项路径不相交，派给子代理 `cli-entry` 并行做。
- Did: 编辑 Plan：新增 5（schema v12 建库 + core/store 初始化）、6（跨进程并发写）、7（双名入口，owner cli-entry），原 5 改为 8 并更新 deps；Dispatch 表登记第 7 项；派发 `cli-entry`。
- Evidence: 本 entry 的 Plan diff；`list_agents` 显示 `cli-entry` 已启动（随后检查）。
- Outcome: done
## 8. 从空库建到 schema v12（core/store）
- Saw: 上游样本库的 `sqlite_master` 给出 v12 的完整 DDL（events/meta/sources/chunks/chunks_tri/chunks_vocab/line_units + 8 个事件/来源索引），可直接作为数据契约；首次实现 `Store::prepare` 返回 `@sqlite.Stmt` 时，探针因 `SqliteError` 与 `StoreError` 错误类型不匹配编译失败（4122），于是给 store 增加 `Stmt` 包装并统一抛 `StoreError`。
- Decided: 在 `core/store` 提供 `Store::open`：`user_version=0` 时执行 v12 DDL 并置 12；已是 12 直接使用；其它版本拒绝；固定 busy_timeout=5000 与 WAL。DDL 以 `schema_v12.sql` 为源、嵌入 `schema.mbt`，避免部署时依赖文件路径。上游 DDL 中的 `idx_events_cost_session_turn` 是 UNIQUE，按上游保留。
- Did: 新增 `core/store/{moon.pkg,schema_v12.sql,schema.mbt,store.mbt,README.md}`、`spike/store_probe/{moon.pkg,main.mbt}`、`tests/fixtures/compare_schema.mjs`；删除临时 dump 脚本；重跑探针与 schema 对比。
- Evidence: `moon run --target native spike/store_probe -- _build/store-probe/fresh.db` 退出 0 → `PASS fresh_user_version_12`、7 个 `table_*`（events/meta/sources/chunks/chunks_tri/chunks_vocab/line_units）、`PASS integrity_check_ok`、`PASS event_written`、`PASS source_written`、`PASS chunk_fts_readback`、`PASS integrity_check_after_write`、`STORE_OK`；`node tests/fixtures/compare_schema.mjs tests/fixtures/upstream-v12/context.db _build/store-probe/fresh.db` → `schema_objects_compared=15 diffs=0`、`SCHEMA_MATCH_OK`。
- Outcome: done
## 9. SQLite 跨进程并发写
- Saw: 初版 gate 连续失败于脚本问题而非数据库：root 多算了一级父目录（`moon` 报 not in a Moon project）、PowerShell 5.1 把 `moon build` 的 stderr 进度当成错误、`Start-Process -PassThru` 的 `ExitCode` 在进程退出后为空（需先缓存 `.Handle`）、以及 WAL 模式下最后一个连接关闭后 `-wal` 文件会被正常删除（“wal 文件必须存在”是错误断言）。
- Decided: 保留真实的并发验证（两个 writer 各 80 个独立事务 + 一个 reader 持续 2000 次读取），去掉短暂的 WAL 文件存在性断言；并发正确性以两个 worker 均成功、reader 读取不报错且计数不倒退、最终行数=160、`integrity_check=ok` 为准。
- Did: 新增 `spike/concurrent_probe/{moon.pkg,main.mbt,gate.ps1}`；`main` 支持 init/worker/reader/verify；修正 gate 的路径、退出码缓存和 WAL 断言。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File spike\concurrent_probe\gate.ps1` 退出 0：`workerA exit=0 WORKER_OK session=A count=80`、`workerB exit=0 WORKER_OK session=B count=80`、`reader exit=0 READER_OK reads=2000 last_count=5`、`PASS total_rows=160`、`PASS integrity_check_ok`、`VERIFY_OK`、`CONCURRENCY_GATE_OK`。
- Outcome: done
## 10. 双名入口验证（子代理 cli-entry）
- Saw: 子代理在 `cmd/context-moon/**` 建了最小 CLI：`parse_args`/`help_text`/`version_text`/`executable_name`/`evaluate`，`main` 只做薄入口；支持 `--version|-v|version`、`--help|-h|help`、`--invoked-name`（诊断）、未知参数 exit 2；8 个白盒测试。gate 把构建出的 `context-moon.exe` 复制为同目录的 `context-mode.exe`（同一二进制、SHA-256 相同），两名字的输出/退出码逐字节一致；`@env.args()[0]` 实测可拿到调用名。
- Decided: 接受 M0 的双名方式 = **同一二进制 + 文件副本别名**（不是两套实现、不是硬链接）；生产安装别名/包装器、PATH 切换与冲突处理留给 M5。`--invoked-name` 只作诊断，不进入 help，避免两个名字输出不一致；后续按 `argv[0]` 分派的接入点已留在 `executable_name`。
- Did: 子代理写入 `cmd/context-moon/{moon.pkg,main.mbt,cli.mbt,cli_wbtest.mbt,gate.ps1,README.md,pkg.generated.mbti}`；我在合并树上独立跑 gate 与 `moon test cmd/context-moon --target native`。
- Evidence: `powershell -NoProfile -ExecutionPolicy Bypass -File cmd\context-moon\gate.ps1` → gate exit=0，末行 `GATE_OK dual-name version=context-moon 0.1.0 sha256=D0F68BBF88ABF5091F8F0C60DC8F99559F4829937AE0D401AE99D59BD8568623`；`context-mode.exe --version` → `context-moon 0.1.0`，exit 0；`moon test cmd/context-moon --target native` → `Total tests: 8, passed: 8, failed: 0.`。
- Outcome: done

## 11. 固化 M0 结论并更新文档
- Saw: M0 的 7 个验收点均已有实测证据；把结论、命令、决策与限制整理进新文件 `docs/M0-FINDINGS.md`；`IMPLEMENTATION.md` 的 M0 6 个复选框需要按实际结果勾选；`README.md` 文档地图需要加入该笔记。
- Decided: 将 M0 标记为完成，但明确列出未验证项（IPC 还只是 spike、Unix 未做、fixture 用 2.2.24 生成待用 2.2.25 复核、schema 迁移未做）；不把 spike 代码当生产实现。
- Did: 新增 `docs/M0-FINDINGS.md`；更新 `docs/IMPLEMENTATION.md` 的 M0 条（带证据链接与状态行）；更新 `docs/README.md` 索引；运行完整 check/test。
- Evidence: `moon check --target native` → exit 0（`Finished. moon: no work to do`）；`moon test --target native` → `Total tests: 8, passed: 8, failed: 0.`，exit 0。此前各 gate：`cmd/context-moon/gate.ps1` → `GATE_OK ...`；`spike/ipc_probe/gate.ps1` → `GATE_OK (key=gate)`；`spike/concurrent_probe/gate.ps1` → `CONCURRENCY_GATE_OK`；`spike/store_probe` → `STORE_OK`；`checks`/schema/upstream reader 均通过（详见 M0-FINDINGS §1、§3）。
- Outcome: done

## Close
- Gate: `moon check --target native` exit 0；`moon test --target native` → `Total tests: 8, passed: 8, failed: 0.`；五个 key gate 全部有记录：`cmd/context-moon/gate.ps1` → `GATE_OK`、`spike/ipc_probe/gate.ps1` → `GATE_OK (key=gate)`、`spike/concurrent_probe/gate.ps1` → `CONCURRENCY_GATE_OK`、`spike/store_probe` → `STORE_OK`、`spike/sqlite_probe` → `SPIKE_OK`；`schema_probe` → `SCHEMA_OK`；`verify_with_upstream.mjs` → `UPSTREAM_READER_OK`；`compare_schema.mjs` → `SCHEMA_MATCH_OK`。
- Criteria: (1) native 目标 + 可运行 exe ✓；(2) 内嵌 SQLite+FTS5（porter/unicode61、trigram、fts5vocab、WAL、busy_timeout、事务、绑定）✓；(3) schema v12 空库建表、上游 v12 样本库读取、我们写入被 node:sqlite 读回、integrity ok ✓；(4) Windows 用户级命名管道 + 单实例 + 并发连接 + 重启清理 ✓；(5) M0 笔记/IMPLEMENTATION 勾选/check/test/commit ✓。
- Dead ends: `moonbitstack/moonsqlite`/`moondb` 依赖 `moonbase` 要求 `moonbitlang/core/simd`（当前 core 没有；降级版本也失败或语法不兼容）；`moonbit-community/sqlite3@0.2.5` 可编译但未启用 FTS5；IPC spike 的 `advapi32` 链接问题用 `#pragma comment(lib, "advapi32.lib")` 解决；`moon run` 不能一边运行服务端一边重链同一 exe（gate 改用构建产物）；WAL 文件在干净关闭后消失，不能作为断言。
- Unverified: 上游 `context-mode@2.2.25` 尚未重新生成 fixture（当前 fixture 由缓存 2.2.24 生成，两者都报 v12、DDL 比较 15 对象 0 差异）；Unix domain socket/macOS 未验证；Win32 管道的跨用户 ACL 拒绝未实测；仅 2 个客户端/2 个 writer 的测试，无压力/长跑；生产 daemon/RPC/工具/索引/会话不在 M0 范围，尚未实现；IPC 协议解析仍在 spike 的 C 线程内，需在 M1 产品化时迁回。
