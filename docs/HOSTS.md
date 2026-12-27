# 宿主接入

目标：四个宿主都用各自“原生”的方式接入，**入口薄、核心一份**。
不写通用 Host Adapter 框架，也不为了统一而改宿主官方插件格式。

## 1. 总表

| 宿主 | 接入形态 | 事件/拦截来源 | 工具暴露 | 代码归属 |
|---|---|---|---|---|
| **Claude Code** | 原生插件包：插件清单 + hooks 配置 + MCP 配置（+ 可选 skills） | 原生 hooks：`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse` 等；按当前宿主版本文档核实 | MCP stdio 薄桥（server 名 `context-mode`） | 本仓库宿主接入包 `hosts/claude-code/` |
| **Codex** | 原生插件包：插件清单 + hooks + MCP 配置（+ 可选 skills） | Codex hooks（注意：部分版本要求开启 hooks feature） | MCP stdio 薄桥 | 本仓库 `hosts/codex/`；安装时使用统一包 `hosts/claude-code/.codex-plugin/` |
| **Pi** | 原生扩展（TypeScript）+ 可选内置 MCP | 扩展事件：`tool_call`、`tool_result`、`session_start`、压缩/输入等（以 Pi 当前扩展 API 为准） | 优先直接 `registerTool()` → RPC；备选内置 MCP 桥 | 本仓库 `hosts/pi/`（扩展是宿主自己的运行时，不是引擎依赖） |
| **DSH** | 两条独立路线：本仓库 `hosts/dsh/` 的 context-moon 伴生插件；以及 `dsh-context-enhance` 的 Provider 集成 | DSH 工具管线（pre/post） | 伴生插件：DSH host tools `ctx_*`；enhance：现有 Provider 工具面 | **本仓库 `hosts/dsh/`**（伴生插件）；`dsh-context-enhance` 仓库（独立路线） |

共同点：

- 宿主入口只做：解析宿主 payload → canonical RPC → 把结果转成宿主格式；核心不解析宿主 JSON。
- 业务逻辑（阈值、索引、替换、journal、检索）只在共享 daemon/引擎里实现一次。
- 所有工具名保持 `ctx_*`；MCP server 名为 `context-mode`。宿主实际显示的前缀（如 `mcp__...`）按宿主规则生成。
- **替代身份**：宿主插件名/服务键/skills 名尽量沿用上游 `context-mode`，让外部已有的工具名和配置引用落到
  本实现；安装方式是本项目的宿主包。完整兼容面见 [COMPATIBILITY.md](COMPATIBILITY.md)。

当前根 `.claude-plugin/marketplace.json` 的唯一插件 source 是 `hosts/claude-code/`；该目录同时包含
`.claude-plugin/` 与 `.codex-plugin/`，所以 Claude Code 与 Codex 的本地安装都从这个统一包获取。
`hosts/codex/` 保留独立的 Codex 宿主包供校验/测试，安装路径以统一包为准。

## 2. Canonical 事件与映射

宿主映射到这些语义操作（具体 wire 见 [CONTRACTS.md](CONTRACTS.md)）：

| Canonical | 用途 | 常见宿主来源 |
|---|---|---|
| `session.start` | 注册会话；启动提示（如 `ctx_resume` 可用） | Claude/Codex `SessionStart`；Pi `session_start`；DSH 会话开始 |
| `session.prompt` | 记入 journal；可按 prompt 召回 | Claude `UserPromptSubmit`；Pi 输入事件；DSH 用户消息/管线 |
| `hook.pre` | 大文件/危险整读拦截，返回 allow/deny | Claude/Codex `PreToolUse`；Pi `tool_call`；DSH `tools/pre-execute` |
| `hook.post` | 大结果索引与替换，返回 allow/replace | Claude/Codex `PostToolUse`（含失败事件按宿主能力处理）；Pi `tool_result`；DSH `tools/post-execute` |
| `session.compact` | 压缩事件 → 生成/标记恢复状态 | 宿主压缩事件或 DSH/forge 共享的压缩信号 |
| `session.state` | 取回有界状态块 | 宿主下一个注入点（如压缩后的 SessionStart/下一步） |
| `session.end` | 收尾 | 宿主结束事件（有则用，无则不做伪信号） |

### 身份来源

- **Claude Code**：hook payload 中的 session/cwd 等字段；项目根优先按上游规则处理（如 `CLAUDE_PROJECT_DIR` 与 payload cwd）。
- **Codex**：hook/插件上下文中的 session 与 cwd；项目根由入口解析为绝对路径。
- **Pi**：扩展上下文的 session/cwd；不要从工具参数里取身份。
- **DSH**：插件上下文里的 session/agent 与项目工作目录。
- 宿主没有提供可用 session 身份的 MCP 工具调用：入口使用宿主允许的会话绑定方式（MCP `_meta`、与会话绑定的桥、或插件上下文）。
  找不到时，工具可以按 project 范围工作，但 `scope:"session"` 必须明确失败；**禁止用“最近活跃会话”来猜**。

以上精确字段名、hook 返回 JSON 形状、超时单位、工具名前缀、版本特性开关，实现时需按对应宿主版本核实，
并固化为 fixtures；不要只凭本文档或旧参考版本硬编码。

## 3. 各宿主细节

### 3.1 Claude Code

- 交付形态：宿主原生插件目录（插件清单、hooks JSON、MCP 配置；skills 可选）。
  插件名与 MCP server 键沿用 `context-mode`；hook 命令指向 `context-moon hook --agent claude-code`
  （或 `context-mode hook --agent claude-code`），MCP 指向 `context-moon mcp`；skills 名字沿用上游。
- `PreToolUse` 的放行必须零副作用；拒绝语义按 Claude 的 hook 响应协议输出。
- 大结果替换要尊重 Claude hook 的输出字段；非文本块不由核心生成，入口按宿主格式保留/重建。
- 参考上游 `.claude-plugin/`、`src/adapters/claude-code.ts`、`docs/install/` 来核对原生格式。

### 3.2 Codex

- 交付形态：Codex 原生插件/配置（`.codex-plugin/` 等） + hooks + MCP；
  注意不同版本可能要求显式启用 hooks（参考上游 `docs/install/codex.md`）。
- 插件名/MCP server 键沿用 `context-mode`；工具前缀按真实安装验证。
- 入口优先使用规范化的 `hook` 调用；Codex 没有的事件不要伪造。
- 工具通过 MCP 薄桥暴露；若某些工具被宿主策略屏蔽，保持 `ctx_*` 名称一致并记录该差异。
- 参考上游 `.codex-plugin/`、`src/adapters/codex.ts`。

### 3.3 Pi

- 交付形态：Pi 原生扩展（TypeScript），在 Pi 进程内注册：
  - `tool_call`：拦截/修改工具调用（对应 pre；是否支持阻止/改参数按 Pi 当前 API）；
  - `tool_result`：修改结果（对应 post；保留非文本内容）；
  - `session_start` 等生命周期事件：注册会话、压缩恢复；
  - `registerTool()`：注册 `ctx_*` 工具，直接 RPC 到共享 daemon；如实现成本高，可退回 Pi 内置 MCP 挂薄桥。
- 扩展文件只做宿主 API ↔ RPC 的翻译；不要复制引擎逻辑。
- 扩展/包身份尽量沿用 `context-mode`；如果 Pi/npm 的发行渠道必须使用别的包名，至少保持扩展名、
  MCP 工具名和 `ctx_*` 工具名不变，并记录安装差异。
- 参考上游 `src/adapters/pi.ts`、`src/entries/pi.ts` 和 Pi 扩展文档；注意 Pi 内的工具调用也会经过常规工具管线。
- Pi 宿主本身用 JS/TS 不影响“引擎无 Node 链”：扩展由 Pi 加载，核心仍是原生二进制。

### 3.4 DSH

#### 3.4.1 本仓库的 context-moon 伴生插件（`hosts/dsh/`）

- 本仓库直接维护一个独立的 DSH 插件包（`@context-moon/dsh-plugin`，行 id `context-moon`），是 context-moon 自带的 DSH 伴生插件。它和 `dsh-context-enhance` 没有关联：不 import enhance、不读 enhance 配置、不注册 enhance 的 provider/pipeline/设置面，也不把本文件下面的 enhance 路线当作设计约束。
- 形态：DSH bundle（`package.json` + `cordis.patch.yml` + `index.js` + `locale/` + `icon.svg`），一个 bundle 行插入当前 profile。
- 已实现：直接注册 9 个 `ctx_*` 工具（`ctx_execute`/`ctx_batch`/`ctx_index`/`ctx_search`/`ctx_resume`/`ctx_stats`/`ctx_doctor`/`ctx_upgrade`/`ctx_purge`）；`tools/pre-execute` → `context-moon hook --agent dsh` 大文件整读拒绝；`tools/post-execute` → 大文本结果替换指针，非文本结果只索引不替换；工具执行和 hook 都走本机 `context-moon` CLI 桥。
- 身份：DSH `exec.agent.id` 作为 session；`workingDirectory.ensure(agent, signal)` 作为项目根/cwd；不猜会话，不读模型参数。
- 该伴生插件只覆盖工具面和 pre/post 工具 hooks；会话生命周期/用户 prompt 注入尚未接入。

#### 3.4.2 `dsh-context-enhance` 的 Provider 路线（另一仓，独立）

- **这条 Provider 路线不在本仓库实现**。`dsh-context-enhance` 负责provider/插件、DSH 工具管线、设置 UI；
  context-moon 提供本机 RPC 与数据格式。
- **Provider/插件身份保持 `context-mode`**：现有 DSH provider 的 ID、配置名、MCP server 键和
  `ctx_*` 工具名不变，只把内部实现从每会话 npx 上游 MCP 换成本机 RPC；这样外部引用不需要改。
- 接入目标：
  - `tools/pre-execute` → RPC `hook.pre`（大文件整读拒绝/允许）；
  - `tools/post-execute` → RPC `hook.post`（大结果索引替换，保留原结果中的非文本块与错误预览）；
  - DSH 会话生命周期/用户 prompt → `session.*`；
  - `ctx_*` 工具通过 DSH host tools/Provider 暴露，直接调 RPC 或共享同一 daemon；**不要每会话 `npx context-mode`**。
- 该仓库现有参考实现（本机路径见 [REFERENCES.md](REFERENCES.md)）：
  `builtin/pipelines/context-mode.js`、`context-mode-hooks.js` 和 `providers/context-mode/provider.json`。
  它现在通过 `npx context-mode@2.2.24 --agent claude-code` 起上游 MCP；本项目的目标是把它迁到共享 daemon。
- 身份：session/项目根来自 DSH 插件上下文；不读模型参数。
- 与 context-forge 的共存：
  - forge 可能通过 `surfaceOp replace` 压缩历史，不保证发 `compaction/end`；DSH 适配器要覆盖原生压缩与 forge 路径；
  - 不在 `agent/pre-step` 写 digest/claim/history；Context Mode 的状态提示仍是 Provider 行为；
  - 双方都可能在 pre-step 注入时，需要按 enhance 的预算/顺序约定协调，不能新增无条件注入。
- 当前 DSH provider 限制 `ctx_execute/ctx_batch` 在 DSH 文件沙箱之外运行；v1 核心执行器语义相同，若要在 DSH 侧委托沙箱，
  作为后续显式扩展处理（见 IMPLEMENTATION 的开放项），不要让入口偷偷绕过策略。
- 存储共享后，DSH 与上游使用同一项目库；切换引擎时无需迁移数据（schema 基线见 STORAGE）。

## 4. 交付边界

- 本仓库可以包含 Claude Code/Codex/Pi 的接入配置和最小入口源码；这些入口不包含工具实现。
- DSH 的插件/Provider/管线实现独立放在 `dsh-context-enhance`，通过 RPC 契约依赖本引擎；
  本仓库不在运行时依赖 enhance。
- 各宿主的安装/卸载/设置 UI 属于宿主接入包或 enhance，不在核心引擎里。
- 不把宿主的 token/凭据/会话历史写入共享 DB 或 RPC 明文日志。

## 5. 宿主能力不足时

- 某个宿主没有 hook/事件：只做它支持的接入，行为上少一个能力，不能伪造事件或修改宿主。
- 无法拿到某种身份/结果结构：返回明确的不可用错误或降级策略；不要“猜会话”。
- 一个宿主的新版本改变字段/事件名：先补 fixture/契约测试，再改入口；核心 RPC 和工具契约不允许被宿主差异带着走。
