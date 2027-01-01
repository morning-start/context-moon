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
| 7 | 本地改动（未提交） | `core/exec` 的 `os_name`、`path_exists`、POSIX `which`/`git_bash`、`write_temp`、`remove_file` 改用 MoonBit/`@fs`；`core/ipc` 的 `ensure_dir` 改用 `@fs.mkdir`，POSIX `spawn_detached` 参数解析改用 MoonBit（NUL 分隔 argv 传 C）；新增 11 个 native 单测。`core/exec/stub.c` 1200→1066 行，`core/ipc/ipc_stub.c` 1622→1442 行 |
| 8 | 本地改动（未提交） | `core/ipc` 的行分帧与 blob 编解码迁到 MoonBit：`read_line`/`write_line` 在 `server.mbt` 实现 16 MiB 上限、LF 切分、CRLF 容忍、超长行排空、未消费尾部缓冲；C 仅保留 `cm_ipc_read_chunk`/`cm_ipc_read_error`/`cm_ipc_write_all` 原始块读写。删除 Windows/POSIX 两份 `cm_ipc_read_line`/`cm_ipc_write_line`/blob 编解码（约 270 行）；新增 3 个行协议单测。`core/ipc/ipc_stub.c` 1442→1171 行 |
| 9 | 本地改动（未提交） | `core/exec` 捕获输出归一化迁到 MoonBit：C 的 Windows/POSIX 进程执行只返回原始输出字节，`normalize_captured_output` 在 MoonBit 侧处理 UTF-16 LE/BE BOM、UTF-8 BOM、代理对、孤立代理与嵌入式 NUL；删除 `utf16_to_utf8`/`normalize_output` 及两平台捕获点的归一化逻辑（约 90 行）；新增 4 个归一化单测。`core/exec/stub.c` 1066→973 行 |
| 10 | 本地改动（未提交） | C surface ratchet 门禁从 Python/PowerShell 双实现收敛为 MoonBit 工具 `tools/c_surface`；删除 `tests/linux/check_c_surface.py` 与 `tests/c-surface.ps1`（113 行脚本），`.sh`/`.ps1` 门禁改为 `moon run --target native tools/c_surface`。C 行数不变 |

迁移引入了 `moonbitlang/async@0.22.7` 及 `async/fs`、`async/stdio`，没有引入 Node
运行时依赖。

## 验证

- Windows：`tests/moonbit-migration.ps1` 在批次 0–6 通过，包含 `moon check`、`moon test`
  和 M1–M5 回归 gate；批次 7 尚未在 Windows 上复跑 gate（容器内无法运行 PowerShell 入口）。
- Linux：批次 0–6 在 Docker 镜像中通过 32 个 native 单元测试、C surface 检查和 57 项
  smoke 检查；批次 7 后在 Linux 容器内验证通过 43 个 native 单元测试、C surface 检查和
  57 项 smoke 检查；批次 8 后为 46 个 native 单元测试、C surface 检查和 57 项 smoke 检查；
  批次 9 后为 50 个 native 单元测试、C surface 检查和 57 项 smoke 检查；批次 10 后 C surface
  检查由 `tools/c_surface` 单一 MoonBit 实现执行（Linux/Windows 门禁共用）。干净环境
  需要先运行 `moon update`，入口已包含该步骤。
- POSIX bash 门禁：`tests/moonbit-migration.sh` 是 `tests/moonbit-migration.ps1` 的 bash
  对应入口，依次运行 `c-surface`、`moon update`、`moon check`、`moon build`、`moon test`，
  Linux 主机上追加 `tests/linux/smoke.py`，失败时输出 `MOONBIT_MIGRATION_FAILED: <names>`，
  成功输出 `MOONBIT_MIGRATION_OK`。`tests/linux/run.sh` 直接调用该门禁，GitHub Actions
  `Linux test` 因此自动执行；本地可运行 `bash tests/moonbit-migration.sh`。
- C 基线：`tests/c-surface.json`。生产自维护 C（不含 vendored `sqlite3.c` 与 `spike` 探针）
  从约 4,390 行经批次 0–6 降到 3,347 行，批次 7 后为 3,032 行，批次 8 后为 2,761 行，
  批次 9 后为 2,668 行（`core/exec/stub.c` 973、`core/ipc/ipc_stub.c` 1171、
  `daemon/stub.c` 374、`core/sqlite/shim.c` 129、`core/sqlite/amalgamation.c` 6、
  `cmd/context-moon/stdio_stub.c` 15）。

## 保留的 C 边界

这些文件仍直接调用系统 API、C ABI 或平台线程/进程能力，不在本次迁移范围内：

- `core/ipc/ipc_stub.c`：命名管道/Unix socket、ACL、锁、detached spawn（含 POSIX
  `setsid` 双 fork 与 Windows `DETACHED_PROCESS`/`CREATE_BREAKAWAY_FROM_JOB`）、
  `error_text`/`user_id`/`process_id`，以及 `cm_ipc_read_chunk`/`cm_ipc_read_error`/
  `cm_ipc_write_all` 原始块读写原语。`ensure_dir`、POSIX 参数分词、行分帧与 blob 编解码
  已迁到 MoonBit。
- `core/exec/stub.c`：进程启动与有界输出采集、Job Object/进程组、超时杀进程树、环境清理、
  `reap_and_remove`（POSIX 非子进程无可靠等待原语），以及 Windows `SearchPathW` 语义的
  `which`/`git_bash`（待在 Windows gate 验证后再评估）。输出归一化已迁到 MoonBit。
- `daemon/stub.c`：idle watchdog 与 worker 句柄传递。
- `core/sqlite/shim.c`、`core/sqlite/amalgamation.c`：SQLite C FFI。
- `cmd/context-moon/stdio_stub.c`：stdin TTY 探测。

## 已评估但暂不迁移的方案（2027-01-01）

- `spawn_detached` → `@process.spawn_orphan`：**未采用**。`moonbitlang/async@0.22.7`
  的 POSIX 实现使用 `posix_spawn`，仅设置 `POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF`，
  没有 `setsid`/新会话，daemon 会留在 CLI 的会话与进程组里，终端关闭、Ctrl+C 或按进程组
  清理宿主会连带杀掉 daemon；Windows 侧 orphan 路径按运行时注释刻意不设
  `CREATE_BREAKAWAY_FROM_JOB` 且没有 `DETACHED_PROCESS`。因此保留 C 的 detached 实现。
- daemon idle watchdog → MoonBit 定时任务：**未采用**。daemon 主循环阻塞在 C 的
  `accept`/`read_line` 上，单线程协作调度的 MoonBit 定时任务无法在此期间运行；需要新增
  C 侧的带超时 accept 原语并处理 Windows 命名管道 `ConnectNamedPipe` 超时复用，净减少
  只有几十行且会改变「连接保持打开但静默」时的 idle 语义，收益不足以覆盖风险。因此保留
  C 线程/watchdog。

后续继续减少 C 需要先为这些边界引入可替代的 MoonBit/异步运行时能力，不能只做表面搬迁。
