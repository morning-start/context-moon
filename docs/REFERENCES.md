# 参考资料

## 1. 主参考项目：Context Mode

- 仓库：<https://github.com/mksglu/context-mode>
- 本次评审基线：commit [`db51100989884551ccb3e00546c9faea9ee7362e`](https://github.com/mksglu/context-mode/commit/db51100989884551ccb3e00546c9faea9ee7362e)
  （2026-12-26；package `context-mode@2.2.25`；schema `user_version = 12`）
- 克隆方式：

```sh
git clone https://github.com/mksglu/context-mode.git
git -C context-mode checkout db51100989884551ccb3e00546c9faea9ee7362e
```

### 先读什么

| 想了解 | 参考位置（基线 commit） |
|---|---|
| 产品行为、工具语义 | [`README.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/README.md)、[`docs/how-it-works.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/how-it-works.md)、[`docs/tools.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/tools.md) |
| 算法/阈值（分块、检索、压缩恢复、sandbox） | [`docs/algorithms.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/algorithms.md) |
| 架构总入口 | [`docs/architecture/README.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/README.md) |
| 数据 schema、存储、迁移 | [`docs/architecture/modules/02-store.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/02-store.md)、[`src/core/store/schema.ts`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/src/core/store/schema.ts)（**DDL 权威**） |
| 索引/检索 | [`modules/05-tools-index.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/05-tools-index.md)、`src/core/store/fts.ts`、`src/core/index/` |
| 拦截策略 | [`modules/08-enforcement.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/08-enforcement.md)、[ADR-0008](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/adr/0008-enforcement-rewrite-and-cap.md) |
| hooks / 协议入口 | [`modules/09-hooks.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/09-hooks.md)、`src/entries/hook.ts` |
| 会话 journal / 压缩恢复 / 统计 | [`modules/06-tools-session.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/06-tools-session.md)、[ADR-0009](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/adr/0009-compaction-and-memory.md) |
| 各宿主适配器 | [`modules/10-adapters.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/10-adapters.md)、`src/adapters/*.ts` |
| MCP server / 身份 | [`modules/11-server.md`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/modules/11-server.md)、`src/entries/server.ts` |
| 单库/项目键/清理/发布约束 | [ADR-0002](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/docs/architecture/adr/0002-single-db-git-distribution.md)、`src/core/project/`、`src/core/store/owners.ts`、`src/core/store/cleanup.ts` |
| 宿主安装格式参考 | [`docs/install/`](https://github.com/mksglu/context-mode/tree/db51100989884551ccb3e00546c9faea9ee7362e/docs/install)、`.claude-plugin/`、`.codex-plugin/` |
| 替代所需的 CLI/包名/参数形态 | [`plugins/claude-code/package.json`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/plugins/claude-code/package.json)（`bin.context-mode`）、[`src/entries/cli.ts`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/src/entries/cli.ts)、[`src/cli/args.ts`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/src/cli/args.ts)、[`src/cli/commands.ts`](https://github.com/mksglu/context-mode/blob/db51100989884551ccb3e00546c9faea9ee7362e/src/cli/commands.ts)、[`plugins/claude-code/hooks/`](https://github.com/mksglu/context-mode/tree/db51100989884551ccb3e00546c9faea9ee7362e/plugins/claude-code/hooks) |
| 共享 daemon 的需求背景 | [issue #1334: shared daemon mode](https://github.com/mksglu/context-mode/issues/1334) |

注意：

- 上游开发很快；当前 main 可能已经前进。**数据和行为基线以本文档写明的 commit 为准**；
  升级基线需要同步 [STORAGE.md](STORAGE.md) 和 fixture。
- 上游的 `docs/architecture/modules/*.md` 有时落后于源码（例如列名/默认值），
  写实现时以对应 commit 的源码为准，尤其是 `src/core/store/schema.ts`。
- 上游 npm 包名 `context-mode` 由上游发布；本项目能替代的是**安装后的命令/插件/数据/MCP 面**，
  不是接管 npm registry 的包名。外部项目如硬编码 `npx context-mode`，需要它自己切换来源或使用包别名；
  详见 [COMPATIBILITY.md](COMPATIBILITY.md)。

### 许可证提醒（必读）

上游 Context Mode 使用 **Elastic License 2.0（ELv2）**；本仓库是 **Apache-2.0**。
ELv2 不是可随便复制的 Apache/MIT 代码。请把它当作：

- ✅ 可以读行为说明、工具语义、SQLite 数据契约、协议/格式事实，用来做兼容的独立实现；
- ❌ 不要整段复制上游 `.ts` 源码、SQL 代码、文档文字或注释到本仓库；
- ❌ 不要把上游 `src/` 直接转换（转译）成 MoonBit 后当作自己实现。

如果某段实现确实需要适配上游公开的常量/表名/数据格式，记录下来源与理由；
保持实现结构、代码和文字独立。

## 2. DSH 的现有参考实现（本机）

本机已有 DSH 的上下文增强仓库（`dsh-context-enhance` 的 Provider 路线）。该路线在那一仓实现；本仓库另提供独立的 DSH 伴生插件 `hosts/dsh/`，不依赖它。以下仅作为 enhance 路线的参考：

- 路径（若存在）：`E:\Workplace\extension\dsh\dsh-context-lighten`（npm 名 `@morning-start/dsh-context-enhance`）
- 重点参考文件：
  - `providers/context-mode/provider.json`：当前通过 `npx context-mode@2.2.24 --agent claude-code` 起 MCP；
  - `builtin/pipelines/context-mode.js`：DSH pre/post 工具管线拦截；
  - `builtin/pipelines/context-mode-hooks.js`：向现有 MCP 调用 hook 协议的桥；
  - `builtin/machine/`、`builtin/tools/`：Provider 生命周期与工具集成方式。
- 这个实现展示了 DSH 侧需要哪些事件、阈值和压缩/注入提示；迁移目标是去掉每会话 npx MCP，
  改用共享 daemon 的本机 RPC（见 [HOSTS.md](HOSTS.md)）。
- 该路径是当前开发机参考，不是本项目的运行依赖；换机器后以 `dsh-context-enhance` 仓库为准。

## 3. Pi / 其他宿主格式参考

- Pi 扩展文档：[Pi Extensions](https://docs.earendil.com/pi/latest/extensions)、
  [coding-agent extensions.md](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md)。
  关注：`tool_call` 可阻止/修改调用、`tool_result` 可修改结果、`session_start`、`registerTool()`、
  内置 MCP 工具走常规工具管线。
- Claude Code / Codex 的原生插件与 hook 字段：以上游参考仓库的 `.claude-plugin/`、`.codex-plugin/`、
  `src/adapters/claude-code.ts`、`src/adapters/codex.ts`、`docs/install/` 为起点，
  并在实现时用当前宿主版本核验（尤其 Codex 的 hooks feature 开关和超时单位）。

## 4. MoonBit 生态资料

实现前先验证版本、原生目标与 FTS5 支持，不盲目加依赖：

- [MoonBit 文档](https://docs.moonbitlang.com)
- [moonbitlang/async](https://github.com/moonbitlang/async)：异步 IO、进程、HTTP 等（用于本机 RPC/子进程时评估）
- SQLite（native + FTS5 候选）：
  - [moonbitstack/moonsqlite](https://mooncakes.io/docs/moonbitstack/moonsqlite)（vendored amalgamation + WebAssembly 版本）
  - [moonbit-community/sqlite3.mbt](https://github.com/moonbit-community/sqlite3.mbt)
  - [mizchi/sqlite](https://mooncakes.io/docs/mizchi/sqlite)
- 选型硬门槛：**native 目标可用、支持 FTS5（porter + trigram + fts5vocab）、事务/WAL/参数绑定、
  Windows 构建可重复**。候选不满足时，用 SQLite amalgamation + C FFI，不要退回外部 `sqlite3` 命令行或自写索引库。

## 5. 参考使用顺序建议

1. 本仓库 `docs/`（目标、边界、契约）；
2. 上游 `docs/how-it-works.md` + `docs/tools.md`（用户可见行为）；
3. 上游 `docs/architecture/README.md` + `modules/02-store.md` + `src/core/store/schema.ts`（数据兼容）；
4. 上游 `docs/algorithms.md` + `modules/05/06/08/09/11`（实现细节和行为边界）；
5. 上游 `src/adapters/<host>.ts`（只在你实现对应宿主入口时细读）；
6. issue #1334（为什么共享实例重要）。
