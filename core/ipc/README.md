# core/ipc — 本机 IPC 传输层

M1 任务 3 的产品化传输层：Windows 命名管道 / POSIX Unix-domain socket（服务端/客户端）、
按当前用户 SID/uid 派生的端点与锁名称、单实例锁、自动拉起、以及递归建目录。
本包**只做传输**；NDJSON / RPC 路由由 daemon（M1 任务 4）实现。
源文件：`ipc_stub.c`（平台 IPC/锁/进程/目录的 native-stub）、`ipc.mbt`（key 清洗、端点命名、
错误码、用户/进程 ID、底层 FFI）、`server.mbt`、`client.mbt`、`singleton.mbt`、`process.mbt`、
`fs.mbt`、`ipc_wbtest.mbt`。仅支持 native（Windows/Linux）。

## 最终公开 API（以 `moon info` 生成的 `.mbti` 为准）

```moonbit
pub suberror IpcError { IpcError(String) }

pub struct Names {
  key : String      // 生效的（已清洗/截断的）key
  pipe : String     // \\.\pipe\context-moon-<sid>-<key>
  mutex : String    // Local\context-moon-<sid>-<key>-singleton
}
pub struct Listener { /* 私有 */ }
pub struct Conn { /* 私有 */ }

pub fn names(key? : String) -> Names
pub fn user_id() -> String
pub fn process_id() -> Int32
pub fn max_line_bytes() -> Int32
pub fn default_connect_timeout_ms() -> Int32
pub fn win32_error_text(code : Int32) -> String

pub fn listen(pipe_name : String) -> Listener raise IpcError
pub fn accept(listener : Listener) -> Conn raise IpcError
pub fn read_line(conn : Conn) -> String? raise IpcError
pub fn write_line(conn : Conn, line : String) -> Unit raise IpcError
pub fn disconnect(conn : Conn) -> Unit
pub fn close(conn : Conn) -> Unit
pub fn close_listener(listener : Listener) -> Unit

pub fn connect(pipe_name : String, timeout_ms? : Int32) -> Conn raise IpcError

pub fn lock_acquire(mutex_name : String) -> Int32
pub fn lock_release() -> Unit

pub fn spawn_detached(exe_path : String, command_line_suffix : String) -> Int32 raise IpcError
pub fn quote_arg(arg : String) -> String
pub fn ensure_dir(path : String) -> Unit raise IpcError
```

可选参数调用写法：`names()` 或 `names(key="gate")`；`connect(pipe)` 或
`connect(pipe, timeout_ms=500)`（默认 5000 ms）。`Int` 在 native 上即 `Int32`。

## 端点派生（`names` / `user_id`）

- **用户部分来自当前进程 token 的用户 SID**（`OpenProcessToken` + `TokenUser` +
  `ConvertSidToStringSid`），不是 ANSI 用户名；非 ASCII 用户名不影响命名或 ACL。
  SID 形如 `S-1-5-21-...-1001`，只含 `[A-Za-z0-9-]`。
- **key**：有 `key=` 参数用它；否则读环境变量 `CONTEXT_MOON_IPC_KEY`；空/未设 → `default`。
  清洗规则：UTF-8 字节中不属于 `[A-Za-z0-9_-]` 的每个字节替换为 `_`，并截断到 64 字节。
  `Names.key` 是清洗后的生效值（不同原始 key 可能碰撞到同一名称；仅用于测试/隔离键）。
- 管道：`\\.\pipe\context-moon-<sid>-<key>`；互斥体：
  `Local\context-moon-<sid>-<key>-singleton`。不使用 `Global\`。
- 端点名称全局可预测；其他用户无法连接/创建（ACL + `FILE_FLAG_FIRST_PIPE_INSTANCE`），
  但理论上可被抢注造成启动失败（DoS），尚未处理。
- 运行目录约定仍是 `~/.context-mode/context-moon/run`（Windows 为
  `%USERPROFILE%\.context-mode\context-moon\run`）；调用方用 `ensure_dir` 创建，本包不拼路径。

## 安全属性（ACL）

每次创建管道实例与互斥体都使用受保护 DACL：
`D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;<当前用户SID>)`，只允许 SYSTEM、Administrators、当前用户；
管道额外带 `PIPE_REJECT_REMOTE_CLIENTS`（并带 `PIPE_ACCESS_DUPLEX`/`PIPE_TYPE_BYTE`/
`PIPE_READMODE_BYTE`/`PIPE_WAIT`）。管道缓冲 64 KiB、`nMaxInstances=16`；第一个实例带
`FILE_FLAG_FIRST_PIPE_INSTANCE`。ACL 跨 Windows 用户实际连接被拒**未实测**（当前环境只有一个
登录用户）；SDDL 构造与内核对受限 DACL 的接受已实测。

## 行协议（`read_line` / `write_line`）

- 帧 = UTF-8 字节 + `\n`（`write_line` 总是补一个 `\n`）。`write_line` 拒绝含 `\n` 的内容
  （抛 `IpcError`，不写出任何字节），也拒绝超过 `max_line_bytes()` 的行（16 MiB = 16777216 字节，
  不含行尾 LF）。
- `read_line` 返回**不含行尾**的内容：去掉终止 `\n`；若 `\n` 前紧邻一个 `\r` 也去掉（CRLF 容忍）。
  行内其他 `\r` 保留。注意：`write_line` 的行若以 `\r` 结尾，对端读到的会少这个 `\r`。
- **EOF 约定**：正常 EOF 返回 `None`；EOF 前最后一行没有 `\n` 时，先返回 `Some(该行)`，下一次
  调用才返回 `None`。空行（`\n`）是 `Some("")`，与 EOF 可区分。
- 分片/粘包：MoonBit 侧（`server.mbt`）按 64 KiB 分块读取，未消费尾部保存在 `Conn.pending`
  中，任意分片/一次多行都能正确切分；单行可跨多个分块（gate 用 152016 字节的行验证，超过
  64 KiB 管道缓冲）。C 侧只提供 `cm_ipc_read_chunk`/`cm_ipc_read_error`/`cm_ipc_write_all`
  原始块读写原语。
- 长度安全：从不把 `Bytes` 当 C 字符串；行长来自编码后的字节长度。超过 `max_line_bytes()`
  的读：继续吞掉该行直到 `\n`/EOF（保持帧同步）后抛 `IpcError`；不截断、不崩溃。
- UTF-8：`write_line` 用 `@utf8.encode`；`read_line` 用 lossy 解码（非法 UTF-8 变成替换字符，不抛错）。
- 错误：`read_line` 的对端关闭（`ERROR_BROKEN_PIPE`/`ERROR_PIPE_NOT_CONNECTED`/`ERROR_NO_DATA`）按
  EOF 处理，其他 I/O 错误抛 `IpcError`；`write_line` 的 I/O 错误抛 `IpcError`。错误消息以
  `ipc <operation> ...` 开头，含 Win32 错误码和系统文本（`FormatMessageW` → UTF-8）。
- 读写都是阻塞的：没有读/写超时。`write_line` 在管道缓冲满时阻塞到对端读取。
- `Conn`/`Listener` **不是线程安全的**；一个 `Conn` 只应由一个线程读写。

## 服务端生命周期

- `listen(pipe_name)`：创建第一个管道实例；`CreateNamedPipeW` 失败（例如已有同名实例 →
  win32 5）抛 `IpcError`。
- `accept(listener)`：阻塞到有客户端连接；返回前**先创建下一个监听实例**并挂到 listener 上。
  因此客户端可以在服务端仍在处理上一个连接时调用 `CreateFile` 成功并排队等待。
  若客户端连上后立刻消失（`ERROR_NO_DATA`），accept 自动回收并重建实例后继续等，不向调用方报错。
- **服务端一次只服务一个 Conn**（accept 循环由调用方调度）。本包不提供线程/多路复用，
  “并发连接”只到“可排队连接”为止；daemon 若要同时处理多个 in-flight 请求，需要自行设计
  （MoonBit native 侧没有 OS 线程封装；不要把 MoonBit 闭包交给 C 线程回调）。
- `disconnect(conn)` / `close(conn)`：同一实现，幂等。服务端句柄执行
  `DisconnectNamedPipe` + `CloseHandle`（不调用会阻塞的 `FlushFileBuffers`）；客户端句柄直接关闭。
  `disconnect` 名为兼容/语义清楚。**不会等待对端读完**：`write_line` 返回只表示数据已进入管道
  缓冲；若写完立即 close，请由协议保证客户端已读取（常见做法：客户端读到响应后自己关闭，
  服务端读到 EOF 再 disconnect）。
- `close_listener(listener)`：关闭监听实例（丢弃排队中的客户端），幂等。**不支持**在另一线程
  阻塞于 `accept` 时关闭 listener 来打断 accept；没有 `CancelSynchronousIo`/超时。
  优雅退出可由协议层在活动连接上处理 shutdown 后退出 accept 循环实现。
- 进程崩溃/被强杀时，内核回收管道实例与互斥体：同名端点可立即重新 `listen`（spike 与 gate 的
  重启路径都验证过）。

## 客户端（`connect`）

- `CreateFileW` 成功即返回；`ERROR_PIPE_BUSY` → `WaitNamedPipeW(剩余时间)` 后重试；
  `ERROR_FILE_NOT_FOUND` → 最多睡 25 ms 后重试；其他错误立即失败。总时长到 `timeout_ms`
  （默认 5000，负值按 0）为止。超时于 busy → win32 121；一直找不到 → win32 2。
  `timeout_ms=0` 表示只尝试一次。
- 自动拉起建议：先 `connect(pipe, timeout_ms=0/短)` 失败 → `lock_acquire`/`spawn_detached` →
  `connect(pipe, timeout_ms=5000~10000)` 重试等待 daemon 就绪。

## 单实例锁（`lock_acquire` / `lock_release`）

- 互斥体是**基于存在性**的：`CreateMutexW(&sa, FALSE, name)` 成功后保持句柄打开；
  `ERROR_ALREADY_EXISTS` 表示已有实例 → 返回 1 并关闭本次句柄。
- 返回：`0` 获得；`1` 已存在/被占（第二实例）；负数 `= -Win32ErrorCode` 为其他错误
  （如 ACL/名字错误）。`win32_error_text(-rc)` 可取系统文本。
- `lock_release()` 关闭句柄（无所有权语义，也不需要 `ReleaseMutex`）；进程退出/崩溃由内核释放。
- `Local\` 命名空间是每登录会话隔离；跨会话由管道第一个实例的 `FILE_FLAG_FIRST_PIPE_INSTANCE`
  兜底（未实测）。同一进程里重复 `lock_acquire` 直接返回 1；**每进程只保留一份锁**，
  不支持同时持有多个不同互斥体，也不做线程同步（单线程调用）。

## 自动拉起（`spawn_detached` / `quote_arg`）

- `spawn_detached(exe_path, command_line_suffix)`：`CreateProcessW(lpApplicationName=exe_path,
  lpCommandLine="<exe_path>" + " " + suffix)`；`bInheritHandles=FALSE`、
  `DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP`（无控制台、不继承标准句柄或其它句柄、新进程组），
  并尝试 `CREATE_BREAKAWAY_FROM_JOB`，若作业对象不允许（`ERROR_ACCESS_DENIED`）则退回不带该项重试。
  成功后立即关闭线程/进程句柄，不等待子进程；返回 0（不返回 pid，也不把它加入作业）。
  失败抛 `IpcError`（含 win32 码）。子进程继承本进程环境。
- **不经过 shell**：`command_line_suffix` 原样接到命令行，`cmd.exe` 不参与。后缀中的每个参数应由
  调用方用 `quote_arg` 引用；不要把未引用的用户数据拼进后缀。`exe_path` 不能含 `"`（Windows 路径本身
  不允许），会作为 `argv[0]` 被引号包裹。
- `quote_arg(arg)`：按 MSVCRT（`CommandLineToArgvW` 之外的标准 C 运行时）规则引用单个参数：
  空串 → `""`；不含空格/Tab/`"`/CR/LF 原样返回；否则加引号，反斜杠在 `"` 前翻倍、结尾反斜杠
  翻倍、`"` 前加反斜杠。单测覆盖空格、Tab、内嵌引号、结尾反斜杠、含空格路径。
- gate 步骤 F 实测：detached 子进程（同一 probe exe，带含空格的 marker 目录参数）成功创建目录。
- 限制：如果父进程位于不允许 breakaway 的 Job 且系统拒绝，子进程可能随 Job 关闭而被杀（由外层
  策略决定）；不提供 `CREATE_NEW_CONSOLE`/`CREATE_NO_WINDOW` 选项；不重定向子进程 stdio
  （子进程应自行写日志文件）。

## 目录（`ensure_dir`）

- `ensure_dir(path)`：UTF-8 路径，`/` 与 `\` 均可；逐级 `CreateDirectoryW`，已存在目录（含并发创建）
  视为成功（幂等）；路径某段存在但不是目录 → `IpcError`（`ERROR_DIRECTORY`）；空路径 → `IpcError`。
- 支持盘符绝对路径（`C:\a\b`）与 UNC（`\\server\share\a\b`），相对路径相对当前目录；
  末尾分隔符被去掉（`C:\` 保留）。不做 `.`/`..` 规范化，调用方应传规范化路径。

## 测试与 gate

```powershell
# 本包单测（15 个：names/sanitize、锁、ensure_dir、quote_arg、connect/spawn 失败、
# 参数解析、行协议往返/多帧/CRLF/EOF/拒绝换行）
moon test core/ipc --target native
# 全仓检查
moon check --target native
# 进程级 gate（A–F；构建并直接运行构建产物 exe，不通过 moon run 重链）
powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_core_probe\gate.ps1
# 末行应为 GATE_OK (key=core-gate-<pid>)
```

gate 使用探针 `spike/ipc_core_probe`（`serve <n>`、`client <tag>`、`refuse`、`listen-raw`、
`connect-fail`、`mkdir`、`spawn`、`names`）。A/C 用 2 个顺序客户端，每次发 3 行（含中文/emoji、
约 152–168 KB 的长行、空行）并逐行比对回显；B 验证 mutex 与首个管道实例双重拒绝；D 验证关闭后
端点消失、重启后同名端点可用；E 验证嵌套目录；F 验证 detached spawn + 带空格参数。日志用
`fflush(NULL)` 每行刷新，gate 轮询服务端日志推进步骤。

## 已知限制 / 未验证项

- 仅 Windows；Unix socket 未实现（仓库当前只验证 Windows）。
- 无真正的并发服务端（无线程/多路复用）；无 accept/read/write 取消或超时；关闭 listener 不能
  打断阻塞的 accept。
- 跨 Windows 用户的 ACL 拒绝未实测；跨会话 `Local\` 互斥体边界未实测。
- `spawn_detached` 未实测父进程被杀/Job 关闭场景；gate 只验证一次成功拉起与参数引用。
- 单行上限 16 MiB（内存占用同量级）；超长读取会先排空整行再报错。
- `quote_arg` 按 MSVCRT 规则；非 CRT 参数解析器或 `cmd.exe` 语义不同（本包不用于 shell）。
- `names()` 的 key 清洗是逐字节替换，可能产生名称碰撞；管道名可被抢注（DoS）。
- 每个 `Conn`/`Listener` 非线程安全；`lock_acquire` 进程内单份且非线程安全。
