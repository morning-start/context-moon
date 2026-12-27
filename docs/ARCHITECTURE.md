# 总体架构

## 1. 形态总览

```text
 Claude Code / Codex                    Pi (extension)              DSH plugin
 hooks(外部命令) + MCP stdio 桥         进程内事件 + IPC             (在 enhance 仓库)
          │                                   │                          │
          │ 薄入口                            │ 薄入口                    │ 薄入口
          └───────────────┬───────────────────┴──────────────────────────┘
                          │ 本机 RPC（命名管道 / Unix domain socket）
                          ▼
               context-moon daemon（每用户一个）
                 ├─ 协议入口 / daemon 生命周期
                 ├─ session 与身份路由
                 ├─ 外层上下文拦截与替换策略
                 ├─ 索引 / 检索 / journal 服务
                 └─ 项目库句柄池（SQLite WAL）
                          │
                          ▼
          ~/.context-mode/projects/<projectKey>/context.db
             （与上游 Context Mode 共用同一份数据）
```

原则：**共享的是引擎和数据，不是会话状态。** 宿主只负责把原生事件翻译成本机 RPC 请求，
再把规范化结果翻译回宿主格式。核心不出现某个宿主的 hook 字段解析。

## 2. 组件

### 2.1 原生引擎库（MoonBit）

引擎是无宿主的库，包含：

- 常量、错误、协议类型（单一来源）；
- 项目解析（projectKey/worktree）、SQLite store、FTS 写入/查询、分块；
- journal 与压缩后状态选择；
- 工具处理函数（`ctx_*`）；
- 子进程执行/超时/环境清理（M4 阶段）；
- 策略：前置拦截、后置替换、阈值与失败降级。

引擎不读宿主 hook 的 JSON，不发宿主格式的响应；这些由入口层完成。

### 2.2 共享 daemon

- **一个 OS 用户一个守护进程**。默认首启后常驻，空闲超过默认 30 分钟可退出（可配置），
  下次请求自动拉起；因此它是“共享实例”，不是“每会话进程”。
- 持有项目数据库句柄池、写队列和可重建缓存；**所有会话状态都来自数据库/journal**，
  进程重启不丢已提交的数据。
- 只监听本机用户级端点：
  - Unix：`~/.context-mode/context-moon/run/daemon.sock`，目录 0700、socket 属主可访问；
  - Windows：用户级命名管道（名称由用户名/用户标识派生，禁止跨用户共享）。
- 生命周期：自动启动、单实例锁、旧端点/锁清理、协议版本握手、优雅退出。
- 不向外网、局域网监听。v1 不提供常驻 MCP HTTP 端点。

### 2.3 入口层（薄）

| 入口 | 职责 | 位置 |
|---|---|---|
| `context-moon` / `context-mode hook --agent <id>` | 读宿主 stdin payload → 规范化 RPC → 输出宿主响应；任何内部错误放行；也接受上游旧 `hook <platform> <event>` | 本仓库 CLI |
| `context-moon` / `context-mode mcp`（或 `server`、bare-pipe） | MCP stdio 薄桥：把 MCP JSON-RPC 转发给 daemon；供 Claude Code/Codex 或 Pi 备选使用 | 本仓库 CLI |
| Pi 扩展 | 在 Pi 进程内注册工具/监听事件 → 直接 RPC；避免每会话起桥进程 | 本仓库的 Pi 接入包 |
| DSH 伴生插件 | DSH 工具管线/宿主工具 → `context-moon hook/tool` CLI 桥 → RPC；不启动每会话 MCP | 本仓库 `hosts/dsh/` |
| DSH Provider（enhance 路线） | DSH 工具管线/Provider 工具面 → 直接 RPC；不启动每会话 MCP | **`dsh-context-enhance` 仓库** |
| 原生插件配置 | Claude Code `/ Codex` 的 hooks/MCP 配置与 skills；只指向入口 | 本仓库接入包 |

入口层不实现业务规则；它只做宿主事件名、字段、响应格式的映射。
`context-mode` 兼容名、上游运行时 CLI 参数以及 MCP 工具名都在这一层分派；核心引擎不为双名或旧 CLI 复制逻辑。
兼容面的完整清单见 [COMPATIBILITY.md](COMPATIBILITY.md)。

### 2.4 共享数据层

- 使用上游 `context.db` 的同一份 SQLite 数据和 schema 基线（见 [STORAGE.md](STORAGE.md)）。
- 每个项目一个数据库；同一用户的所有会话共享 daemon 中的连接/写队列，不共享 session 行。
- 项目解析使用上游同一规则（git common dir；非 git 目录按自身/最近存在父目录），
  这样同一项目在切换引擎后命中同一个项目目录。
- 本机的 daemon 状态/日志放在 `~/.context-mode/context-moon/` 下，不污染上游的数据文件。

## 3. 请求流

### 3.1 Pre-tool（前置拦截）

1. 宿主入口把事件翻译成 canonical `hook.pre`，带上可信的宿主身份、session、projectRoot、cwd、工具名、输入。
2. daemon 解析项目/会话；引擎判断文件是否超阈值且是无限定的整文件读取等规则。
3. 返回 `allow` 或 `deny`（附可用替代方式）。
4. 宿主入口转成宿主响应。**任何错误/超时/daemon 不可用都返回 allow。**

### 3.2 Post-tool（结果外置）

1. 宿主入口提交原始结果（文本、是否错误、非文本内容标记）。非文本块的保留/重排由宿主入口处理。
2. 若文本在阈值内：返回 `allow`，不改动。
3. 若超阈值：
   - 先把完整内容分块、写入同一项目的 `context.db`（sources/chunks/相关 FTS 表/journal），
     并在一个事务中提交；
   - 成功后再返回 `replace`：短片段/检索指针 + 有用线索；
   - 任何写入/检索失败：返回 `allow`，保留原始输出并记日志。**绝不出现“全文没存上却替换掉”的情况。**
4. 自动索引自身工具（`ctx_*`）的输出不能再次触发替换，避免递归索引。

重要不变量：**完整内容不可丢失**；返回值只可以引用已经成功提交的索引。

### 3.3 工具调用

- 宿主通过 MCP 桥（Claude/Codex，或 Pi 的可选路径）或直接 RPC（Pi/DSH）调用 `ctx_*`。
- 所有工具共享同一套处理函数和契约；MCP 仅是一种传输/工具暴露方式。
- 工具调用失败返回结构化错误，不静默回退；每个工具响应的长度受统一常量约束。

### 3.4 会话事件与压缩恢复

- `session.start` / `session.prompt` / `session.compact` / `session.end` 由宿主入口按原生事件触发。
- prompt/工具/编辑/错误/索引等写入 journal；压缩后由引擎从 journal 选出有界的、整行/指针化的状态块。
- 不同宿主注入时机不同（Claude/Codex 的 SessionStart、Pi 的扩展事件、DSH 的 pre-step 等），
  由各自入口按 [HOSTS.md](HOSTS.md) 处理；引擎只负责产出确定性的状态内容。
- 与 context-forge 共存时，不能假设双方会发对方的信号；DSH 适配器需覆盖原生压缩和 forge surface replace 路径，
  且遵守本仓/forge 的单写者、预算边界（见 [HOSTS.md](HOSTS.md)）。

### 3.5 执行工具（M4 基础实现）

- `ctx_execute` / `ctx_batch` 由引擎在项目目录启动本机子进程，捕获 stdout，截取不超过统一上限的输出；
  超时杀整个进程树；清理危险的预加载环境变量；不经过 shell 拼接来规避转义问题。
- 它是用户代码执行器，不是真正的安全沙箱；默认限制、超时和错误文本必须说清楚。
- 共享 daemon 是执行器宿主；宿主若要委托自己的沙箱，需要后续显式扩展 RPC，v1 不做。
- 当前实现状态：Windows 已用 Job Object 杀进程树并清理由上游行为推导出的预加载环境变量；
  `ctx_execute`/`ctx_batch` 的 `tool.call` 由 daemon 交给短命 worker 进程执行并直接写回客户端管道，
  daemon 保持对其他连接的响应（见 M4-FINDINGS）。

## 4. 共享实例与并发模型

### 4.1 为什么是 daemon

- 一个引擎进程服务所有会话；会话数增加时，不复制数据库连接、FTS 缓存、运行时。
- hooks 是短命客户端；MCP stdio 桥是可选薄客户端；Pi/DSH 是进程内客户端。
- daemon 可以重启；因为 session 状态来自 SQLite/journal，不依赖进程内长期内存。
- v1 允许 Claude/Codex 因为 MCP 客户端限制保留每会话薄 stdio 桥；
  这不是第二个引擎，不持有索引。若实测桥的内存或延迟不可接受，再评估 daemon 自带 HTTP MCP；
  **v1 不把它作为必需项。**

### 4.2 并发与数据库

- SQLite 使用 WAL；`busy_timeout = 5000ms`；读并发，写按项目串行。
- 写事务用 `BEGIN IMMEDIATE` 并尽快提交；不允许在事务中等待慢执行/大输出处理。
- 引擎可以维护每项目一个有界写队列，避免 SQLite 忙等和 CPU 空转；同时必须保证跨进程（上游与我们的 daemon）
  的 WAL 兼容，不能只在本进程内加锁。
- 每个项目一个 DB 句柄，最多保留 N 个（LRU），空闲关闭；daemon 整体内存不随会话数增长。
- 写事务/索引/清理失败要显式回滚并释放句柄；不留下半条 source/chunk 记录。

### 4.3 生命周期与失败

- 入口发现 daemon 不可达时尝试自动启动；使用互斥锁确保只拉起一个。
- 锁/端点由旧进程遗留时：检测进程存活/握手失败 → 安全清理后重试；不能删活进程的端点。
- daemon 协议版本与客户端不一致：返回明确错误，由安装/升级处理；不猜测兼容。
- hooks 侧的 fail-open 是硬约定；工具侧的失败是显式错误。
- 日志只写本地，不把原文/大段内容打到控制台。

## 5. 身份与信任边界

- 每次请求都带 (host, session_id, project_root, cwd)；来源由宿主的原生 payload/扩展上下文/插件 API 给出。
- **tool 参数永远不是身份来源**；模型不能通过 `session_id` 之类的参数把请求导向别的会话。
- 宿主适配器负责解析并规范化路径；daemon 再做一次规范化和校验。
- 项目/会话隔离在 SQL 谓词中执行（同项目库内按 session/worktree 过滤）；跨项目不会互相查询。
- 本机 IPC 的访问控制由当前用户目录权限/命名管道 ACL 保证；不监听外网。

## 6. 原生形态与平台

- MoonBit 编译目标：**native**（不是当前模板默认的 `preferred_target = "wasm"`；实现启动时调整构建配置）。
- 数据库：内嵌 SQLite（通过 MoonBit 原生 FFI 绑定或 vendored amalgamation），必须启用 FTS5；
  不通过外部 `sqlite3` 命令行读写。具体选型放在实现阶段第一个验证项。
- 运行时需要的系统能力：本机 IPC、文件锁、进程启动与进程树终止、时间/随机数、路径规范化。
  这些由标准库/社区包 + 必要的平台 FFI 提供。
- 平台优先级：Windows 一等；Linux/macOS 保持可移植。Windows 的杀掉子进程树、命名管道、文件占用语义要专门测试。
- `ctx_execute` 会调用用户环境中的 shell/PowerShell/JS/Python 等运行时；这些是用户代码运行时，
  不是 context-moon 的运行时依赖，也不改变“引擎无 Node 链”。

## 7. 与相邻项目的边界

- **`dsh-context-enhance`**：拥有 DSH 的宿主插件、工具管线映射、设置页/Provider 生命周期；
  context-moon 只提供本机 RPC 契约和原生引擎。DSH 插件通过 RPC 使用共享实例，不 npx 起上游 MCP。
- **`dsh-context-forge`**：拥有会话历史压缩、记忆、召回注入；context-moon 不写这些数据、不做这些算法。
- 宿主接入包（Claude/Codex/Pi）属于本仓库的原生实验：只放配置和薄入口，不放业务规则。

## 8. 参照 DSH 现有适配器的落地映射

DSH 侧现有实现（`dsh-context-enhance`，本机目录 `dsh-context-lighten`）是这套架构的第一个参照物：
它已经把 Context Mode 的行为在 DSH 管线上跑通，只是底层靠 `npx` 起上游 MCP 和 hook。
逐点对照如下（参考文件：`builtin/pipelines/context-mode.js`、`context-mode-hooks.js`、
`providers/context-mode/provider.json`）：

| 现有 DSH 位置 | 现在做什么 | context-moon 对应 | 归属 |
|---|---|---|---|
| `preExecute` | 无 offset/limit 的整文件 `read` 超过 16KB 时 deny，并给出 `ctx_execute` 建议 | RPC `hook.pre`：引擎按同一策略判断并返回 allow/deny + 规范拒绝文案（含 `ctx_execute` 建议） | 判断归引擎；adapter 只做 DSH 响应格式转换和工具名前缀改写 |
| `postExecute` | 文本结果超过 4KB：先 `callTool('ctx_index')` 入库，再返回 replace（单文本块指针 + 保留非文本块；错误保留预览） | RPC `hook.post`：阈值判断、完整分块入库、事务提交、生成替换文本都在引擎一次完成；引擎返回 replace 文本与指标 | 判断、索引、替换文案归引擎；adapter 只拆分/重建内容块与错误预览块结构 |
| `READ_DENY_BYTES` / `REPLACE_TRIGGER_BYTES` / `ERROR_PREVIEW_CHARS` | 写死在 adapter 里 | 统一由引擎常量提供（`CONTRACTS.md` §5）；`limits` 只作可选覆盖 | 单一来源在引擎 |
| `runContextModeHook(...)`（每个事件 `spawn npx`） | `UserPromptSubmit` / `SessionStart` / compact 状态块都走它 | RPC `session.prompt` / `session.start` / `session.state` / `session.compact` | adapter 不再起进程；失败仍按 fail-open 处理 |
| `preStepMessages` 中的 `sessionStarted` / `compactionPending` | 存在 adapter 的会话状态里，控制注入时机 | 注入**时机**仍由 adapter（DSH `pre-step`）决定；状态块内容从引擎取，adapter 重启后能靠 `session.state` 重新拿到 | 会话数据归引擎/DB；adapter 只保留可重建的注入标记 |
| `callTool('ctx_index' / 'ctx_resume' ...)` | 经每会话上游 MCP server 转发 | RPC `tool.call`，工具名、参数、结果不变（`ctx_*` 共 9 个） | 实现在引擎 `core/tools` |
| `provider.json` 的 `mcp.args: ['--yes','context-mode@2.2.24','server','--agent','claude-code']` | 每个会话起一个上游 Node MCP 进程 | DSH host tools / Provider 工具面直接调 RPC；`server` 名、`ctx_*` 工具名、Provider id 保持 `context-mode` 不变 | 共享 daemon 唯一；不再每会话 npx |
| `rewriteToolPrefix` / `extractAdditionalContext` | 把上游 hook stdout 里的工具前缀改写为 DSH 的 `mcp__<server>__` 形式 | 引擎返回的规范文案统一使用 `ctx_*` 名称；前缀改写留在入口层 | 入口层职责 |

结论：DSH 侧 adapter 的**结构不变**（仍然是 preExecute / postExecute / onUserPrompt / onCompaction / preStepMessages 五个接入点），
只是把每个接入点的底层调用从“npx 上游 hook / 每会话 MCP”换成 daemon 的 RPC；
它现在掌握的阈值、替换文案、索引调用全部下沉到引擎，adapter 只剩内容块形状、注入时机和工具名前缀这三件宿主相关的事。

## 9. 第一个竖切：先让 DSH 的“大结果外置”跑在共享 daemon 上

先不做全套工具和全部宿主，用 DSH 现有行为做验收，跑通一条最小闭环：

1. **daemon 骨架**：`context-moon daemon` 前台可跑；native 构建；单实例锁、端点、版本握手、NDJSON 协议、空闲退出。
2. **数据最小面**：`core/project`（projectKey/worktree）+ `core/store`（schema v12 打开/新建、WAL、busy_timeout、写事务）
   + `core/index`（分块写 `sources` / `chunks` / `chunks_tri` / `line_units`，FTS5 检索）。
3. **最小 RPC**：`health`、`hook.post`（阈值 → 先提交入库 → 返回 replace）、`tool.call` 的 `ctx_index` / `ctx_search` / `ctx_resume(seq)`。
4. **CLI 薄入口**：`context-moon` / `context-mode` 双名；`server|mcp` 的 MCP stdio 桥；`hook --agent dsh`。
5. **DSH 接入切换**（`dsh-context-enhance` 的 Provider 路线在另一仓；本仓库另有独立伴生插件 `hosts/dsh/`，见 [HOSTS.md](HOSTS.md) §3.4.1）：`postExecute` → `hook.post`；`ctx_*` 工具 → `tool.call`；
   用现有的 DSH fixture/测试验证：超阈值结果被替换、`ctx_search` 能取回、非文本块保留、错误预览保留、
   daemon/DB 失败时原始结果原样放行、重启后索引仍在。

这条闭环通过后，再按 [IMPLEMENTATION.md](IMPLEMENTATION.md) 的 M2 补 `hook.pre` 与 `session.*`（DSH 的 preExecute、
prompt journal、压缩后状态块），M3 接 Claude/Codex/Pi，M4 补 `ctx_execute` / `ctx_batch`。
共享实例的正确性在这条闭环里就能先验证：多个 DSH 会话只连同一个 daemon，会话状态在 DB 里，进程重启不丢。
