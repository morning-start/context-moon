# M1 技术底座验证结论（共享核心竖切）

> 日期：2026-12-26。范围：[IMPLEMENTATION.md](IMPLEMENTATION.md) 的 M1。
> 本轮首次跑通：`CLI → 命名管道 → daemon → RPC → core/index / core/tools → 共享 context.db`。

## 1. 已落地

| 模块 | 内容 |
|---|---|
| `core/project` | `.git`/gitdir/commondir 解析、realpath、SHA-256、projectKey/worktree（对齐上游）；不启动 git 进程 |
| `core/store` | 上游 schema v12 新建/打开/版本守卫、事务、WAL、busy_timeout；`Store::open`（句柄池尚未实现） |
| `core/index` | 按非空行分块（4096 字节按 UTF-8 边界切分）、单事务写 `sources/chunks/chunks_tri/line_units`、FTS5 snippet 检索、scope 过滤 |
| `core/ipc` | Windows 命名管道客户端/服务端、SID 派生端点 + 受保护 DACL、`Local\` 互斥体单实例、按行 UTF-8 协议（16 MiB 上限）、`spawn_detached`、`ensure_dir` |
| `core/tools` | `ctx_index`（content/path/source）、`ctx_search`（queries/scope）、`ctx_resume`（seq 取事件；无 seq 返回最近事件摘要）与 `list_tools()` schema |
| `daemon` | 每用户单实例；op：`health`、`hook.post`、`tool.call`、`shutdown`；项目库按 `projectKey` 打开；自动拉起由 CLI 客户端完成；日志写 `context-moon/logs/daemon.log` |
| CLI | `context-moon`/`context-mode` 双名保持；`daemon`；`server|mcp` MCP stdio；无参数 + stdin 非 TTY 走 bare-pipe MCP；`hook --agent claude-code`（PostToolUse） |

## 2. Gate 与证据

```powershell
moon check --target native   # exit 0
moon test  --target native   # Total tests: 30, passed: 30, failed: 0.
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m1-gate.ps1   # 末行 M1_GATE_OK
```

`tests/m1-gate.ps1` 逐步覆盖：

- daemon 启动 + `health`（`protocol=1`、`schema=12`）；第二个 daemon 被 mutex 拒绝（exit 2 / `SERVER_REFUSED`）；
- MCP `initialize`/`notifications/initialized`/`tools/list`（3 个工具）/`tools/call`（`ctx_index` → `ctx_search`，session 内命中 `quillfeather`）；
- `hook --agent claude-code` 读取 `tests/fixtures/hook-posttooluse.json`（120 行、>4KB 的 Bash 输出）：返回 `hookSpecificOutput.updatedToolOutput.stdout` 短指针（<2000 字节），完整内容写入 `sources/chunks/chunks_tri/line_units` 与 `events(kind=cmd)`；
- `node tests/fixtures/verify_m1_db.mjs` 用 `node:sqlite` 读回 mcp/hook 数据：`M1_DB_OK`；
- fail-open：无 daemon（`CONTEXT_MOON_NO_AUTOSTART=1` + 独立 key）与项目库无法打开（`projects` 路径是普通文件）两种情况下 hook 都 exit 0 且 stdout 为空；
- `rpc_probe shutdown` → daemon exit 0；随后通过 MCP 自动拉起 daemon，`ctx_search` 仍能找回 `portermarker`（重启后数据仍在）。

其他 probe：`spike/tools_probe` → `TOOLS_OK`（10 个 PASS，含 session 隔离/未知参数/未知工具）；`spike/index_probe` + `verify_index_probe.mjs` → `INDEX_OK` / `INDEX_READER_OK`；`core/project` 14 个单测；`core/ipc` 8 个单测。

## 3. 决策与限制（M1 内已接受）

- **分块算法是 M1 最小实现**：非空行一个 chunk（超 4096 字节按 UTF-8 边界切）；未实现上游完整 Markdown/代码块分块算法，后续需对齐行为（数据表结构已兼容）。
- **daemon 一次只服务一个 Conn**：`core/ipc` 的顺序 accept，客户端短连接（读完响应即关闭）；客户端可连接排队，但服务端不并行处理 in-flight 请求。
- **没有空闲退出**：M1 daemon 常驻，直到收到 `shutdown` 或进程被结束；M2 再做 30 分钟空闲退出/自动恢复。
- **没有句柄池**：每个 RPC 请求 `Store::open` 并关闭；WAL 可重启后读回，但未做 LRU/连接缓存。
- **版本握手是“健康报告”而非强制检查**：`health` 带 protocol/schema/version，客户端未因版本不一致拒绝或重启。
- **MCP 会话身份是进程级环境**：`CONTEXT_MOON_SESSION_ID`（或 `CLAUDE_SESSION_ID`）决定 session；正式宿主接入要用宿主提供的可信身份（M3 DSH 适配器在其它仓实现）。
- **hook 只覆盖 Claude PostToolUse 的 stdout 形状**：`tool_response` 有 `stdout` 时返回 `updatedToolOutput`，否则退化为 `additionalContext`；PreToolUse、其它事件、错误输出细分未做。
- **fixture 是手工构造的 Claude 形状 payload，不是从真实 Claude 会话录制的**；M3 的宿主契约测试要以真实宿主 payload 复核。
- **`hook <platform> <event>` 旧形式**：参数可被接受，但事件实际取自 stdin 的 `hook_event_name`；未做逐事件映射。
- **`ctx_resume` 无 seq 仅返回最近 5 条事件摘要**，不是 M2 的有界状态块。
- **M1 当时仅 Windows**：Unix socket 当时未实现；现在生产路径已由 `tests/linux` 覆盖 Linux，macOS 未测。跨 Windows 用户 ACL、并发多连接、长跑仍未测。

## 4. 未验证 / M2、M3 待办

- 上游 `context-mode@2.2.25` fixture 仍未重新生成（M0 遗留；当前仍用 2.2.24 的 v12 fixture）。
- 句柄池、空闲退出、强制版本握手、事务中途故障注入（当前注入是项目目录打开失败）。
- 真正的并发 in-flight（需要线程/多路复用或每连接独立进程；M1 明确不做）。
- DSH 插件接入（`dsh-context-enhance`）未改；本仓 RPC 已可供其使用，但 DSH 侧切换不在本轮。
- Claude/Codex 的真实宿主角逐与进入 M3（Pi 支持后来已移除）。
- `core/store` 的 M1 清单含“句柄池”，本轮未做；[IMPLEMENTATION.md] 该条保留未勾选。

## 5. 下一步

M2：会话连续性（`session.start/prompt/compact/end/state`、有界状态块）、`hook.pre`、`ctx_stats/purge/doctor`、daemon 空闲退出/自动恢复、句柄池与并发压力、更多错误分类。
