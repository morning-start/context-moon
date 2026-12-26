# M3 宿主 hooks 第一段（Claude Code / Codex）

> 日期：2026-12-26。范围：写 Claude Code 与 Codex 的原生插件 hooks 配置与 CLI 事件适配；Pi 扩展与 DSH 插件不在本段。
> 参考上游 `mksglu/context-mode` 的插件目录/事件/响应形状（本机缓存 2.2.24 + 官方仓库）；只复用行为与格式约定，不复制其代码/文档。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `hosts/claude-code/.claude-plugin/plugin.json` | 插件名 `context-mode`；`mcpServers.context-mode` 调 `context-moon mcp --agent claude-code`；hooks 指向 `hooks/hooks.json` |
| `hosts/claude-code/hooks/hooks.json` | `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure` → `context-moon hook --agent claude-code`（timeout 5s），带 matcher |
| `hosts/codex/.codex-plugin/{plugin.json,hooks.json,mcp.json}` | 插件名 `context-mode`；hooks 的 `SessionStart/UserPromptSubmit/PreToolUse/PostToolUse` → `context-moon hook --agent codex`；MCP 为 `context-moon mcp --agent codex` |
| `cmd/context-moon/hook_adapter.mbt` | 统一宿主事件适配：字段别名（snake/camel）、事件归一化、Claude/Codex 输出形状、canonical RPC 调用 |
| `tests/m3-hooks.ps1` + fixtures | 校验两个 host 配置并逐事件实测 Claude/Codex 响应形状与 DB 副作用 |

## 2. 事件与响应映射

- `SessionStart` → RPC `session.start`（`source=compact/compaction` 时用 `session.state`）；输出上下文：
  Claude `hookSpecificOutput.hookEventName=SessionStart` + `additionalContext`；Codex 顶层 `additionalContext`。
- `UserPromptSubmit` → RPC `session.prompt`；记录 prompt 事件，无输出。
- `PreToolUse` → RPC `hook.pre`；仅 read 类无范围整读 >16KB 拒绝：
  Claude `hookSpecificOutput.permissionDecision=deny`；Codex 顶层 `permissionDecision`/`permissionDecisionReason`。
- `PostToolUse` → RPC `hook.post`；指针替换：Claude stdout 形状用 `hookSpecificOutput.updatedToolOutput`，字符串/数组用 `updatedToolOutput` 字符串；Codex 用 `modifiedResult: {resultType:"success", textResultForLlm: pointer}`。
- `PostToolUseFailure`（Claude 配置）→ RPC `hook.post(isError=true)`；入库但不输出替换。
- 任何 RPC 失败/daemon 不可用：hook 返回 exit 0 且不输出（fail-open）。

## 3. Gate

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-hooks.ps1   # M3_HOOKS_OK
moon check --target native   # exit 0
moon test  --target native   # 30/30
```

`tests/m3-hooks.ps1` 通过项：host manifests + hooks validate；Claude SessionStart context、UserPromptSubmit 静默记录、PreToolUse deny 形状、PostToolUse replace 形状、PostToolUseFailure 静默入库；Codex SessionStart 顶层 context、UserPromptSubmit 静默记录、PreToolUse 顶层 deny 形状、PostToolUse `modifiedResult` 形状；node:sqlite 验证 prompt 事件、`hook-session`/`codex-session`/`failure-session` 的 sources/events/FTS 与 integrity。

## 4. 限制 / 未验证

- 没有在真实 Claude Code / Codex 安装并加载本插件；只在 CLI 级别用与上游形状对齐的 fixtures 验证。Codex 各版本对 hooks 字段/feature 开关可能不同，需按实际安装版本复核。
- 插件配置假设 `context-moon` 在 PATH；尚未提供把原生二进制装进插件目录的打包/安装器（`setup` 属 M5）。
- Claude 非 stdout 的复杂工具结果（对象且无 stdout）只返回 `additionalContext`，不保证替换原结果（避免破坏宿主结果结构）；完整保留非文本块仍需按真实宿主协议补映射。
- `PostToolUseFailure` 只入库、不替换（安全默认）；`UserPromptSubmit` 不做召回提示（M2 范围）。
- Pi 扩展（`tool_call`/`tool_result`/`before_agent_start` 等，非 JSON hooks）与 DSH 插件（另一仓）尚未实现。
- 上游 `context-mode@2.2.25` 基线尚未重新拉取；本机参考为缓存 2.2.24 与官方仓库文档。

## 5. 下一步

Pi 原生 TypeScript 扩展（或先写 `hosts/pi` 的扩展骨架 + `pi` 事件到 RPC 的映射与 fixture）；真实 Claude Code/Codex 安装测试与真实 payload 录制；DSH 在 `dsh-context-enhance` 切到本机 RPC。
