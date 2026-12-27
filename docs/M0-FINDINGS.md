# M0 技术底座验证结论

> 日期：2026-12-26。范围：`docs/IMPLEMENTATION.md` 的 M0。实现基线仍按 `docs/STORAGE.md` 的 schema v12
>（上游 `context-mode@2.2.25` / commit `db51100`）；本机实际用于生成 fixture 的是 npm 缓存里的 `context-mode@2.2.24`（也报告 v12）。
> 本轮不进入 M1；下面只记录已验证事实、决策、可重复命令和未验证项。

## 1. 结论一览

| M0 验收点 | 结论 | 证据（入口） |
|---|---|---|
| native 构建产出可执行文件 | 通过 | `moon.mod` `preferred_target = "native"`；`moon build --target native` → `cmd/context-moon/context-moon.exe`，`--version` 输出 `context-moon 0.1.0` |
| 双名入口 | 通过 | 同一二进制复制为 `context-mode.exe`；`cmd/context-moon/gate.ps1` → `GATE_OK`；`moon test cmd/context-moon --target native` → 8/8 |
| 内嵌 SQLite + FTS5 | 通过 | `core/sqlite`（vendored SQLite 3.49.1，`SQLITE_ENABLE_FTS5`）；`spike/sqlite_probe` → `SPIKE_OK`，覆盖 FTS5 porter/unicode61、trigram、fts5vocab、WAL、busy_timeout、事务、参数绑定 |
| 建表到 schema v12 | 通过 | `core/store/schema_v12.sql` + `Store::open`；`spike/store_probe` → `STORE_OK`；`tests/fixtures/compare_schema.mjs` → `schema_objects_compared=15 diffs=0` |
| 上游样本库读写/互读 | 通过 | `tests/fixtures/upstream-v12/context.db`；`spike/schema_probe` → `SCHEMA_OK`；`tests/fixtures/verify_with_upstream.mjs`（`node:sqlite`）→ `UPSTREAM_READER_OK` |
| 用户级 IPC + 单实例 + 并发连接 | 通过（Windows） | `spike/ipc_probe/gate.ps1` → `GATE_OK`，覆盖双客户端重叠、第二实例拒绝、优雅退出、强杀后重启 |
| SQLite 跨进程并发读写 | 通过 | `spike/concurrent_probe/gate.ps1` → `CONCURRENCY_GATE_OK`（2 writers × 80 行 + reader × 2000 次） |

## 2. 选型与决策

### 2.1 SQLite：vendored amalgamation + 最小 C FFI

本机工具链是 `moon 0.1.20261029`，其 `core` 没有 `moonbitlang/core/simd`。实际尝试与结果：

- `moonbitstack/moonsqlite`（0.5.3 → `moondb 0.5.3` → `moonbase 0.8.0`）构建报
  `Cannot find import 'moonbitlang/core/simd' in moonbitstack/moonbase/internal@0.8.0`。
- 尝试降级组合 `moonsqlite 0.4.2` + `moondb 0.3.2/0.4.0/0.4.6/0.5.2`：仍经 `moonbase 0.5.2–0.7.0` 报同一个 `core/simd` 缺失；
  `moondb 0.3.2` 另有 `#derive` 旧语法与当前编译器不兼容的错误。
- `moonbit-community/sqlite3@0.2.5` 可以编译运行，SQLite 版本 3.49.1；但 `PRAGMA compile_options` 只有 `THREADSAFE=1`，
  `CREATE VIRTUAL TABLE ... USING fts5(...)` 报错（未启用 FTS5）。

因此采用 **SQLite 3.49.1 amalgamation（公有领域）+ 自己控制的编译选项**：

- `core/sqlite/sqlite3.c`、`sqlite3.h`：从 `moonbit-community/sqlite3@0.2.5` 随包携带的 SQLite 3.49.1 amalgamation 复制（不是其绑定代码）；
- `core/sqlite/amalgamation.c`：在本编译单元 `#define SQLITE_ENABLE_FTS5 1` 后 `#include "sqlite3.c"`；
- `core/sqlite/shim.c`：最小 native FFI（open/exec/prepare/bind/step/column/finalize/errmsg/changes/busy_timeout）；
- `core/sqlite/sqlite.mbt`：薄 MoonBit 包装（`Db`/`Stmt`、`SqliteError`）；
- 不引入 Node、不依赖系统 `sqlite3` 命令或系统库；MoonBit 的 native-stub 能用（PATH 里没有 cl/gcc，但 `moon build` 的 C 编译链接链路正常）。

### 2.2 共享 schema：v12 以真实上游 DDL 为准

- 本机 npm 缓存有上游 `context-mode@2.2.24`（含 `cli.mjs`）；用 `hook --agent claude-code` 在隔离的 `CONTEXT_MODE_DATA_DIR` 下生成
  `tests/fixtures/upstream-v12/context.db`：`user_version=12`，含 events/meta/sources/chunks/chunks_tri/chunks_vocab/line_units 与 8 个索引；
  fixture 数据为 2 条 events（prompt + cmd）、1 个 source、120 个 chunks / chunks_tri / line_units。
- `core/store/schema_v12.sql` 的 DDL 从该真实库 `sqlite_master` 提取；新建空库后比较 15 个 schema 对象，**0 差异**。
- 注意：fixture 由 **2.2.24** 生成，而文档基线是 **2.2.25**；两者都报 v12、DDL 比较一致，但正式发布前仍需用 2.2.25 重新生成 fixture 复核。
- fixture 生成脚本：`tests/fixtures/make_upstream_fixture.mjs`（需要显式传上游 `cli.mjs` 路径；上游只是生成 fixture 的工具，不是本项目运行时依赖）。
  读写验证脚本：`tests/fixtures/verify_with_upstream.mjs`（`node:sqlite`，与上游同一个 SQLite 引擎）。

### 2.3 本机 IPC：Win32 命名管道（spike 已验证，尚未产品化）

`spike/ipc_probe` 证明：

- 管道 `\\.\pipe\context-moon-<user>-<key>`（非 `Global\`），受保护 DACL 只允许 SYSTEM/Administrators/当前用户 SID，`PIPE_REJECT_REMOTE_CLIENTS`；
- 单实例：`CreateMutexA("Local\\...-singleton")`，`ERROR_ALREADY_EXISTS` → `SERVER_REFUSED`，exit 2；`FILE_FLAG_FIRST_PIPE_INSTANCE` 兜底；
- 并发：accept 后每连接一个 handler 线程、`nMaxInstances=16`；gate 实测两个客户端重叠处理、日志显示 b 在 a 两次 ping 之间完成；
- 清理：shutdown 回 `bye` 后优雅退出；强杀后系统释放管道/互斥体，重启成功。

**限制（不进入生产）**：仅 Windows；协议解析临时放在 C 线程里；未做压力/长时间测试；
ACL 拒绝未做跨用户实测；管道名可能被同用户抢注（未处理）；shutdown 等待 handler 上限 5s。
生产 daemon 需把协议解析移回 MoonBit/合理并发层，并补 Unix 端点实现与跨平台测试。

> 后续进展（2026-12-27）：生产 `core/ipc` 已有 Linux Unix-domain socket、flock 单实例锁、
> peer 用户校验、worker hand-off 和 detached spawn，并由 `tests/linux`/GitHub Actions 验证。
> 本节保留 M0 Windows spike 的历史记录，不代表当前 Linux 状态；macOS 仍未实测。

### 2.4 双名入口

- M0 采用 **同一二进制 + 文件副本**：`context-moon.exe` 构建后复制为同目录 `context-mode.exe`，SHA-256 相同。
- `argv[0]` 实测可读（`--invoked-name` 诊断）；后续 `server|mcp|hook` 按 `argv[0]` 分派时可复用 `executable_name`。
- `context-mode.exe` 是构建/打包产物，不进仓库；安装别名、PATH、硬链接/包装器与上游冲突处理留给 M5。
- 当前 CLI 只有 `help`/`version`/`--invoked-name`；`server|mcp|hook|doctor|daemon` 未实现（M1 起）。

## 3. 可重复命令

```powershell
# native 构建
moon build --target native

# SQLite / FTS5 绑定探测（临时库）
moon run --target native spike/sqlite_probe -- _build/spike-sqlite.db
#   -> sqlite_version=3.49.1 / PASS fts5_porter_unicode61 / fts5_trigram / fts5vocab / wal / busy_timeout / user_version / tx_rollback / tx_commit / param_binding / SPIKE_OK

# 从空库建 v12 并读写
Remove-Item _build/store-probe/fresh.db* -Force -ErrorAction SilentlyContinue
moon run --target native spike/store_probe -- _build/store-probe/fresh.db
#   -> PASS fresh_user_version_12 ... STORE_OK

# 上游 fixture 双向读写（先复制副本，避免污染 fixture）
Copy-Item tests/fixtures/upstream-v12/context.db _build/schema-probe/context.db -Force
moon run --target native spike/schema_probe -- _build/schema-probe/context.db
node tests/fixtures/verify_with_upstream.mjs _build/schema-probe/context.db
#   -> SCHEMA_OK / UPSTREAM_READER_OK

# schema 对象逐项比较
node tests/fixtures/compare_schema.mjs tests/fixtures/upstream-v12/context.db _build/store-probe/fresh.db
#   -> schema_objects_compared=15 diffs=0 / SCHEMA_MATCH_OK

# IPC
powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_probe\gate.ps1
#   -> GATE_OK (key=gate)

# SQLite 并发
powershell -NoProfile -ExecutionPolicy Bypass -File spike\concurrent_probe\gate.ps1
#   -> CONCURRENCY_GATE_OK

# 双名 CLI
powershell -NoProfile -ExecutionPolicy Bypass -File cmd\context-moon\gate.ps1
moon test cmd/context-moon --target native
#   -> GATE_OK ... / Total tests: 8, passed: 8, failed: 0.
```

## 4. 未验证项 / 留给 M1 与 M5

- 生产 daemon、协议 v1（NDJSON）、自动启动/空闲退出/版本握手、项目句柄池：**尚未实现**（M0 只证明底座与最小入口）。
- `core/project`（projectKey/worktree）、`core/index`（分块/FTS 写入/line_units）、`core/journal`、`core/tools`（9 个 `ctx_*`）、`core/exec`：尚未实现。
- Unix domain socket / macOS 未验证；Windows ACL 跨用户拒绝未实测；IPC 未做压力测试；当前 IPC 协议解析在 C 线程（spike，不是生产实现）。
- fixture 用 2.2.24 生成，尚未用 2.2.25 重新生成复核；发布前必须做。
- schema 迁移未做：`Store::open` 只接受空库（user_version=0）或 v12；v1–v11 与 >12 都拒绝，后续按上游迁移规则处理。
- WAL 模式下最后一个连接关闭后 `-wal` 文件会被 SQLite 正常删除；不要在测试里把“-wal 文件存在”当作 WAL 生效的断言（已在 concurrency gate 修正）。
- spike 目录（`spike/*`）是验证代码，不是生产 API；合入生产时按职责迁入 `core/`/`daemon/`/`cli/` 或删除。
- 版本号目前有两处手工保持（`moon.mod` 与 CLI 的 `context-moon 0.1.0`），M1 需统一单一来源。
