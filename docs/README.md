# context-moon 文档

> **状态（2026-12-27）：M0–M2 已完成，M3 主链路与 DSH 沙盒验证通过，M4 执行工具已实现基础版并通过本地 gate。**
> `setup`/`migrate`/`upgrade`、`ctx_upgrade` 与 Claude Code/Codex/DSH 宿主安装已实现；二进制发布包（Windows x64 / Linux x64）和 GitHub Release 工作流已实现；Pi 支持已移除；Linux 原生 IPC/daemon/执行路径已通过 `tests/linux` 与 GitHub Actions `Linux test` 验证；macOS 未实测；DSH provider 迁移、daemon 对其他长操作的通用并发化仍未完成；
> **MoonBit 迁移（2026-12-28；2027-01-01 更新）**：项目解析、工具文件读取、CLI stdio/文件操作、daemon 文件操作、IPC key/端点命名与错误码、exec 路径解析/临时脚本/输出归一化、IPC 目录创建与 POSIX 参数解析、IPC 行分帧与 blob 编解码、C surface 门禁已迁到 MoonBit；生产自维护 C 从约 4,390 行降到约 2,668 行（不含 vendored SQLite 与 `spike` 探针）。详见 [MOONBIT-MIGRATION.md](MOONBIT-MIGRATION.md)。
> 进度与未完成项以 [IMPLEMENTATION.md](IMPLEMENTATION.md) 和 [M4-FINDINGS.md](M4-FINDINGS.md) 为准。

## 一句话目标

用 **MoonBit 原生实现**做 Context Mode 的**完整替代（drop-in replacement）**：
**每个用户共享一个实例**，同时支持 **`context-moon` 与 `context-mode`** 两种调用名；
沿用 Context Mode 的外部设计（数据目录、`context.db`/schema、工具名、MCP server 名、CLI 约定），
让 Claude Code、Codex、DSH 按各自原生方式接入，不再需要每会话一套 Node 运行时和 MCP 服务。

## 文档地图与阅读顺序

| 顺序 | 文件 | 内容 |
|---|---|---|
| 1 | [REFERENCES.md](REFERENCES.md) | 真实参考项目、上游关键文档/代码入口、MoonBit 依赖资料、许可证提醒 |
| 2 | [GOALS.md](GOALS.md) | 主要目标、成功标准、非目标、简单与工程化的边界 |
| 3 | [COMPATIBILITY.md](COMPATIBILITY.md) | 完整替代 Context Mode 的兼容面：两个调用名、CLI、MCP/工具、插件身份、兼容边界 |
| 4 | [ARCHITECTURE.md](ARCHITECTURE.md) | 总体架构、共享 daemon、请求流、并发/故障/安全、原生形态 |
| 5 | [STORAGE.md](STORAGE.md) | `~/.context-mode` 数据兼容、SQLite schema 基线、索引/检索、journal、清理 |
| 6 | [CONTRACTS.md](CONTRACTS.md) | 工具面、CLI、本机 RPC、身份、阈值常量、失败与版本约定 |
| 7 | [HOSTS.md](HOSTS.md) | Claude Code / Codex / DSH 的接入方式与各自边界 |
| 8 | [IMPLEMENTATION.md](IMPLEMENTATION.md) | 里程碑、交付顺序、测试与验收、工程化检查表、实现前的验证项 |
| 9 | [M0-FINDINGS.md](M0-FINDINGS.md) | M0 技术底座验证结论：选型、实测命令/输出、未验证项 |
| 10 | [M1-FINDINGS.md](M1-FINDINGS.md) | M1 共享核心竖切结论：daemon/RPC、工具、MCP/hook 入口、限制与未验证项 |
| 11 | [M2-FINDINGS.md](M2-FINDINGS.md) | M2 第一段：session/状态块、hook.pre、stats/purge/doctor、限制与未验证项 |
| 12 | [M2-COMPLETION.md](M2-COMPLETION.md) | M2 完成：idle 退出、LRU 句柄池、owner 标记、版本拒绝、并发压力验收 |
| 13 | [M3-HOOKS.md](M3-HOOKS.md) | M3 第一段：Claude Code/Codex/DSH 伴生插件 hooks 与事件适配、限制与下一步 |
| 14 | [OFFICIAL-TESTS.md](OFFICIAL-TESTS.md) | 官方 2.2.25 测试对照：已复刻行为、已修复差异与尚未覆盖项 |
| 15 | [M4-FINDINGS.md](M4-FINDINGS.md) | M4 执行工具：已实现范围、验收证据、限制与未完成项 |
| 16 | [M5-FINDINGS.md](M5-FINDINGS.md) | M5 setup：只读探测、Claude Code/Codex/DSH apply/remove、Claude Code/Codex 显式迁移、证据与限制 |
| 17 | [LINUX-TEST.md](LINUX-TEST.md) | Linux 原生 POSIX 路径、Docker/CI 测试、已覆盖项与未验证项 |
| 18 | [MOONBIT-MIGRATION.md](MOONBIT-MIGRATION.md) | MoonBit 迁移批次、验证方式、当前 C 边界 |
| 19 | [BINARY.md](BINARY.md) | 二进制下载、安装、宿主接入、便携运行与卸载 |

只想快速找回约定时，先看本页「已定结论」和 [CONTRACTS.md](CONTRACTS.md)。

## 已定结论（实现时不要重新发明）

- **产品定位**：Context Mode 的直接替代，不是只能并排运行的新插件；外部调用面、数据面和宿主身份对齐，
  内部完全独立实现。兼容范围见 [COMPATIBILITY.md](COMPATIBILITY.md)。
- **两个名字**：`context-moon` 与 `context-mode` 指向同一实现、行为一致；MCP server 名、工具名、
  数据目录仍用 `context-mode` / `ctx_*` / `~/.context-mode`。
- **语言与形态**：引擎用 MoonBit 写成**原生可执行文件**；v1 不做 WASM 引擎，不依赖 Node 运行时。
- **共享实例**：每个操作系统用户一个 `context-moon` daemon；引擎内不保存会话私有状态，
  会话状态全部落在共享数据库中。宿主侧只留薄入口；必要时才保留一个极薄的 stdio MCP 桥。
- **同一份数据**：沿用 `~/.context-mode`，读写上游 Context Mode 的 `projects/<projectKey>/context.db`，
  使用与上游兼容的 schema（当前基线 v12）。不是另起一个数据库，也不改写上游数据格式。
- **外部设计沿用上游**：数据格式、环境变量（如 `CONTEXT_MODE_DATA_DIR`）、工具面（9 个 `ctx_*`）、
  MCP server 名、运行时 CLI 形态与宿主插件身份都按上游对齐；新增的内部实现细节不外泄成新的调用方式。
- **宿主**：Claude Code、Codex、DSH 都是一等支持；三者按各自宿主原生插件/hook 机制接线；
  DSH 伴生插件在本仓库 `hosts/dsh/`；`dsh-context-enhance` 是独立 Provider 路线。
  不建通用的「万能适配器框架」。
- **不抢别的层**：会话历史压缩、记忆提取/召回/注入属于 `dsh-context-forge`；
  本项目只做 Context Mode 自己的工具输出拦截、索引、检索、journal 和压缩后状态提示。
- **参考不是拷贝**：上游 Context Mode 是行为与数据兼容参考，许可证是 ELv2；
  本仓库是 Apache-2.0，实现要独立编写，不能直接复制上游代码或文档文本。
- **替代边界**：安装后的运行面/数据面/插件身份由我们接管；npm 包名 `context-mode` 的注册表归属、
  第三方硬编码的 `npx context-mode` 下载源、上游源码内部路径不由本项目控制，需要调用方改用我们的发布物
  或安装层别名（见 [COMPATIBILITY.md](COMPATIBILITY.md)）。

## 文档的权威性

1. 实现必须遵循本目录；文档与实现冲突时，先修文档（或记录决定），再改代码。
2. `docs/REFERENCES.md` 指向的上游仓库/资料只作参考；上游的变化不代表本项目自动跟进，
   数据兼容基线以 [STORAGE.md](STORAGE.md) 写明的版本为准。
3. 当前目录里的 `moon.mod`、模板文件是初始脚手架；它们的调整属于实现阶段，本阶段不改代码。
