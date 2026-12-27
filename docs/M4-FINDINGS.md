# M4 执行工具：已实现范围、验收证据与限制

> 日期：2026-12-26。范围：`ctx_execute`、`ctx_batch`、`ctx_search` 的 `source` 过滤，以及 M2 的 read 拒绝文案更新。
> 行为基线来自上游 `context-mode@2.2.25` 的公开工具描述、schema 与本地黑盒 probe（只记录行为，不复制其代码/文档文本）。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `core/exec/exec.mbt`、`core/exec/stub.c`、`core/exec/moon.pkg` | MoonBit 原生执行库：参数数组启动（不拼 shell 字符串）、工作目录、环境清理、capture、超时杀进程树、background pid、临时脚本管理 |
| `core/tools/exec_tools.mbt` | `ctx_execute` / `ctx_batch` 的参数校验与实现：语言映射、`file`/`intent`/`timeoutMs`/`background`/`summary`、大输出索引、匹配行/尾部预览、`ctx_search` 指针 |
| `core/tools/tools.mbt` | 工具列表按上游顺序加入 `ctx_execute`、`ctx_batch`（现共 8 个）；`ctx_search` 支持 `source` 精确过滤、`offset` 分页、`sort=timeline` + `after` 时间线、“空 query + source”分页取末尾行；`ctx_index` 对 `url` 明确报不支持；`call_at` 传入请求 cwd |
| `core/index/index.mbt` | `search`/`search_source`/`source_lines` 支持 `OFFSET`；新增 `timeline` 按时间合并当前范围的 sources 与 events；FTS 结果仍按 rank 排序 |
| `daemon/daemon.mbt`、`daemon/stub.c`、`core/ipc/` | `tool.call` 把请求 cwd 传给工具；read 拒绝文案改为提供 ranged read 或 `ctx_execute` 替代。daemon 把 `ctx_execute`/`ctx_batch` 的 `tool.call` 交给短命 `__exec-worker` 进程执行，worker 直接把响应写回客户端管道；daemon 立即回到 accept 循环 |
| `hosts/dsh/index.js` | DSH 伴生插件新增 `ctx_execute` / `ctx_batch` 的 raw ToolDefinition（共 8 个工具） |
| `tests/m4-exec.ps1`、`tests/fixtures/verify_m4_exec.mjs` | M4 gate：工具 schema、语言执行、退出码、超时与进程树、环境、`file`、大输出索引与 source 检索、background、`ctx_batch`、参数错误、DB 校验 |

## 2. 行为约定

- 语言映射：
  - `shell`、`bash`、`sh`：Windows 需要 Git Bash（通过 `git` 安装位置探测 `<Git>/cmd/../bin/bash.exe` 等，不回退到 WSL 的 `bash.exe`）；非 Windows 用 `sh`。
  - `powershell`：`pwsh`/`powershell`；脚本加 UTF-8 BOM 与 `[Console]::OutputEncoding = UTF8` 前导，Windows PowerShell 5.1 输出按 UTF-8 读取。
  - `javascript`/`typescript`：`node`，临时 `.js`/`.ts`；`python`：`python`/`py`/`python3`，临时 `.py`。
  - 其他语言名：要求 PATH 上存在同名可执行程序，脚本临时文件不带扩展名。
- `file` 解析为绝对路径并通过 `CTX_FILE` 传给子进程；`intent` 触发检索式返回；`timeoutMs` 默认且最大 `600000`；`background` 返回 pid；`summary` 加退出状态与代码回显。
- 子进程环境移除 `NODE_OPTIONS`、`NODE_*_OPTIONS`、`NODE_REPL_EXTERNAL_MODULE`、`NODE_V8_COVERAGE`、`BUN_OPTIONS`、`DENO_OPTIONS`，默认设置 `NO_COLOR=1`、`FORCE_COLOR=0`、`PYTHONUTF8=1`。
- 合并 stdout/stderr；非 0 退出码按工具错误返回。输出不超过 `OUTPUT_CAP`（16384B）且未带 `intent` 时直接返回；超过或带 `intent` 时完整写入共享 `sources/chunks/line_units`，返回有界预览与 `ctx_search` 指针。
- `ctx_batch` 顺序执行 shell 命令并合并输出；小输出本地匹配；大输出写入共享索引；命令失败作为内容返回（工具不报错）。
- 每次执行调用写一条 `events` journal：成功执行记为 `cmd`，失败记为 `toolerr`；`bytes`/`sandbox_bytes` 记录完整输出大小，`body` 保存返回给模型的文本（大输出时是有界预览），`returned_bytes` 记录返回文本大小，`ctx_stats` 能看到执行调用带来的节省量。background 的 `exit_code` 为 NULL。
- `ctx_search` 的 `source` 按 label 精确过滤；`queries:[""]` + `source` 返回该 source 的末尾行，便于沿执行输出指针取回全文。
- `ctx_search` 的 `offset`：relevance 查询跳过前 N 个 chunk 命中；`source` + 空 query 时按行从尾部向前翻页（offset=8 返回更早的 8 行）。`sort=timeline` 按毫秒时间戳升序返回 scope 内的 sources 与 events（不按 queries/source 过滤），用 `after` 翻页；timeline 不接受 `offset`，relevance 不接受 `after`。
- `ctx_index` 的 `url` 参数已在 schema 中暴露；调用时返回“不支持的 url”错误，不发起网络请求（URL 索引留到后续）。

## 3. Gate 与证据

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m4-exec.ps1   # M4_EXEC_OK
moon test --target native                                               # 30/30
```

2026-12-27 本地结果：`tests/m4-exec.ps1` 全部通过（`M4_EXEC_OK`）；M1/M2/M3 既有 gate 与 `moon test` 均通过。
`tests/m4-exec.ps1` 覆盖：8 个工具 schema；shell/powershell/javascript；非 0 退出码；summary；超时与进程树终止（子进程未落盘标记）；`NODE_OPTIONS` 清理与 `CTX_FILE`；12000 行输出带 intent/不带 intent 的有界返回与 source 检索；source 行与 relevance 命中分页；timeline 的 source/event 排序、`after` 与参数互斥；`url` 明确报不支持；background 返回 pid、继续运行并清理临时脚本；`ctx_batch` 小输出、失败命令、大输出索引；未知字段/语言/超时/空 queries 校验；**长 `ctx_execute` 运行期间另一请求仍由 daemon 快速响应**；数据库 sources/line_units/FTS/events/integrity 校验。

## 4. 限制 / 未完成

- 执行隔离方式：daemon 把 `ctx_execute`/`ctx_batch` 的 `tool.call` 交给短命 worker 进程，worker 自己执行并写回客户端管道；每次调用有一次进程启动开销。daemon 对其他同步长操作仍没有通用并发化，直接调用 `@daemon.handle_request` 的进程内测试也仍是同步路径（外部 daemon 连接不受影响）。
- daemon 在 worker 运行期间仍可能按 idle 配置退出；worker 会继续完成当前调用并写回响应，新请求会拉起新的 daemon。
- Linux POSIX 执行路径已由 `tests/linux/smoke.py` 实测（shell/python、超时杀整个进程组、background、worker hand-off、较大输出索引）；macOS 仍未实测。Windows 路径已通过 gate。Windows 的进程树终止依赖 Job Object，若 `AssignProcessToJobObject` 失败会退化为 `TerminateProcess`（子进程可能残留）。
- background 在 Windows 上由独立的 `__exec-reaper` 进程在子进程退出后清理临时脚本（不依赖发起调用的 worker 存活）；非 Windows 仍可能残留临时脚本。background 的 stdout/stderr 被丢弃。
- pre-tool 与上游 2.2.25 的黑盒行为对齐：只对无范围整读 `Read`/`read_file` 且文件 >16384B 拒绝；上游 hook 对 Bash/PowerShell 的 shell 命令不返回拦截（probe 结果为空），因此不额外增加 shell 预检。
- 单次输出采集上限为 16 MiB，超过时明确标注截断，而不是无限采集。
- 本切片完成时 `ctx_upgrade`、`setup`/`upgrade` 尚未实现；这些现已在 M5 落地，见 [M5-FINDINGS.md](M5-FINDINGS.md)。URL 索引（目前明确报不支持）、更多运行时探测、完整官方沙盒边界与真实宿主端到端仍未完成。

## 5. 下一步建议

1. 补齐 macOS 原生 gate，以及 Linux/macOS 的更多语言运行时、真实宿主触发和 Windows `AssignProcessToJobObject` 失败场景。
2. 进入 M5 安装/升级/发布；URL 索引与真实宿主端到端另行排期。
