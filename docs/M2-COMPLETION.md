# M2 完成记录（daemon 硬化与验收补齐）

> 日期：2026-12-26。衔接 [M2-FINDINGS.md](M2-FINDINGS.md) 的第一段，补完 M2 清单余项。
> 结论：`dispatch` 仍按单连接顺序服务；本轮补齐 idle 退出、LRU 句柄池、owner 标记、协议版本拒绝、错误日志和并发压力验收。

## 1. 新增内容

| 项 | 实现 |
|---|---|
| 空闲退出 | `daemon/stub.c` 中的 watchdog 线程：`cm_daemon_idle_start/enter/leave`；daemon 每个请求标活动；空闲超过 `CONTEXT_MOON_IDLE_MS`（默认 1800000，0 禁用）时 `ExitProcess(0)`；下一个客户端自动拉起 daemon |
| Store 句柄池 | daemon 级 `store_cache` + `store_order`，上限 4，命中移到 MRU 末尾、淘汰最旧（真正 LRU）；命中/打开/淘汰写 `store pool ...` 日志；关闭时 `close_pool()` |
| owner 标记 | 打开项目时写 `projects/<projectKey>/owners/context-moon-<pid>.pid`（内容为 PID），与上游 `owners/<serverId>.pid` 的上游语义对齐；退出后不主动删，由上游 `listLiveOwners` 的 dead 标记清理处理 |
| 协议版本 | `dispatch` 校验 `v`，非 1 返回 `UNSUPPORTED_VERSION` |
| 错误可读性 | MCP `tools/call` 透传 RPC 错误消息（`isError:true`）；daemon handler catch 写 `request error: ... op=...` 到 daemon.log |
| 首次建库竞态 | `Store::open` 在 `user_version=0` 时 `BEGIN IMMEDIATE` 后重读版本，仍为 0 才执行 schema DDL 并 COMMIT；避免多进程同时首次打开时 `table events already exists` |
| 压力验收 | `spike/stress_probe` + `tests/m2-stress.ps1` + `node` 校验：4 进程并发各索引 1200 行 / 154799 bytes（同一 DB），时间窗重叠、`M2_STRESS_OK` |

## 2. Gate 与证据

```powershell
moon check --target native   # exit 0
moon test  --target native   # 30/30
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m2-completion.ps1  # M2_COMPLETION_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m2-stress.ps1      # M2_STRESS_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m2-gate.ps1        # M2_GATE_OK
node spike\admin_probe\verify.mjs                                        # ALL PASS (140 checks)
```

`tests/m2-completion.ps1` 的 PASS：`daemon health (idle=3000ms)`、`MCP requests opened project`、`store pool opened once`、`store pool reused cached store`、`owner marker is live and upstream-shaped`、`daemon exited after idle timeout`、`next request autostarts daemon`、`protocol v=2 rejected`、`tool returns clear DB error`、`daemon logs request error`。

`tests/m2-stress.ps1` 的 PASS 摘要：4 个 `STRESS_INDEX_OK`（各 154799 bytes/1200 chunks）、4 个索引时间窗真实重叠、`STRESS_VERIFY_OK sessions=4`、每个 session 1200 个 token 在 `chunks` 与 `line_units` FTS 全命中、跨 session 隔离、`M2_STRESS_DB_OK`、`M2_STRESS_OK`。

额外手动验证：修复 `Store::open` 后，4 个进程同时对全新 DB 各自索引 1200 行，4 个输出均 `STRESS_INDEX_OK`（修复前子代理观察到概率性 `table events already exists`）。

## 3. 决策与限制

- **空闲退出是进程级退出**：watchdog 在无活动时调用 `ExitProcess(0)`，不是通过 accept 超时优雅中断；进行中的请求由 `cm_daemon_idle_enter/leave` 计数保护，但进程退出时不等待慢 handler（标准单请求模式下可接受）。
- **句柄池是 LRU，上限 4**；daemon 仍是单连接顺序处理（这个限制没有改变，`core/ipc` 不提供 accept/read 超时或线程回调）。
- **owner 标记**只写入/保留，未主动删除；与上游的 `listLiveOwners` 语义通过 `tests/fixtures/verify_owner_marker.mjs` 模拟验证（读 `*.pid`、`process.kill(pid,0)`），没有调用上游实际的 cleanup 函数。
- **压力验收是 SQLite 多进程并发**（4 进程直接 `core/index.index_text`），不是 4 个 MCP/daemon 请求同时在 daemon 内并发；daemon 顺序处理下，客户端仍可排队连接。
- **busy 错误未单独注入**：4 进程 × 154KB 压力下未出现 `SQLITE_BUSY`（每次事务约 70–430ms，busy_timeout=5000）；不把“没出现 busy”当作 busy 错误分类已实测。
- `core/store` 首次建库竞态修复用 `BEGIN IMMEDIATE` + recheck；stress gate 仍先单进程 init 以保证测试可重复性，另有 fresh DB 手动验证。
- 仍未完成/未验证：真实宿主（Claude/Codex/DSH）M3 接入、上游 `context-mode@2.2.25` 重生成 fixture、Unix socket/跨用户 ACL、真实磁盘损坏/`integrity_check != ok` 的 admin 分支、协议版本协商的旧客户端兼容；`ctx_resume` 状态块仍是 M2 最小算法。

## 4. 结论

`docs/IMPLEMENTATION.md` 的 M2 清单在“第一段 + 本轮硬化”后全部勾选；验收矩阵的并发/重启/清理项由 `tests/m2-gate.ps1`、`tests/m2-completion.ps1`、`tests/m2-stress.ps1` 与 `spike/admin_probe/verify.mjs` 覆盖。下一阶段进入 M3 宿主接入（DSH 插件经本机 RPC 使用引擎；Claude/Codex 原生插件/hooks；Pi 支持后来已移除）。
