# 对外契约

这是宿主入口、CLI、工具和 daemon 之间的约定。改字段/名字/默认值前先改本文件。

## 1. 兼容外观

| 项目 | 约定 |
|---|---|
| 调用名/可执行名 | `context-moon` 与 `context-mode`（同一实现，行为一致；发布物同时提供） |
| 数据根目录 | `~/.context-mode`；兼容 `CONTEXT_MODE_DATA_DIR` 覆盖（上游同义；测试隔离也用它） |
| 项目数据库 | `~/.context-mode/projects/<projectKey>/context.db`，与上游共用 |
| MCP server 名 | `context-mode`（具体工具前缀由宿主插件名决定） |
| 工具名 | 与上游一致，共 9 个：`ctx_execute`、`ctx_batch`、`ctx_index`、`ctx_search`、`ctx_resume`、`ctx_stats`、`ctx_doctor`、`ctx_upgrade`、`ctx_purge` |
| 宿主插件身份 | 在宿主允许时沿用插件名/服务键 `context-mode`、工具名 `ctx_*`、skills 名（见 COMPATIBILITY） |
| 宿主机标识 | `claude-code`、`codex`、`pi`、`dsh`；未知值按普通字符串保留，不硬编码分支逻辑 |

目标是完整替代 Context Mode：外部调用方式、数据、工具面与插件身份对齐，内部实现可以完全不同。
完整兼容矩阵和边界见 [COMPATIBILITY.md](COMPATIBILITY.md)。

## 2. 工具面

工具语义以参考项目 `docs/tools.md` 为行为基线；本表说明本项目的实现顺序与边界。
所有工具拒绝未知输入字段；错误要在工具结果中明确说明，不能静默忽略。

| 工具 | 作用 | 本项目阶段 |
|---|---|---|
| `ctx_index` | 索引文本/文件（URL 后续）；完整写入共享 DB | M1 |
| `ctx_search` | 在 session/worktree/project 范围检索已索引内容，返回匹配片段与入口 | M1 |
| `ctx_resume` | 不带 seq 返回状态块；带 seq 返回指定行/内容 | M1（状态块部分依赖 M2 的 journal） |
| `ctx_stats` | 会话/项目/累计的节省量统计 | M2 |
| `ctx_purge` | 按 session/source/project 删除索引数据 | M2 |
| `ctx_doctor` | 只读诊断安装、数据、schema、daemon | M2 |
| `ctx_execute` | 在项目目录执行短代码/命令，只返回其输出（有界） | M4 |
| `ctx_batch` | 多命令执行 + 检索一次完成 | M4 |
| `ctx_upgrade` | 兼容的安装/升级/卸载入口；作用于本项目安装，不下载上游 npm 包 | M5 |

关键输入（目标面，完整字段校验与错误文案在实现时按参考基线补齐）：

- `ctx_search`: `queries[]`、`scope?`（`session` / `worktree` / `project`，默认 `worktree`）、
  `source?`、`offset?`、`sort?`（`relevance` / `timeline`）、`after?`。
- `ctx_resume`: `session?`、`seq?`。
- `ctx_index`: `content?`、`path?`、`source?`；`url?` 放到后续，不提供时要明确报不支持。
- `ctx_purge`: `session?`、`source?`、`project?`。
- `ctx_execute`: `language`、`code`、`file?`、`intent?`、`timeoutMs?`、`background?`、`summary?`。
- `ctx_batch`: `commands[]`、`queries[]`。
- `ctx_upgrade`: `mode?`（升级/卸载）、`confirmDelete?`。
- `ctx_stats` / `ctx_doctor`: 无参数。

执行工具（M4）当前约定：

- `language`：`shell`、`powershell`、`javascript`、`typescript`、`python`，或 PATH 上可执行程序名。
  Windows 的 `shell`/`bash`/`sh` 需要 Git Bash（按 Git 安装位置探测，不回退到 WSL 的 `bash.exe`）；
  非 Windows 的 `shell` 用 `sh`。`powershell` 依次探测 `pwsh`/`powershell`，`javascript`/`typescript` 用 `node`，`python` 探测 `python`/`py`/`python3`。
- 子进程在请求的 `cwd` 中运行；`file` 解析成绝对路径并写入 `CTX_FILE`；
  子进程环境移除 `NODE_OPTIONS`、`NODE_*_OPTIONS`、`NODE_REPL_EXTERNAL_MODULE`、`NODE_V8_COVERAGE`、`BUN_OPTIONS`、`DENO_OPTIONS`，
  并默认设置 `NO_COLOR=1`、`FORCE_COLOR=0`、`PYTHONUTF8=1`。
- `timeoutMs` 必须为正整数；超过 `EXEC_TIMEOUT_MS` 时按上限处理；超时返回明确错误并杀整个进程树。
  `background: true` 立即返回 pid，不捕获其输出；`summary: true` 在结果前附退出状态和代码回显。
- 输出合并 stdout/stderr；非 0 退出码按工具错误返回。合并输出不超过 `OUTPUT_CAP` 时直接返回；
  超过 `OUTPUT_CAP` 或带 `intent` 时，完整输出写入共享索引并返回有界片段/匹配行与 `ctx_search` 指针。
  单次捕获上限为 `EXEC_CAPTURE_CAP`，超过时结果明确标记截断。
- `ctx_batch` 顺序执行 shell 命令并合并输出；大输出写入共享索引；某条命令非 0 退出作为内容返回，不把整个工具标成错误。
- `ctx_search` 的 `source` 按 source label 精确过滤；带非空 `source` 时允许空 query，用来取回该 source 的末尾行。
- `ctx_search` 的 `offset` 用于 relevance 命中或 source 行分页；source + 空 query 时从末尾向前翻页。`sort=timeline` 用 `after`（毫秒时间戳）翻页，按 scope 列出 sources 与 events（不按 queries/source 过滤），不使用 `offset`。
- 通过 daemon 的 `tool.call` 调用 `ctx_execute`/`ctx_batch` 时，daemon 把请求交给短命 worker 进程，
  worker 直接把响应写回客户端管道；RPC 请求/响应形状不变，daemon 在长执行期间继续服务其他连接。

规则：

1. 工具自身（`ctx_*`）的输出不再被 post-hook 索引/替换，防止递归。
2. 工具返回文本有统一上限；超长的结果通过索引/检索入口给出，不静默截断到模型不知情。
3. 输入范围（如 `scope`、`source`）和身份分开处理；`session` 过滤来自入口身份，工具参数不能伪造成别的会话身份。
4. 兼容工具名优先于重新发明命名；若未来改名，需要同时更新宿主 skills、契约和迁移说明。

## 3. CLI 入口

**两个名字都要支持**：`context-moon`（本项目名）和 `context-mode`（上游兼容名）。
发布物同时提供两个可执行名；同一二进制按 `argv[0]` 或包装分派，两者行为、退出码和 stdio 约定一致。
完整兼容表见 [COMPATIBILITY.md](COMPATIBILITY.md)。

```text
<cmd>                           # stdin 非 TTY → MCP stdio；终端 → help
<cmd> server [--agent <id>]     # MCP stdio
<cmd> mcp [--agent <id>]        # server 的兼容别名
<cmd> hook --agent <id>         # 单次宿主 hook（兼容上游形式）
<cmd> hook <platform> <event>   # 上游旧形式；支持/不支持的处理见 COMPATIBILITY
<cmd> help [command] | -h | --help
<cmd> -v | --version
<cmd> doctor [兼容 flags]       # M2 起
<cmd> setup [兼容 flags]        # M5 完成完整对齐
<cmd> upgrade [兼容 flags]      # M5；升级本项目安装，不下载上游
context-moon daemon             # 本项目扩展：前台共享 daemon
context-moon version            # 本项目扩展：等价 --version
```

- `hook`：从 stdin 读宿主 payload，向 daemon 发 RPC，向 stdout 写宿主要求的响应；
  任何内部错误、超时或 daemon 不可用都必须输出宿主可接受的**放行**结果并记本地日志。
  `--agent` 支持本项目的一等宿主（`claude-code`/`codex`/`pi`/`dsh`）；不支持的 agent/platform
  按上游兼容规则 fail-open，不假装成功。
- `mcp`/`server`/bare-pipe：只负责 MCP 协议与 RPC 转发，不实现独立业务逻辑；工具实现只有一份。
  接受 `--agent` 但不要因未知/非一等 agent 拒绝启动通用 MCP server。
- `doctor`/`setup`/`upgrade`：保留上游同名入口和常用 flags；`doctor` 只读；`setup` 配置/修复本项目的宿主接入，
  但**不静默替换**旧的 context-mode 宿主条目；`upgrade` 升级**本项目**安装。
  当前 setup apply/remove 支持 `claude-code`、`codex` 和 `dsh`（DSH 必须带 `--profile`）；旧条目只能由
  用户显式执行新增的 `migrate` 命令处理（当前 `claude-code`/`codex`/`dsh`；DSH 需 `--profile`）。
  退出码遵循 `0` 成功、`1` 失败、`2` 用法错误、`130` 中断。
- `daemon`：前台运行共享实例（便于调试）；默认自动拉起由入口命令完成。
- 允许后续增加子命令，但不能改变已有名字与语义；新增参数必须向后兼容，且不能破坏 `context-mode` 兼容调用。

## 4. 本机 RPC

### 4.1 传输与帧

- Unix：`~/.context-mode/context-moon/run/daemon.sock`；
  Windows：当前用户可访问的命名管道（名称包含用户标识，集中定义）。
- 使用 UTF-8 JSON；一行一个请求/响应（NDJSON）。大 payload 通过 JSON 字符串转义；
  不把原始未转义换行放入帧中。客户端读一行响应后可以关闭连接；daemon 必须支持并发连接。
- 版本字段 `v` 当前为 `1`。请求 id 由客户端生成，仅用于关联/日志；daemon 原样回传。
- 请求包含：

```json
{
  "v": 1,
  "id": "req-...",
  "op": "hook.post",
  "host": "claude-code",
  "sessionId": "...",
  "projectRoot": "E:/work/repo",
  "cwd": "E:/work/repo",
  "payload": {},
  "limits": {}
}
```

响应包含：

```json
{ "v": 1, "id": "req-...", "ok": true, "result": {} }
```

或 `ok:false` 加 `error: { code, message }`。错误消息可读、单行、尽量指出下一步；不把堆栈或完整大输出返回给模型。

### 4.2 操作

| `op` | `payload` 关键内容 | `result` 关键内容 |
|---|---|---|
| `health` | 无 | daemon 版本、协议版本、支持的 schema 基线、数据根目录 |
| `hook.pre` | tool 名称/输入、cwd | `decision: "allow" \| "deny"`、可选 `reason` |
| `hook.post` | tool 名称/输入、输出、`isError` 等 | `decision: "allow" \| "replace"`、替换文本（如适用）、可选 `meta` |
| `session.start` | 原因（startup/new/resume/compact 等） | 可选的启动提示（例如 `ctx_resume` 可用提示） |
| `session.prompt` | 用户 prompt 文本等 | 可选的召回提示/上下文 |
| `session.compact` | 压缩原因/轮次等 | 可选的压缩后状态块 |
| `session.state` | session 标识 | 状态块（同压缩恢复的规则） |
| `session.end` | 原因可选 | 确认 |
| `tool.call` | `name`、`arguments` | 工具结果（文本/错误） |
| `mcp` | 一条 MCP JSON-RPC 消息 | 一条 MCP JSON-RPC 响应（stdio 桥使用） |

- `hook.pre`/`hook.post` 只返回规范决策；宿主 JSON 输出格式由入口映射，核心不关心宿主字段。
- `hook.post` 的“replace”只在完整内容已成功写入同一个项目数据库后返回；写入失败必须变成 allow。
- `session.*` 的注入时机由宿主入口决定（见 [HOSTS.md](HOSTS.md)）；引擎负责生成确定性的内容。
- `limits` 是可选阈值覆盖（仅允许已定义的有限字段）；未给出时使用 §5 默认值。

### 4.3 身份与规范化

- 所有非 `health` 请求必须带 `host`、`sessionId`、`projectRoot`、`cwd`；缺失/非法由入口处理或返回结构化错误。
- 身份只能来自宿主上下文/扩展 APIs/原生 hook payload；**不能从模型工具参数读取**。
- 路径在入口和 daemon 各规范化一次；`projectRoot` 必须是绝对路径；daemon 负责解析 projectKey/worktree。
- 同一 session 的所有事件必须使用相同的 sessionId；不同 session 不能互相召回（除非显式 project/worktree 范围）。

### 4.4 错误码（最小集合）

`BAD_REQUEST`、`UNSUPPORTED_VERSION`、`UNKNOWN_OP`、`UNKNOWN_TOOL`、`NO_PROJECT`、
`SCHEMA_UNSUPPORTED`、`DB_BUSY`、`DB_CORRUPT`、`TIMEOUT`、`INTERNAL`、`DAEMON_UNAVAILABLE`。

具体错误文本可以改，但错误分类、钩子侧的 fail-open 行为不能变。
- **hook 路径**：任何 RPC 错误/超时的对外结果都是 allow + 本地日志。
- **工具路径**：返回可读的工具错误，不假装成功。

## 5. 默认值（单一来源）

实现时放在统一的 constants/types 模块，其他模块只引用名字，不重复字面量。
这些数字以上游 v2 的行为为起点；调整必须同步更新本表和测试。

| 常量 | 默认值 | 含义 |
|---|---:|---|
| `SCHEMA_BASELINE` | `12` | 支持/写入的上游 `PRAGMA user_version` |
| `OUTPUT_CAP` | `16384` | 单次工具输出/执行输出上限（字节） |
| `READ_DENY_BYTES` | `16384` | 无范围限制的整文件读取被拦下的阈值 |
| `REPLACE_TRIGGER_BYTES` | `4096` | post-tool 输出开始索引/替换的阈值 |
| `REPLACE_RETURN_BYTES` | `96` | 替换后返回片段的上限（行为基线，可按实际调优） |
| `STATE_BUDGET` | `2048` | 压缩/恢复状态块上限（字节） |
| `RESUME_CAP` | `2048` | `ctx_resume` 不带 seq 时的状态块上限 |
| `DB_TIMEOUT_MS` | `5000` | SQLite busy timeout |
| `MAX_CHUNK_BYTES` | `4096` | 单 chunk 上限 |
| `SEARCH_REPLY_HITS` | `5` | 单次检索返回命中数上限 |
| `EXEC_TIMEOUT_MS` | `600000` | 执行工具默认/最大超时 |
| `EXEC_CAPTURE_CAP` | `16777216` | 执行工具单次 stdout+stderr 采集上限（字节，超出明确截断） |
| `DEFAULT_SCOPE` | `worktree` | `ctx_search` 默认范围 |
| `DAEMON_IDLE_MS` | `1800000` | daemon 空闲退出时间（30 分钟，可配置） |

其它阈值/权重（分块、状态评分、RRF k 等）继续集中管理；不得散落在宿主入口里。

## 6. 版本与兼容规则

- **RPC 协议 v1**：字段名称/含义变化才升版本；新增可选字段和操作向下兼容。
- **工具契约**：工具名不变；已存在的输入字段不改语义；新增字段必须可选。
- **数据 schema**：独立于 RPC 版本，以上游 `user_version` 为准；两者不要混为一个版本号。
- **宿主插件**：宿主插件与引擎二进制通过 RPC v1 通信；宿主升级不应让旧引擎静默误解析。
- **失败默认**：hooks 放行；工具报错；数据未知版本拒绝写。不要用“猜一个默认”掩盖兼容问题。

## 7. 运行配置的边界

- 默认数据目录、端点、锁文件等由实现统一定义；`CONTEXT_MODE_DATA_DIR` 与上游同义，
  既用于兼容覆盖也用于测试/隔离。
- 不在宿主入口里硬编码阈值；需要配置时通过 RPC 的 `limits` 传递允许的字段。
- 不实现云配置、远程配置拉取、环境变量散落各处解析。
