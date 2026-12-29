# 官方测试对照（context-mode@2.2.25）

> 目的：回答“整体功能是否验证”，并记录从上游官方测试中复刻/发现的差异。上游实现是 Elastic-2.0；本仓库只借鉴测试用例的行为/字段约定，不复制其代码或测试文本。

## 1. 已检查的官方测试

上游 `mksglu/context-mode` 2.2.25 的测试规模远大于本仓库当前 gate：

| 官方测试文件（示例） | 测试数 | 覆盖 |
|---|---:|---|
| `prd10-hooks-runtime.test.mjs` | 224 | hook 事件、替换、失败、提示一次、toolerr、dispatch/编码 |
| `0008-enforcement.test.mjs` | 187 | shell 命令解析、输出上限、危险命令/输出策略 |
| `0019-host-config.test.mjs` | 103 | 宿主配置合并、BOM/CRLF、原子写、JSONC/TOML |
| `0020-adapters.test.mjs` | 216 | 11 个宿主的 decode/encode/eventMap/工具前缀 |
| `0020-gates-pi-copilot-claude.test.mjs` | 57 | Pi/Claude 安装闸门与插件校验 |
| `0020-hooks-all.test.mjs` | 32 | 各宿主 hooks 写入/信任/doctor |
| `0020-plugins.test.mjs`、`prd8-index-search.test.mjs` 等 | — | 插件打包、检索质量、生命周期、并发、doctor/upgrade、sandbox |

本仓库现有 gate 仅覆盖 M1/M2 核心、Claude/Codex/DSH 的 hook 形状与 DSH 沙盒主链路，不能称为“整体功能已验证”。

## 2. 已从官方行为复刻并修正

| 官方行为（2.2.25） | 本仓库处理 |
|---|---|
| Codex 0.156.1 使用 Claude hook 形状；Codex 无 replace 能力 | 已改 CLI `--agent codex` 输出 `hookSpecificOutput`；`PostToolUse` 只索引不替换（`tests/m3-hooks.ps1`） |
| `PostToolUseFailure` 写 `toolerr` 行（`ok=0`），小错误也要记录 | 已改 daemon：小错误写 `toolerr` 行；大错误索引但返回字节按未替换计入；`toolerr` 行填 `key`（稳定排序 JSON）、`path`、`exit_code`；`verify_m3_hooks.mjs` / replay gate 校验 |
| `SessionStart` 的 resume hint 每 session 只出现一次 | 已改 `session.start` 用 meta 标记只发一次；gate 复跑校验 |
| `PostToolUse` 的 `cmd`/`edit`/`index` Journal 分类、key/path | `Bash`/`PowerShell` 写 `cmd`（canonical command key），`Edit`/`Write` 写 `edit`（path），替换后的 clean 非 shell 调用写 `index`（body 为空）；replay gate 覆盖 |
| 大输出替换先按 intent 做 BM25 选片段 | 已用 `line_units` 的 BM25 选整行，选择部分预算 `replace_return_bytes=96`，保留 pointer footer；全文仍先完整索引 |
| 八个 `ctx_*` 工具在真实 DSH/MCP 路径的调用与 scope/purge | 真实 DSH 沙盒已实际调用 8 个工具（含 `ctx_execute`/`ctx_batch`）并验证 session 隔离、source purge 后 FTS 无残留；新增 `tests/m3-tools.ps1` 覆盖 CLI/MCP 工具桥、scope、resume、stats、doctor、purge |
| `ctx_execute` / `ctx_batch` 的输入、超时、输出截断与检索 | 新增 `tests/m4-exec.ps1` + `tests/fixtures/verify_m4_exec.mjs`：覆盖 shell/powershell/javascript、超时与进程树、环境清理、`file`、background、大输出索引与 source 检索、`events` journal、`ctx_search` 分页与 timeline、`ctx_index url` 明确报不支持；未复刻官方全部运行时探测与 URL 抓取 |
| setup/upgrade 兼容 | `tests/m5-setup.ps1`（探测/过滤/只读）、`tests/m5-setup-apply.ps1`（Claude repair/remove）、`tests/m5-codex-setup.ps1`、`tests/m5-dsh-setup.ps1`、`tests/m5-migrate.ps1`；新增 `tests/m5-upgrade.ps1` 覆盖 `setup --print`、`upgrade` 本地源安装/更新与 `ctx_upgrade` 工具（升级、卸载、确认删除数据）；尚未复刻官方配置合并细节；Pi 支持已移除 |
| 未知/未实现 agent id 必须 fail-open | 已改 `hook --agent <unknown>` 直接无输出；gate 校验 |
| 无关工具/小输出不输出 patch；失败事件不替换 | 现有 gate 与实现已覆盖（Codex/Claude/DSH） |
| 官方 Claude 2.1.283 / Codex 0.156.1 的真实 payload 字段形状 | 新增 `tests/m3-upstream-replay.ps1` + 自建 `tests/fixtures/official/**`；覆盖 allow/deny/replace/无 replace、SessionStart hint once、unknown agent、失败行 |

## 3. 尚未复刻/尚未修复的差异

- 官方 `events` 行还带 `key`/`path`、`edit` 行、`cost`/`decision` 行；本仓库现已补齐 `toolerr` 的 `key`/`path`/`exit_code`、`cmd` 的 canonical key、`edit` 的 path、`index` 行（body 为空）；`cost`/`decision` 行仍未实现。
- 官方大输出返回 BM25 选中的整块片段（`REPLACE_RETURN_BYTES` 等）；本仓库现已按 intent 从 `line_units` 选整行（选择部分预算 96B），但仍追加现有 pointer footer，与官方“48B chunk + handle line”形状不完全相同。
- 官方覆盖 11 个宿主、setup/doctor/upgrade、BOM/CRLF/原子写、执行工具沙盒、更多检索边界；本仓库实现三个宿主入口（Claude Code/Codex/DSH）中的部分能力，`ctx_execute`/`ctx_batch` 已实现基础版（见 M4-FINDINGS），`setup`/`migrate`/`upgrade`、`ctx_upgrade` 与 Claude Code/Codex/DSH 宿主安装已实现（见 M5-FINDINGS），DSH provider 迁移与打包发布尚未实现；Pi 支持已移除。
- 官方测试是白盒 TypeScript 测试，无法直接在本仓库运行；需要继续用黑盒 CLI/DSH/MCP fixture 复刻行为。

## 4. 建议的复刻批次

1. **Host payload replay**（本轮已完成）：新增 `tests/m3-upstream-replay.ps1`；用自建 fixture 复刻 Claude 2.1.283 / Codex 0.156.1 字段形状，覆盖 allow/deny/replace/无 replace、failure、hint-once、unknown-agent。
2. **Journal 语义**（本轮完成可复刻部分）：`toolerr` 的 `key`/`path`/`exit_code`、`cmd` canonical key、`edit` 行与 path、替换后 `index` 行均已完成；`cost`/`decision` 仍未实现（按 `docs/STORAGE.md:118-119` 不伪造）。
3. **工具面完整性**（本轮完成）：真实 DSH 沙盒实际调用 `ctx_index/search/resume/stats/purge/doctor` 并验证 scope、会话隔离和 purge 后无残留；`tests/m3-tools.ps1` 覆盖 CLI/MCP 工具桥与同样的 scope/purge 断言。
4. **宿主配置/安装**：manifest、timeout、matcher、BOM/CRLF、插件启用/禁用；必要时再复刻 setup/doctor。
5. **未实现功能先不“验证”**：DSH 会话生命周期等，等实现后再从官方测试取行为；`ctx_execute`/`ctx_batch` 的基础行为已由 `tests/m4-exec.ps1` 验证，`upgrade`/`ctx_upgrade` 已由 `tests/m5-upgrade.ps1` 覆盖，更多官方边界后续再补。
