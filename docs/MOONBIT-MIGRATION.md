# MoonBit 迁移记录

> 日期：2026-12-28。目标是在不改变外部 CLI、RPC、数据 schema 和宿主约定的前提下，
> 把不需要直接操作系统 API 的逻辑迁回 MoonBit，并让 C 边界只保留平台/ABI 必需部分。

## 批次

| 批次 | 提交 | 内容 |
|---|---|---|
| 0 | `3e55914` | 增加 C 文件/行数 ratchet、Windows 迁移 gate、Linux 检查入口 |
| 1 | `2815d7d` | `core/project` 改用 `@fs`，删除 `core/project/shim.c`（453 行）；异步传播到 daemon/CLI 入口 |
| 2 | `2cdc793` | 工具的文件读取改用 `@fs`，删除 `core/tools/stub.c`（66 行） |
| 3 | `0726bbd` | CLI stdin/stdout 改用 `@stdio`，删除 C 读写行/写 stdout 实现 |
| 4 | `143de92` | CLI 文本/目录/备份文件操作改用 `cli_fs.mbt`，`stdio_stub.c` 仅留 TTY 探测（15 行） |
| 5 | `852d8c8` | daemon 日志追加、owner marker、hook 文件大小改用 `@fs` |
| 6 | `1c3654b` | IPC key 清洗、端点命名、错误码常量改用 MoonBit |

迁移引入了 `moonbitlang/async@0.22.7` 及 `async/fs`、`async/stdio`，没有引入 Node
运行时依赖。

## 验证

- Windows：`tests/moonbit-migration.ps1` 在每个批次通过，包含 `moon check`、`moon test`
  和 M1–M5 回归 gate；最终 32 个 native 单元测试通过。
- Linux：`tests/linux/run.sh` 在 Docker 镜像中最终通过 32 个 native 单元测试、
  C surface 检查和 57 项 smoke 检查；新增 `tests/linux/check_c_surface.py` 与 Windows
  `tests/c-surface.ps1` 使用同一基线。干净环境需要先运行 `moon update`，入口已包含该步骤。
- C 基线：`tests/c-surface.json`。生产自维护 C（不含 vendored `sqlite3.c` 与 `spike` 探针）
  从约 4,390 行降到约 3,347 行。

## 保留的 C 边界

这些文件仍直接调用系统 API、C ABI 或平台线程/进程能力，不在本次迁移范围内：

- `core/ipc/ipc_stub.c`：命名管道/Unix socket、ACL、锁、detached spawn、目录创建、
  `error_text`/`user_id`/`process_id`。
- `core/exec/stub.c`：进程启动、Job Object/进程组、超时杀进程树、环境清理。
- `daemon/stub.c`：idle watchdog 与 worker 句柄传递。
- `core/sqlite/shim.c`、`core/sqlite/amalgamation.c`：SQLite C FFI。
- `cmd/context-moon/stdio_stub.c`：stdin TTY 探测。

后续继续减少 C 需要先为这些边界引入可替代的 MoonBit/异步运行时能力，不能只做表面搬迁。
