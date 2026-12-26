# spike/ipc_probe — Windows 本机 IPC + 单实例锁 + 并发连接

M0 技术验证（任务 4）。只验证 Win32 命名管道与单实例互斥体在 MoonBit native 目标下可用，
不是生产实现。

## 文件

| 文件 | 作用 |
| --- | --- |
| `moon.pkg` | executable / native；通过 `native-stub` 挂 `ipc_stub.c` |
| `main.mbt` | CLI：`server` / `client <nonce> [hold_ms]` / `shutdown` / `names` |
| `ipc_stub.c` | Win32 封装：命名管道、当前用户 SID 的 DACL、互斥体、服务端线程 |
| `gate.ps1` | 可重复执行的完整 gate（构建 + 7 步验证 + PASS/FAIL 汇总） |
| `pkg.generated.mbti` | `moon info` 生成 |

## 设计

- **管道名**：`\\.\pipe\context-moon-<用户名>-<key>`。`key` 来自环境变量
  `CONTEXT_MOON_IPC_KEY`（缺省 `default`），仅用于测试隔离；不是 `Global\` 命名空间。
- **ACL**：每次创建管道/互斥体都用当前进程 token 的用户 SID 构造受保护 DACL：
  `D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;<当前用户SID>)`，只允许当前用户、SYSTEM、
  Administrators；不使用默认 ACL。服务端启动日志会打印实际 SDDL（`ACL ...`）。
  管道额外带 `PIPE_REJECT_REMOTE_CLIENTS`。
- **单实例锁**：`Local\context-moon-<用户名>-<key>-singleton` 互斥体
  （`CreateMutexA`，`ERROR_ALREADY_EXISTS` → 打印 `SERVER_REFUSED` 并退出码 2）。
  第一管道实例另带 `FILE_FLAG_FIRST_PIPE_INSTANCE` 作为第二道保险（互斥体按会话隔离，
  跨会话时由它兜底）。
- **并发**：accept 循环在 `ConnectNamedPipe` 后为连接创建线程（`CreateThread`），并立即
  创建下一个待连接实例（`nMaxInstances` 取 16）。
- **协议**（按行，UTF-8/ASCII）：`ping <x>` → `pong <x>`；`shutdown` → `bye` 并退出服务端；
  其它 → `err unknown`。服务端对每条连接独立回显相同后缀，用于验证响应不串线。
- **清理**：`shutdown` 写回 `bye`、置标志并自连一次唤醒 accept 循环；主线程等待 handler
  退出后 `CloseHandle` 管道、`ReleaseMutex` + `CloseHandle` 互斥体，打印
  `SERVER_STOPPED` 退出 0。进程被强杀时由内核回收句柄/互斥体（gate 第 7 步验证）。

## 构建与 gate

```powershell
moon build --target native
powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_probe\gate.ps1
```

gate 使用环境变量 `CONTEXT_MOON_IPC_KEY=gate`，直接运行
`_build\native\debug\build\spike\ipc_probe\ipc_probe.exe`，依次验证：

1. 服务端 A 启动（`LISTENING`，打印 ACL/管道名/互斥体名）
2. 第一个客户端 `client c1` 完成两次 ping/pong
3. 两个并发客户端：a 在两次 ping 之间保持连接 1500ms；b 在 a 保持期间完成全部请求，
   且服务端日志显示 b 的请求全部落在 a-1 与 a-2 之间
4. 第二个 `server` 被拒绝（`SERVER_REFUSED`，退出 2），原服务端仍可服务
5. `shutdown` 后服务端退出 0、`SERVER_STOPPED`；再连接失败（Win32 code 2）
6. 重新启动服务端成功并可服务
7. （附加）`Stop-Process -Force` 强杀后再启动成功

成功时最后一行输出 `GATE_OK (key=gate)`。

## 手动用 `moon run` 的注意事项

`moon run --target native spike/ipc_probe -- ...` 每次都会先尝试重新链接
`_build/native/debug/build/spike/ipc_probe/ipc_probe.exe`。若该 exe 正作为服务端运行，
链接会失败（`LNK1104: 无法打开文件 ipc_probe.exe`）。因此：

- 后台服务端请直接运行构建产物（gate 的做法），或先复制一份 exe 再运行；
- 客户端 / 第二次 `server` / `shutdown` 可以用 `moon run` 正常执行
  （退出码会透传：第二服务端为 2）。
- 脚本中若用 `Start-Process -PassThru` 记录进程退出码，需在启动后立刻访问一次
  `$p.Handle`，否则进程退出后 `ExitCode` 为空。

## 未验证 / 风险

- 未以另一个 Windows 用户实际连接验证 ACL 拒绝（当前环境只有一个登录用户）；只验证了
  SDDL 构造成功、被系统接受，且日志打印了受限 DACL。
- 跨会话（同一用户两个登录会话）互斥体是 `Local\` 作用域，首个会话外由
  `FILE_FLAG_FIRST_PIPE_INSTANCE` 兜底拒绝第二个服务端；该路径未实测。
- 管道名可预测：其他用户虽无法连接（ACL），仍可能先占同名管道造成我们启动失败（DoS），
  未处理；生产需评估随机后缀或更严格启动诊断。
- 服务端 `shutdown` 后等待 handler 最长 5s；若仍有客户端阻塞在 `ReadFile`，进程退出会
  直接终止这些线程，未做 `CancelSynchronousIo` / 优雅排水。
- 协议解析放在 C handler 线程里（为了最小验证线程模型）；生产应把协议层移回 MoonBit，
  或改用 MoonBit 自己的并发原语。
- 管道名/用户名派生用 ANSI API（`GetUserNameA`），非 ASCII 用户名会被清洗为下划线；
  与 SID 的 ACL 不受影响但可读性下降。
- 只支持 Windows；`ipc_stub.c` 未提供非 Windows 实现（`supported_targets = "native"`
  且仓库当前只验证 Windows）。
