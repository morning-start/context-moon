# 实施与验收

> 状态（2026-12-27）：M0–M2 已完成，M3 主链路已实现并通过本地 gate，M4 执行工具已实现基础版，M5 进行中（setup/migrate/upgrade、ctx_upgrade、setup --print 与 Claude Code/Codex/DSH 宿主安装已实现；Pi 支持已移除；DSH provider 迁移未实现；Windows x64/Linux x64 二进制打包与安装脚本已实现）。Linux 原生 IPC/daemon/执行路径已通过 `tests/linux` 与 GitHub Actions `Linux test`；macOS 未实测。
> 本文件是给后续实现会话的工作地图；实现时可以调整顺序，但必须先改文档再改代码。

## 1. 开工前检查

1. 读 [README.md](README.md)、[GOALS.md](GOALS.md)、[COMPATIBILITY.md](COMPATIBILITY.md)、
   [ARCHITECTURE.md](ARCHITECTURE.md)、[STORAGE.md](STORAGE.md)、[CONTRACTS.md](CONTRACTS.md)、
   [HOSTS.md](HOSTS.md)。
2. 从 [REFERENCES.md](REFERENCES.md) 拉取/打开上游参考；**只参考行为与数据契约，不复制 ELv2 代码/文档**。
3. 确认 `moon` 工具链可构建 **native** 目标；当前模板 `preferred_target = "wasm"` 只是脚手架，v1 要改成 native。
4. 用一份上游样本库验证：能打开 `/tmp/.../context.db`、读取 `user_version=12`、执行 FTS 查询、
   写入一行后上游 reader 能读（详见 M0）。

## 2. 代码组织建议

按职责分包，避免把所有东西放一个文件；具体 MoonBit 包名/文件路径可在实现时定，但边界要保持：

```text
core/contracts      常量、错误码、协议类型、工具 schema（单一来源）
core/project        projectKey/worktree、路径规范化
core/store          SQLite 句柄、事务、schema 兼容、清理
core/index          分块、FTS 写入/查询、source/chunk/line_units 维护
core/journal        events、状态块、prompt 召回
core/tools          ctx_* 处理函数
core/exec           子进程执行、超时、进程树、环境（M4）
daemon/             生命周期、IPC 服务、路由、句柄池
cli/                hook / mcp 桥 / doctor / version
hosts/claude-code/  原生配置与最小入口
hosts/codex/        原生配置与最小入口
hosts/dsh/          DSH 伴生插件（bundle，独立于 enhance）
```

本仓库的 DSH 伴生插件在 `hosts/dsh/`；`dsh-context-enhance` 的 Provider 路线在另一仓，和它没有依赖关系。

## 3. 里程碑

### M0 — 技术底座验证

目标：证明 MoonBit 原生形态能承载这个产品的最小要素，不写完整产品。

- [x] native 构建可产出 `context-moon` 可执行文件（Windows 优先）。
      — `moon.mod` 为 `preferred_target = "native"`；`cmd/context-moon` 产出 `context-moon.exe`。
- [x] 确定双名分发方式：同一二进制按 `argv[0]` 分派，或发布两个入口（`context-moon` / `context-mode`）；
      验证两个名字启动到同一行为。
      — M0 采用同一二进制的文件副本 `context-mode.exe`；`cmd/context-moon/gate.ps1` 验证输出/退出码一致；安装别名留到 M5。
- [x] 选型并跑通**内嵌 SQLite + FTS5**（参考候选见 REFERENCES）；跑通建表到 schema v12、
      `user_version` 检查、WAL、busy timeout、并发读写。
      — vendored SQLite 3.49.1 + `SQLITE_ENABLE_FTS5`（`core/sqlite`、`core/store`）；`spike/sqlite_probe`、`spike/store_probe`、`spike/concurrent_probe`。
- [x] 读写一份上游生成的样本 `context.db`：读 `events/sources/chunks`；写入可验证的记录；
      如果上游 Node 版本可运行，验证上游能读我们的写入。
      — `tests/fixtures/upstream-v12/context.db`；`spike/schema_probe` + `tests/fixtures/verify_with_upstream.mjs`（`node:sqlite`）。
- [x] 跑通本机用户级 IPC（Windows 命名管道、Unix socket 至少一个）+ 单实例锁 + 并发连接。
      — `spike/ipc_probe/gate.ps1`（历史 spike，仅 Windows）；生产 `core/ipc` 的 Unix-domain socket/flock 路径由 `tests/linux` 验证（Windows 命名管道仍由既有 gate 验证）。
- [x] 记录 SQLite 绑定/打包方式的决定；如候选不满足 FTS5/本地构建，优先 vendored amalgamation。
      — 见 [M0-FINDINGS.md](M0-FINDINGS.md) §2.1（`moonbitstack/moonsqlite` 因 `core/simd` 缺失被否；community 包无 FTS5）。

验收：有可重复的 spike 代码/测试阅读记录（可留在实现分支或测试里）；不满足的项不进入 M1。

> M0 状态（2026-12-26）：**已完成**。证据、命令和未验证项见 [M0-FINDINGS.md](M0-FINDINGS.md)。

### M1 — 共享核心竖切

- [x] `core/project`：项目解析、projectKey、worktree；与上游一致。
      — `core/project`；本仓库 projectKey=5cda1540e92d2396，与 Node `realpathSync.native` 交叉核对。
- [ ] `core/store`：schema v12 打开/新建/版本守卫、事务、句柄池、初始化 `context-moon/run` 路径。
      — schema/事务/版本守卫/run 目录已做；**句柄池未实现**（daemon 每请求 open/close）；其余见 [M1-FINDINGS.md](M1-FINDINGS.md)。
- [x] daemon：自动启动、锁、端点、协议 v1（至少 `health`、`hook.post`、`tool.call`）；
      日志和版本握手；单实例测试。
      — 已实现 health/hook.post/tool.call/shutdown、单实例、日志、CLI 自动拉起；`health` 报告版本但尚未强制版本拒绝。
- [x] CLI/MCP 兼容入口：`context-mode`/`context-moon` 双名；bare-pipe → MCP stdio；
      `server|mcp --agent`、`hook --agent`、旧 `hook <platform> <event>`、`--version`、`help`；
      MCP 握手/`tools/list` 与薄 stdio 桥；上游风格参数的 fixture。
      — 双名/bare-pipe/`server|mcp --agent`/`hook --agent`/MCP 握手/工具桥已过 gate；旧 `hook <platform> <event>` 只接受参数、事件取自 stdin，未做逐事件映射。
- [x] `hook.post`：阈值判断 → 完整分块入库（先提交）→ 返回替换或 allow；自身工具不递归。
- [x] 工具：`ctx_index`、`ctx_search`、`ctx_resume(seq)`；索引/检索在共享表上工作，并保持 FTS 一致性。
      — `ctx_resume` 无 seq 仅为 M1 的最近事件摘要，不是 M2 状态块。
- [x] fail-open：daemon 不可用/超时/DB 写入失败时 post-hook 不改原结果；工具返回清晰错误。
      — 注入 daemon 不可用与项目库打不开两种路径；工具错误由 `spike/tools_probe` 覆盖。
- [x] 测试：大输出替换后能搜索/取回；写入的数据能被上游兼容 reader 读；项目目录/ schema 基线正确。
      — `tests/m1-gate.ps1` + `verify_m1_db.mjs` / `verify_index_probe.mjs`；`moon test` 30/30。

验收：至少一个真实宿主的 hook payload（可用录制 fixture）走通；
daemon 重启后索引仍在；两个会话不要互相污染 session 查询。

> M1 状态（2026-12-26）：**核心竖切已跑通**（`tests/m1-gate.ps1` → `M1_GATE_OK`）。未完成项：core/store 句柄池、daemon 并发 in-flight、空闲退出、强制版本握手、真实宿主 payload 复核、上游 2.2.25 fixture；详见 [M1-FINDINGS.md](M1-FINDINGS.md)。

### M2 — 会话连续性、策略与管理

- [x] `session.start/prompt/compact/end/state`：注册会话、journal、状态块；
      状态块有界、确定性、整行/指针化；与上游共享 `events` 契约。
      — 已做：start 写 meta hint、prompt 写 events、state/compact 返回 ≤2048 字节状态块；`ctx_resume` 无 seq 走状态块；见 [M2-FINDINGS.md](M2-FINDINGS.md)。
- [x] `hook.pre`：无限定整文件读取的大小判断与拒绝；有范围读取放行；错误/超时放行。
      在 `ctx_execute` 不可用时，拒绝文案只提供确实存在的替代方式（范围读取等），不要指向未实现工具。
      — 已做：>16KB 无范围 read deny、ranged/小文件 allow、失败放行、Claude PreToolUse fixture；文案不出现 `ctx_execute`。
- [x] `ctx_stats`、`ctx_purge`、`ctx_doctor`；只做显式清理/只读诊断；FTS、计数、owner 清理一致。
      — 已做 stats/purge/doctor（`core/admin`）；daemon 写上游兼容 owner `.pid` 标记，上游 `listLiveOwners` 语义由 `verify_owner_marker.mjs` 验证。
- [x] `doctor` CLI 的兼容入口（只读检查；常用 flags/退出码按上游对齐）；`setup` 命令放到 M5 完整对齐。
      — 已做 `doctor [--cwd]` 只读；flags/输出格式的完整上游对齐仍待复核。
- [x] daemon 空闲退出/自动拉起；SQLite 并发压力测试；上游 owner/cleanup 共存测试。
      — 已做空闲退出（watchdog/`CONTEXT_MOON_IDLE_MS`）、LRU 句柄池（上限 4）、owner `.pid` 标记、4 进程 × 154KB 并发压力（`tests/m2-stress.ps1`）。上游实际 cleanup 未调用（仅语义校验）；daemon 仍单连接顺序处理。
- [x] 更多错误分类（schema 不支持、DB 忙/损坏、版本不一致）与本地日志。
      — 已做：协议 `v` 非 1 返回 `UNSUPPORTED_VERSION`；损坏库工具错误可读且写 `request error` 日志；doctor 报不支持 schema/损坏文件；busy 分类未单独注入（压力测试未出现 busy）。

验收：多会话/多进程并发写 10 万级字节输出无损坏、无忙等；kill daemon 重启后状态块与索引仍正确；
`ctx_purge` 后 FTS 与其他表无残留不一致。

> M2 状态（2026-12-26）：**完成**。第一段见 [M2-FINDINGS.md](M2-FINDINGS.md)；硬化、idle 退出、句柄池、owner 标记与并发压力见 [M2-COMPLETION.md](M2-COMPLETION.md)。证据：`tests/m2-gate.ps1` → `M2_GATE_OK`；`tests/m2-completion.ps1` → `M2_COMPLETION_OK`；`tests/m2-stress.ps1` → `M2_STRESS_OK`。仍保留：daemon 单连接顺序处理、上游实际 cleanup 未调用、上游 2.2.25 fixture/真实宿主接入（M3）。

### M3 — 宿主接入

- [~] **DSH 伴生插件**（本仓库 `hosts/dsh/`）：独立 DSH bundle；工具面 + pre/post hooks；不依赖 enhance。
      — 部分完成：bundle/manifest/locale/icon + 9 个 `ctx_*` 工具（含 `ctx_execute`/`ctx_batch`/`ctx_upgrade`）+ pre/post hooks；`tests/m3-dsh.ps1` 的 mock DSH harness 与 `tests/m3-dsh-sandbox.ps1` 的隔离 DSH_HOME/headless 真加载均通过；沙盒里可见 9 个工具，实际调用 6 个（`ctx_execute`/`ctx_batch`/`ctx_upgrade` 由 `tests/m4-exec.ps1`/`tests/m5-upgrade.ps1` 覆盖）；未安装进当前用户 profile、未做含模型凭据的完整回合。
- [ ] **DSH Provider**（`dsh-context-enhance` 仓库，独立路线）：Provider/工具管线改为调本机 RPC；不再每会话 npx 上游 MCP；
      保持 Provider ID/MCP server 键/工具名 `context-mode`/`ctx_*` 不变；覆盖 pre/post、session、压缩提示；
      与 forge 的压缩/注入共存有测试或明确约束。
- [~] **Claude Code**：原生插件包 + hooks + MCP stdio 薄桥；录制真实 payload 做 fixture；端到端至少一条大输出与大文件路径。
      — 部分完成：`hosts/claude-code/`（plugin/hooks/MCP 配置）+ CLI 事件适配 + 形状 fixture；已在真实 Claude Code 2.1.358 的隔离 `CLAUDE_CONFIG_DIR` 下用 `--plugin-dir` 加载并验证 manifest/details/MCP 注册与 `Connected`（`tests/m3-claude-sandbox.ps1`），并通过根 `.claude-plugin/marketplace.json` 验证 marketplace 安装/卸载/移除及 MCP 连接（`tests/m5-claude-install-sandbox.ps1`）；未在真实用户 profile 安装、未跑完整模型回合，端到端待补。见 [M3-HOOKS.md](M3-HOOKS.md)。
- [~] **Codex**：原生插件/hooks/MCP；核实 hooks feature 开关与事件字段；fixture + 端到端。
      — 部分完成：`hosts/codex/`（plugin/hooks/MCP 配置）+ CLI 输出适配（`additionalContext`/顶层 `permissionDecision`/`modifiedResult`）+ fixture；未在真实 Codex 安装运行，feature 开关/字段仍需按安装版本核实。
- [ ] 所有入口的身份、超时、失败放行统一走 CONTRACTS；不在入口里写阈值/业务规则。
- [ ] 宿主插件身份对照：插件名、MCP 服务键、工具前缀、skills 名与上游同类安装对比并记录；
      工具前缀按真实安装验证。

验收：至少一个真实宿主完整端到端；三个宿主的入口形状与失败行为有记录；
共享 daemon 不因会话数增加而复制引擎。

### M4 — 执行工具与完整化

- [x] `ctx_execute`：语言/命令到子进程的映射、项目目录、输出上限、默认/最大超时、`file`/`intent` 等语义；
      杀整个进程树、清理危险环境变量（参考上游 `docs/algorithms.md` 的 sandbox 行为）。
      — 已实现基础版（`core/exec` + `core/tools`）；Windows 用 Job Object 杀进程树，清理 `NODE_OPTIONS` 等变量；`tests/m4-exec.ps1` 覆盖 shell/powershell/javascript、超时、环境、`file`、background 与大输出索引；Linux POSIX 路径由 `tests/linux/smoke.py` 覆盖（shell/python、超时杀进程组、background、大输出索引、worker 并发）；macOS 未实测。
- [x] `ctx_batch`：多命令 + 检索一次完成；索引与 `ctx_execute`/`ctx_search` 同源。
      — 已实现；小输出本地检索，大输出写入共享索引并返回查询结果/指针；`tests/m4-exec.ps1` 覆盖。
- [x] 更新 pre-tool 的拒绝提示，指向已实现的 `ctx_execute`；按上下游路径匹配（Bash/PowerShell 等）验证。
      — read 拒绝文案已更新并指向 `ctx_execute`（`m2-gate` 已更新断言）；黑盒核对上游 2.2.25 的 hook 不对 Bash/PowerShell shell 命令返回拦截，当前 pre-tool 只拒绝无范围整读。
- [~] 可选：URL 索引（schema 已暴露，调用明确报不支持）、更多语言运行时探测、平台适配。

验收：Windows/Linux（至少目标平台）上超时/取消能杀掉子进程树；输出上限与完整索引行为正确；
不因执行工具阻塞 daemon 的其他请求。

> M4 状态（2026-12-27）：**部分完成**。执行工具与 gate 已落地（`tests/m4-exec.ps1` → `M4_EXEC_OK`）；
> `ctx_execute`/`ctx_batch` 已交由短命 worker 执行，daemon 在长执行期间仍可快速服务其他请求（gate 已验证）。
> 未完成：macOS 路径未实测；Linux 已由 `tests/linux` 覆盖；URL 索引未做（当前明确报不支持）。pre-tool 已按上游 2.2.25 黑盒行为核对：只拒绝无范围整读，shell 命令不拦截。详见 [M4-FINDINGS.md](M4-FINDINGS.md)。

### M5 — 兼容收尾、硬化与发布

- [~] 运维/升级兼容：`setup`/`upgrade` CLI 的同名入口与常用 flags/退出码；`ctx_upgrade` 工具；
      安装器检测/替换旧 context-mode 宿主条目，处理与上游二进制的命名冲突，不静默覆盖。
— `setup --list`/`--dry-run`/`--json`/`--agents`、`--print` 与只读宿主探测已实现并通过 `tests/m5-setup.ps1`/`tests/m5-upgrade.ps1`；Claude Code 的 `--repair`/`--remove`（含幂等与失败回滚）已实现并通过 `tests/m5-setup-apply.ps1`；Claude Code 旧条目替换改为仅由显式 `migrate --agents claude-code [--yes]` 执行，并通过 `tests/m5-migrate.ps1`；Codex 的 `--repair`/`--remove` 与旧条目迁移已实现并通过 `tests/m5-codex-setup.ps1`（统一包 `hosts/claude-code/.codex-plugin`）；DSH 的 `--repair`/`--remove`（必须 `--profile`）与旧 `context-mode` package 迁移已实现并通过 `tests/m5-dsh-setup.ps1`；`setup` 发现旧条目会拒绝并提示先迁移。`upgrade` 从本地源刷新 Claude/Codex/DSH 安装，`ctx_upgrade` 兼容工具也已实现并通过 `tests/m5-upgrade.ps1`。Pi 支持已移除；DSH 外部 provider 迁移尚未实现；Windows x64/Linux x64 二进制包、安装脚本和 GitHub Release 工作流已实现；npm `context-moon@0.1.0` 已停止更新，仅保留历史。见 [M5-FINDINGS.md](M5-FINDINGS.md) 和 [BINARY.md](BINARY.md)。
 - [~] 发布物同时提供 `context-moon` 与 `context-mode` 两个入口；`context-mode` 兼容名通过 bare-pipe、
`server`/`hook` 的上游调用样例验收。二进制包包含两个入口；Windows x64/Linux x64 已打包；macOS 未做。
- [x] 发布/分发策略：native 二进制包为主，不依赖 npm；npm `0.1.0` 只保留历史；
不假装能拦截第三方写死的 `npx context-mode`。
- [ ] 性能数据：hook p95、daemon idle/多会话内存、大输出索引耗时；记录在仓库。
 - [~] 打包/校验/安装文档；版本与 schema 兼容声明；许可证/参考署名说明。Windows x64/Linux x64 二进制安装说明见 [BINARY.md](BINARY.md)；历史 npm 发布见 [NPM.md](NPM.md)。
- [ ] 回归套件全绿；更新文档中的状态和已知限制；清理实验代码。

## 4. 测试与验收矩阵

| 类别 | 必须覆盖 |
|---|---|
| 单元 | projectKey、分块不丢字符、FTS 写入/删除一致性、状态块确定性、阈值边界 |
| 兼容 | 上游样本库打开；我们写入→上游 reader；上游写入→我们读取；schema 版本拒绝；project 目录一致 |
| 替代兼容 | 双名调用一致；bare-pipe/server/mcp/hook 的上游参数形状；`--agent`；MCP server 名与 9 个工具名/顺序；`CONTEXT_MODE_DATA_DIR`；宿主插件/工具前缀对照 |
| 集成 | temp 数据根启动 daemon；hook payload fixtures；工具 RPC/MCP；自动启动/重启 |
| 并发 | 多会话并行 post-hook + 检索 + purge；WAL/busy；无忙等、无锁死；与上游 owner 共存 |
| 故障 | daemon 不在、超时、DB busy/corrupt、只读/权限错误：hook 放行、工具报错、不丢原文 |
| 宿主契约 | Claude/Codex/DSH 录制 payload 的响应形状、超时单位、身份字段、工具前缀 |
| 安全 | 数据/端点权限；日志不含秘密/全文；不监听外网；子进程环境清理；进程树终止 |

测试原则：

- 兼容性测试要有一份**上游生成的 `context.db` fixture**；不要只测自己建的表。
- hooks 的失败注入是必需的，不是可选；每个失败路径都要断言 allow 且原结果不变。
- 端到端测试不能依赖模型调用；用宿主 payload/SDK 模拟或录制 fixtures。
- 先写数据不变量测试（完整入库后再替换、清除无残留），再优化性能。

## 5. 工程化检查表

实现完成前逐项确认：

- [ ] 常量/默认值/工具名/协议版本只有一个定义来源；宿主入口不重复。
- [ ] 双名分发与上游 CLI 兼容入口没有复制业务逻辑；`context-mode` 能替代上游运行时调用方式。
- [ ] 工具处理的输入校验严格；未知字段拒绝；错误可读且可定位。
- [ ] 所有写操作在事务中；不留下半成品 FTS/source/chunk/event；不 silently drop 数据。
- [ ] hook 路径始终 fail-open；daemon/协议/超时错误有本地日志。
- [ ] schema/user_version 检查严格；不删除/覆盖不认识的 DB；不写私有表。
- [ ] 端点和数据目录权限仅当前用户；无外部网络调用（URL 索引除外，若实现）。
- [ ] Windows 路径/进程树/锁/句柄语义测试；跨平台不依赖 shell 拼接。
- [ ] MoonBit 代码遵循仓库工具约定（`moon fmt`、`moon info`、`moon test`）；
      交付前 `moon test` 通过、接口变化有 `.mbti` 检查。
- [ ] 参考项目许可证边界：没有复制上游 ELv2 代码/文档文本；文档只记录必要的行为/数据契约。
- [ ] 若改动本目录的边界/契约，同步更新相关文档和测试。

## 6. 实现前需要先验证/决定的事项

这些不是“待讨论到停工”，而是实现开始时先做小验证；括号内是默认方向：

1. **SQLite 绑定**：选 MoonBit 原生绑定还是 vendored amalgamation；必须支持 FTS5、事务、WAL、参数绑定。
   （先跑 `moonbitstack/moonsqlite`、`moonbit-community/sqlite3.mbt` 等候选；不行就 vendored 并走 C FFI。）
2. **构建目标**：`moon.mod` 改为 native；确认本机 Windows 工具链与打包路径。
3. **共享 schema 基线**：按 STORAGE 的 v12 开始；如果上游在实现期间升级 schema，先更新基线文档和 fixture。
4. **DSH 工具身份**：Claude/Codex 的 MCP 工具调用未必直接携带 session；实现时用真实宿主验证
   `_meta`/桥绑定/上下文来源，找不到就只允许 project 范围，禁止猜最近会话。
5. **上游 owner/cleanup 共存**：实现 M1/M2 时读参考的 `owners/cleanup` 行为，确定本 daemon 的兼容标记；
   在测试里断言活跃项目不会被任一方误清。
6. **MCP HTTP**：默认不做；用薄 stdio 桥和进程内客户端先跑起来。只有测到桥的内存/延迟不可接受，
   或宿主只能 HTTP 直连时，才在后续加入 daemon 本机 HTTP MCP（需要认证与并发会话身份）。
7. **执行工具**：先支持 shell/PowerShell（Windows 优先），其余语言按实际运行时探测；未支持的返回清晰错误。
8. **自动清理**：v1 只做显式 purge；若后续需要 TTL/容量清理，必须先和上游 cleanup 语义对齐。
9. **发行与 npm 名称**：已决定 native 二进制包 + PATH 别名，不依赖 npm；安装脚本负责 PATH 和两个入口，
   已发布的 npm `0.1.0` 只保留历史。外部项目写死的 `npx context-mode` 不在控制范围。
10. **上游其余宿主**：CLI 对未知/不支持的 `--agent`/platform 按 fail-open/兼容规则处理；
是否扩展 Gemini/Qwen/Copilot 等适配器由后续需求决定，不阻塞三个一等宿主。

## 7. 跨仓库边界提醒

- 本仓库的 DSH 伴生插件在 `hosts/dsh/`，独立于 enhance；本仓库不写 `~/.dsh` 下的宿主配置文件（除非宿主接入包自己的安装步骤明确负责）。
- 本仓库不写 forge 的 digest/claim/history，不 import forge SDK。
- `dsh-context-enhance` 的 Provider 适配器改动与测试在那一仓；本仓库只提供稳定的 RPC 契约/引擎，伴生插件不依赖 enhance。
