# M3 宿主 hooks 第一段（Claude Code / Codex / Pi / DSH 伴生插件）

> 日期：2026-12-26。范围：Claude Code 与 Codex 的原生插件 hooks 配置 + CLI 事件适配；Pi 原生扩展（事件 + `ctx_*` 工具桥）；本仓库的 DSH 伴生插件（`hosts/dsh/`，独立于 `dsh-context-enhance`）。
> 参考上游 `mksglu/context-mode` 的插件目录/事件/响应形状（本机缓存 2.2.24 + 官方仓库）；只复用行为与格式约定，不复制其代码/文档。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `hosts/claude-code/.claude-plugin/plugin.json` | 插件名 `context-mode`；`mcpServers.context-mode` 调 `context-moon mcp --agent claude-code`；hooks 指向 `hooks/hooks.json` |
| `.claude-plugin/marketplace.json` | 根目录 Claude marketplace 清单：name `context-mode`，插件 source `./hosts/claude-code`，version `0.1.0` |
| `hosts/claude-code/hooks/hooks.json` | `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure` → `context-moon hook --agent claude-code`（timeout 5s），带 matcher |
| `hosts/codex/.codex-plugin/{plugin.json,hooks.json,mcp.json}` | 插件名 `context-mode`；hooks 的 `SessionStart/UserPromptSubmit/PreToolUse/PostToolUse` → `context-moon hook --agent codex`；MCP 为 `context-moon mcp --agent codex` |
| `hosts/pi/{package.json,index.js}` | Pi 原生 ESM 扩展：`before_agent_start`/`input`/`tool_call`/`tool_result`/`session_compact`/`session_shutdown` 接 RPC；`registerTool` 注册 `ctx_*` 并走 `tool` CLI 桥 |
| `hosts/dsh/{package.json,cordis.patch.yml,index.js,locale,icon.svg}` | DSH 伴生 bundle（`@context-moon/dsh-plugin`，行 id `context-moon`）：直接注册 9 个 `ctx_*` DSH 工具（含 `ctx_execute`/`ctx_batch`/`ctx_upgrade`）；`tools/pre-execute`/`tools/post-execute` → `context-moon hook --agent dsh`；与 enhance 无依赖 |
| `cmd/context-moon/hook_adapter.mbt` | 统一宿主事件适配：字段别名（snake/camel）、事件归一化、Claude/Codex/Pi/DSH 输出形状、`tool`/`tools` 桥、canonical RPC 调用 |
| `tests/m3-hooks.ps1` + fixtures | 校验 Claude/Codex host 配置并逐事件实测响应形状与 DB 副作用 |
| `tests/m3-pi.ps1` + fixtures | mock Pi harness 实测扩展事件、工具注册/调用与 DB/FTS 副作用 |
| `tests/m3-dsh.ps1` + fixtures | mock DSH context harness 实测 bundle 元数据、工具注册、pre/post hooks 与 DB/FTS 副作用 |
| `tests/m3-dsh-sandbox.ps1` + `tests/fixtures/dsh-sandbox-probe/` | 隔离 `DSH_HOME` + shipped `headless` profile 中真实启动 DSH，安装 bundle 后验证 9 个 `ctx_*` 工具可见、其中 6 个实际调用，以及 pre/post hooks、session 隔离与 purge |
| `tests/m3-claude-sandbox.ps1` | 隔离 `CLAUDE_CONFIG_DIR` + `--plugin-dir` 真实加载 Claude Code 插件；验证 manifest、5 hooks、1 MCP server、`plugin:context-mode:context-mode` 注册/连接与真实配置不变 |
| `tests/m5-claude-install-sandbox.ps1` | 隔离 `CLAUDE_CONFIG_DIR` 下验证 marketplace add → plugin install → list/details/mcp → uninstall → marketplace remove；MCP Connected，真实配置不变 |
| `tests/m3-upstream-replay.ps1` + `tests/fixtures/official/` | 官方 Claude 2.1.283 / Codex 0.156.1 字段形状的 host payload replay；覆盖 allow/deny/replace/无 replace、hint once、unknown agent、toolerr 元数据 |

## 2. 事件与响应映射

- `SessionStart` → RPC `session.start`（`source=compact/compaction` 时用 `session.state`）；输出上下文：
  Claude 与 Codex（2.2.25 基线）均用 `hookSpecificOutput.hookEventName=SessionStart` + `additionalContext`；Pi/DSH 桥用顶层 `additionalContext`。
- `UserPromptSubmit` → RPC `session.prompt`；记录 prompt 事件，无输出。
- `PreToolUse` → RPC `hook.pre`；仅 read 类无范围整读 >16KB 拒绝：
  Claude 与 Codex 用 `hookSpecificOutput.permissionDecision=deny`；Pi/DSH 桥用顶层 `permissionDecision`/`permissionDecisionReason`。
- `PostToolUse` → RPC `hook.post`；大输出先按工具 intent 从 `line_units` 做 BM25 选整行（选择部分预算 96B），再保留 pointer footer；Claude 用 `hookSpecificOutput.updatedToolOutput`（stdout 形状或字符串）；Codex 2.2.25 不声明 replace 能力，只索引、不输出替换；Pi/DSH 桥用 `{replace:true,text}`。
- `PostToolUseFailure`（Claude 配置）→ RPC `hook.post(isError=true)`；写 `toolerr` 行（`ok=0`），不输出替换；小错误也记录，不要求超过替换阈值。
- `PostToolUse` Journal 分类：`Bash`/`PowerShell` 写 `cmd` 行（key = tool + canonical command）；`Edit`/`Write` 写 `edit` 行（带 path，小编辑也记录）；被替换的 clean 非 shell 调用写 `index` 行（body 为空）；`cmd` 的 key 折叠引号外空白，`toolerr` 用稳定排序 JSON。
- `SessionStart` 的 `resume-hint` 每个 session 只输出一次；未知/未实现的 `--agent` 直接 fail-open（无输出）。
- `SessionEnd`（Pi `session_shutdown`）→ RPC `session.end`；无输出。
- Pi 扩展把 Pi 事件转成同一套 canonical payload，走 `context-moon hook --agent pi`；Pi 的 `PreToolUse`/`PostToolUse` 桥输出为顶层 `permissionDecision` 与 `{replace:true,text}`，由扩展翻译成 Pi 的 `{block,reason}` / `{content:[{type:"text",text}]}`。
- Pi `ctx_*` 工具：`context-moon tools --agent pi` 输出 MCP 工具 schema（`name`/`description`/`inputSchema`），扩展 `registerTool`；执行时 `context-moon tool --agent pi --name ... --session ... --cwd ...` → RPC `tool.call`。`ctx_*` 工具调用不进入 post hook，避免索引自身输出。
- DSH 伴生插件：直接按 DSH raw ToolDefinition 注册 9 个 `ctx_*` 工具（`ctx_execute`/`ctx_batch`/`ctx_index`/`ctx_search`/`ctx_resume`/`ctx_stats`/`ctx_doctor`/`ctx_upgrade`/`ctx_purge`）；工具执行走 `context-moon tool --agent dsh`。`tools/pre-execute` 先经 `context-moon hook --agent dsh` 判定，`deny` 转成 DSH `{kind:"deny",reason}`；`tools/post-execute` 调 `next()` 后，仅在 DSH 决策为 plain `accept` 且结果全是 text block 时用 `{kind:"accept",content:[...pointer]}` 替换；含非文本块只索引不替换。DSH 身份用 `exec.agent.id` + `workingDirectory.ensure(agent, signal)`。
- 任何 RPC 失败/daemon 不可用：hook 返回 exit 0 且不输出（fail-open）；Pi/DSH 扩展无 session 身份时不猜会话、不注册/调用工具，相关事件直接跳过。

## 3. Gate

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-hooks.ps1   # M3_HOOKS_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-pi.ps1       # M3_PI_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-dsh.ps1      # M3_DSH_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-dsh-sandbox.ps1 # M3_DSH_SANDBOX_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-claude-sandbox.ps1 # M3_CLAUDE_SANDBOX_OK（claude 不在 PATH 时 SKIP）
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-claude-install-sandbox.ps1 # M5_CLAUDE_INSTALL_OK（claude 不在 PATH 时 SKIP）
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-upstream-replay.ps1 # M3_UPSTREAM_REPLAY_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-tools.ps1 # M3_TOOLS_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1 # M3_NEXT_OK
moon check --target native   # exit 0
moon test  --target native   # 30/30
```

`tests/m3-hooks.ps1` 通过项：host manifests + hooks validate；Claude SessionStart context、UserPromptSubmit 静默记录、PreToolUse deny 形状、PostToolUse replace 形状、PostToolUseFailure 静默入库；Codex SessionStart 顶层 context、UserPromptSubmit 静默记录、PreToolUse 顶层 deny 形状、PostToolUse `modifiedResult` 形状；node:sqlite 验证 prompt 事件、`hook-session`/`codex-session`/`failure-session` 的 sources/events/FTS 与 integrity。

`tests/m3-pi.ps1` 通过项：package identity；SessionStart 注入 `ctx_resume` 上下文；`ctx_*` 注册；input 静默记录；`tool_call` 大文件整读 block；`tool_result` 指针替换 + 保留 `structuredContent`；`ctx_search` 经 tool bridge 执行；ctx 工具输出不重复索引；compact 后 `before_agent_start` 返回 patch；DB 验证 Pi prompt/source/FTS/integrity。

`tests/m3-dsh.ps1` 通过项：package manifest/patch/locale/icon（伴生插件无 enhance 依赖）；mock DSH context 注册 9 个工具与 pre/post hooks；pre 大文件整读 deny 与 allow 透传；post 文本大结果替换、非文本结果只索引不替换；`ctx_search` 经 tool bridge；ctx 工具输出不重复索引；cleanup；DB 验证 sources/events/FTS/integrity。

`tests/m3-dsh-sandbox.ps1` 是真实 DSH sandbox 验证：用隔离 `_build/dsh-sandbox-home` 和 shipped `headless` profile，不修改用户 profile；`dsh plugin add` 安装 `hosts/dsh` 与一个探针 bundle 后真实启动。通过项：composed `context-moon` row；`agent/pre-step` 时 DSH 能看到全部 9 个 `ctx_*` 工具；真实 DSH `read` 大文件被 pre hook 拒绝；真实 DSH ranged read 的 39,924B 输出被 post hook 替换；随后实际调用 `ctx_index`、`ctx_search`、`ctx_resume`、`ctx_stats`、`ctx_doctor`、`ctx_purge`：索引/检索、scope 会话隔离、doctor、source purge 后 FTS 无残留均通过。`ctx_execute`/`ctx_batch`/`ctx_upgrade` 在沙盒内仅验证可见，实际调用由 `tests/m4-exec.ps1`/`tests/m5-upgrade.ps1` 覆盖。headless 因沙箱无模型凭据在模型请求处 `MISSING_CREDENTIAL` 结束，不影响已完成的插件激活/工具/hook 验证。

`tests/m3-claude-sandbox.ps1` 是真实 Claude Code 的隔离加载验证：用临时 `CLAUDE_CONFIG_DIR` 和 `--plugin-dir hosts/claude-code`，从临时项目目录运行 `claude plugin validate --json`、`claude --plugin-dir <plugin> plugin details context-mode` 和 `claude --plugin-dir <plugin> mcp list`；通过项：manifest 校验成功且 5 hooks/1 MCP server/全部 hook 命令指向 `context-moon`；插件以 `context-mode@inline` 加载；MCP server 注册为 `plugin:context-mode:context-mode`；临时 `.claude.json` 中把临时项目标记为 trust，并把构建的 `context-moon` 放到临时 PATH 后 `mcp list` 显示 `Connected`；临时配置目录实际生成 `.claude.json`；`plugin-dir` 不写入已安装插件；真实 `~/.claude` 顶层、`settings.json` 与 `~/.claude.json` hash 不变。该 gate 需要 `claude` 在 PATH，缺失时输出 `M3_CLAUDE_SANDBOX_SKIP`（exit 0），不加入无 Claude 环境的 M3 总 gate。

`tests/m5-claude-install-sandbox.ps1` 是真实 Claude Code 的隔离安装/卸载验证：临时 `CLAUDE_CONFIG_DIR` 下 `plugin validate` 根 marketplace → `plugin marketplace add <repo>` → `plugin install context-mode@context-mode -y` → `plugin list --json`/`plugin details`/`mcp list` → `plugin uninstall` → `plugin marketplace remove`。通过项：根 marketplace 校验成功；安装记录为 `context-mode@context-mode`、enabled、版本 0.1.0、MCP command 为 `context-moon`；5 hooks/1 MCP server；临时项目 trust 且 `context-moon` 在临时 PATH 时 `mcp list` 为 `Connected`；卸载后插件列表无 `context-mode@*`，移除后市场列表为空；卸载留下的孤儿缓存仍在临时配置目录内；真实 `~/.claude`、`settings.json`、`~/.claude.json` hash 不变。`claude` 缺失时输出 `M5_CLAUDE_INSTALL_SKIP`（exit 0）。

## 4. 限制 / 未验证

- Claude Code 已在本机真实 2.1.358 的隔离配置下验证 `--plugin-dir` 加载和本地 marketplace 安装/卸载；未在真实用户 profile 安装，也未运行完整模型回合。Codex/Pi 仍主要靠 CLI/fixture 验证，Codex 各版本对 hooks 字段/feature 开关可能不同，需按实际安装版本复核。
- 插件配置假设 `context-moon` 在 PATH；尚未提供把原生二进制装进插件目录的打包/安装器（`setup` 属 M5）。
- Claude 非 stdout 的复杂工具结果（对象且无 stdout）只返回 `additionalContext`，不保证替换原结果（避免破坏宿主结果结构）；完整保留非文本块仍需按真实宿主协议补映射。
- `PostToolUseFailure` 只入库、不替换（安全默认）；`UserPromptSubmit` 不做召回提示（M2 范围）。
- Pi 扩展尚未在真实 Pi 安装加载；`tests/m3-pi.ps1` 是 mock Pi API + 真实 CLI/daemon 的 harness。Pi 扩展 API 版本差异、`registerTool` schema 细节和事件对象字段需在真实 Pi 复核。
- Pi 每次事件/工具调用都 spawn 原生 CLI；未做长连接/批处理优化（引擎无 Node 依赖的代价）。
- DSH 伴生插件已在隔离 `DSH_HOME` + `headless` profile 中真实加载：DSH 接受了 raw ToolDefinition、schema、pre/post hooks，9 个 `ctx_*` 工具均已注册可见，其中 6 个已实际调用（含 scope 隔离与 purge）；`ctx_execute`/`ctx_batch`/`ctx_upgrade` 的调用走 CLI 桥由 `tests/m4-exec.ps1`/`tests/m5-upgrade.ps1` 覆盖。仍未安装进当前用户 profile，也未做含模型凭据的完整模型回合；locale/icon 的真实管理页渲染未验证。
- DSH 伴生插件当前只覆盖工具面和 pre/post 工具 hooks；`SessionStart`/`UserPromptSubmit`/压缩生命周期未接。`dsh-context-enhance` 的 Provider 路线仍未实现/切换，与本伴生插件无关。
- 上游 `context-mode@2.2.25` 基线尚未重新拉取；本机参考为缓存 2.2.24 与官方仓库文档。

## 5. 下一步

真实 Claude Code marketplace 安装与完整模型回合、Codex/Pi 真实安装加载与真实 payload 录制（尤其 Codex feature 开关、Pi/DSH 扩展 API）；DSH 伴生插件由用户用 **Plugins → Add plugin** 安装后可做 live 验证；`dsh-context-enhance` 是另一条独立路线；`setup`/打包（M5）把原生二进制放到宿主可发现的路径。
