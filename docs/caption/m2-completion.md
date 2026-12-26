# Caption: 完成 M2 — daemon 硬化与验收补齐

- Task: 完成 [IMPLEMENTATION.md](../IMPLEMENTATION.md) 的 M2 余项：daemon 空闲退出（自动恢复）、Store 句柄池、协议版本拒绝、上游 owner 标记共存、并发压力验收（多进程/100KB 级输出）与错误/日志补齐；完成后勾选 M2 清单。
- Criteria: (1) daemon 支持可配置空闲退出（`CONTEXT_MOON_IDLE_MS`，默认 30 分钟），空闲后进程退出、下一请求自动拉起； (2) daemon 缓存/复用项目 Store（有界，关闭时释放），不再每请求 open/close； (3) 协议版本不一致（如 v=2）返回 `UNSUPPORTED_VERSION`； (4) daemon 活跃使用项目时写入上游兼容的 `projects/<key>/owners/context-moon-<pid>.pid`（内容为 PID），上游 `listLiveOwners` 语义可识别为 live； (5) 多进程并发写入 100KB 级内容无损坏、无 busy 失败（4 进程），数据完整/FTS 可查/integrity ok； (6) `moon check`/`moon test` 绿，M2 清单/文档更新并提交。
- Gate: 各计划项自带 gate；总 gate 为 `tests/m2-completion.ps1`（或等价脚本）+ `tests/m2-stress.ps1` + `moon check`/`moon test`。
- Flow: A (code)
- Approved: 用户直接下达「完成M2」，即完成 [IMPLEMENTATION.md] 的 M2 清单余项；不扩大到 M3/执行工具。

## Plan
- [x] 1. daemon 空闲退出 + 自动恢复 + 协议版本拒绝 — gate: 短空闲配置下 daemon 退出、下一请求自动拉起；v=2 请求返回 UNSUPPORTED_VERSION
- [x] 2. Store 句柄池 + owner 标记 — gate: 多次请求复用缓存句柄（不重新打开）；有界淘汰/关闭释放；owner `.pid` 文件含当前 PID 且上游 listLiveOwners 语义为 live
- [x] 3. 并发压力验收（`spike/stress_probe/**` + `tests/m2-stress.ps1`）— gate: 4 进程各写 100KB 级内容均成功、内容可检索、完整性 ok | owner: stress-core
- [x] 4. 错误分类/日志与 owner 兼容校验 — gate: corrupt/busy/version 错误可读且有日志；owner reader 脚本验证标记
- [ ] 5. M2 清单收尾、文档与提交 — gate: 更新 IMPLEMENTATION M2 与 `docs/M2-COMPLETION.md`，`moon check`/`moon test` 通过，commit 完成

## Dispatch
| item | owner | write scope | wave | gate |
|---|---|---|---|---|
| 3 | stress-core | `spike/stress_probe/**`、`tests/m2-stress.ps1`、`tests/fixtures/verify_stress.mjs` | 1 | 4 进程 × 100KB 并发索引成功、完整性 ok（已收集，见 entry 4） |

## 1. 调查：M2 余项
- Saw: M2 第一段已关闭（`fca908e`）；剩余：daemon 空闲退出、Store 句柄池、并发压力、上游 owner/cleanup 共存、协议版本拒绝与更多错误分类。现有 daemon：`open_project` 每请求 `Store::open`/close；`run()` 阻塞 accept 无空闲退出；`dispatch` 不校验请求 `v`；上游 `owners/<serverId>.pid` 内容为 PID、`listLiveOwners` 用 `process.kill(pid,0)` 判活、dead 标记会清理（读取自上游 `server.mjs` 的 `src/core/store/owners.ts` 段）。
- Decided: 本轮做 daemon 硬化（idle watchdog、缓存 Store、版本拒绝、owner 标记）与并发压力验收；不给 `core/ipc` 加 accept 超时，idle 用 C 侧 watchdog + activity 计数实现进程级空闲退出（文档写明是进程退出而非优雅 accept 中断）。
- Did: 读上游 owner 语义，写本 ledger，派发 `stress-core`；未改代码。
- Evidence: `server.mjs` 41538–41600 的 `ownersDir/ownerFile/writeOwnerPid/isLive/listLiveOwners`；`git log -1` → `fca908e`。
- Outcome: done

## 2. daemon 空闲退出与协议版本（item 1）
- Saw: daemon 的 `run()` 阻塞在 accept，没有空闲退出；`dispatch` 不校验 `v`。在 `daemon/stub.c` 增加 C 侧 watchdog：`cm_daemon_idle_start(ms)` 起后台线程，`cm_daemon_idle_enter/leave` 用原子计数标活动，空闲无活动且超过 `CONTEXT_MOON_IDLE_MS`（默认 1800000）时 `ExitProcess(0)`；daemon 对每个请求 enter/leave。`dispatch` 检查 `v`，不等于 1 返回 `UNSUPPORTED_VERSION`。
- Decided: 不修改 core/ipc 加 accept 超时；空闲退出是进程级退出（由 OS 释放 pipe/mutex/DB 句柄），文档明确写出；下一请求由 CLI/Client 自动拉起。
- Did: `daemon/stub.c`++（idle watchdog、activity）；`daemon/daemon.mbt` 启动 watchdog、请求 enter/leave、`v` 校验、读取 `CONTEXT_MOON_IDLE_MS`；`tests/m2-completion.ps1` 用 `IDLE=3000` 测退出与自动拉起、v2 拒绝。
- Evidence: `tests/m2-completion.ps1` step 2：`PASS daemon exited after idle timeout`、`PASS next request autostarts daemon`、`PASS protocol v=2 rejected`；step 1 `PASS daemon health (idle=3000ms)`。
- Outcome: done

## 3. Store 句柄池与 owner 标记（item 2）
- Saw: daemon 原每个 RPC 请求 `Store::open` 后 close；新增 daemon 级缓存 `store_cache: Map[String, Store]` + `store_order`，上限 4，命中复用/未命中打开并记录日志，超过上限淘汰最旧并 close；`shutdown` 时 `close_pool()` 全部释放。`open_project` 在项目 `owners/` 写 `context-moon-<pid>.pid`（内容为当前 PID），符合上游 `owners/<serverId>.pid` + 内容 PID 的约定。
- Decided: owner 文件不在退出时删除——上游 `listLiveOwners` 会用 `process.kill(pid,0)` 判活并清理 dead 标记；保留该语义便于与上游清理共存。句柄池大小集中常量 `max_store_pool=4`；剔除请求处理中的 `store.close()`。
- Did: `daemon/daemon.mbt` 增加 pool/close_pool/owner 写入与日志；`tests/fixtures/verify_owner_marker.mjs` 按上游语义校验 live 标记；`tests/m2-completion.ps1` step 1 验证池复用与 owner。
- Evidence: `m2-completion` step 1：日志 `store pool open 5cda1540e92d2396` 一次、随后 6 次 `store pool hit 5cda1540e92d2396`；`PASS owner marker is live and upstream-shaped`（`OWNER_MARKER_OK`，PID 存活）；`PASS store pool reused cached store`。
- Outcome: done

## 4. 并发压力验收（item 3，子代理 stress-core）
- Saw: 子代理写 `spike/stress_probe/**`、`tests/m2-stress.ps1`、`tests/fixtures/verify_stress.mjs`：4 个进程并发各 index 1200 行/154799 bytes（同一 fresh DB 先 init），实测 4 个 `STRESS_INDEX_OK`、时间窗重叠、`M2_STRESS_DB_OK`、`M2_STRESS_OK`；每个 token 在 chunks/line_units FTS 命中、跨 session 隔离、integrity ok；并发现对**全新 DB 并发 Store::open** 会竞态建表（`table events already exists`，概率性）。
- Decided: 修复 `core/store/Store::open` 的并发首次初始化：`BEGIN IMMEDIATE` 后重读 `user_version`，仍为 0 才执行 schema DDL 并 COMMIT，否则 COMMIT 后直接使用；失败 rollback/close。stress gate 仍先单进程 init（可重复且专注写并发），另手动用 4 进程对 fresh DB 各 index 1200 行验证：4 个输出均 `STRESS_INDEX_OK`。
- Did: `core/store/store.mbt` 加事务+重检；收集 `spike/stress_probe/**`、`tests/m2-stress.ps1`、`tests/fixtures/verify_stress.mjs`；运行 stress gate 与全量测试。
- Evidence: `powershell -File tests\m2-stress.ps1` exit 0，`ALL PASS`、`M2_STRESS_OK`；全仓 `moon check --target native` exit 0、`moon test --target native` 30/30；4 进程 fresh DB 手动验证输出均为 `STRESS_INDEX_OK session=rN bytes=147599 chunks=1200`。
- Outcome: done

## 5. 错误分类/日志与 owner 兼容（item 4）
- Saw: MCP 的 `tools/call` 之前把所有 RPC 错误压成 `daemon unavailable`；daemon 的 handler 在 catch 中只返回 INTERNAL、不写日志。改为 MCP 返回 RPC 的 `message`（`isError:true`），daemon 在 catch 里 `log_line("request error: ... op=...")`。`tests/fixtures/verify_owner_marker.mjs` 按上游 `listLiveOwners` 语义（读 `*.pid`、`process.kill(pid,0)`）验证标记为 live。
- Decided: 错误文本用可读 SQLite/工具消息，不吞成泛化字符串；corrupt DB 由 daemon 返回 `file is not a database` 并记录 `request error`；busy 场景由 stress gate 验证无 SQLITE_BUSY（未单独注入 busy 失败）。
- Did: `cmd/context-moon/runner.mbt` 透传 RPC 错误消息；`daemon/daemon.mbt` 错误日志；新增 `tests/m2-completion.ps1` 串起 idle/pool/owner/version/corrupt 日志；新增 `tests/fixtures/{version-v2.json,mcp-tool-stats.jsonl,verify_owner_marker.mjs}`。
- Evidence: `m2-completion` step 3：`PASS tool returns clear DB error`（MCP 输出 `"isError":true` + `not a database`）、`PASS daemon logs request error`；step 2 `UNSUPPORTED_VERSION`；owner 脚本 `OWNER_MARKER_OK`；stress gate 无 `BIG`/`BUSY`。
- Outcome: done
