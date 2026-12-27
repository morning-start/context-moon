# morning-start/context-moon

用 MoonBit 原生重写 Context Mode，做成可直接替换它的本地上下文减负引擎：
**每用户一个共享实例**，同时支持 **`context-moon` 与 `context-mode`** 两个调用名，
沿用 `~/.context-mode` 数据、工具面与外部调用方式，并接入 Claude Code、Codex 与 DSH。

> **状态（2026-12-27）**：核心引擎、M1/M2、Claude/Codex/DSH 的 hooks 主链路已实现并通过本地 gate；DSH 伴生插件已在隔离的真实 DSH 沙盒中加载并暴露 9 个 `ctx_*` 工具（实现 `ctx_upgrade` 后），其中 6 个在沙盒内实际调用。M4 的 `ctx_execute`/`ctx_batch` 已实现并通过 `tests/m4-exec.ps1`，执行已隔离到短命 worker，daemon 在长执行期间仍可服务其他请求。`setup` 已提供只读的 `--list`/`--dry-run`/`--json`/`--agents` 宿主探测（`tests/m5-setup.ps1`）；Claude Code 的 `--repair`/`--remove`（`tests/m5-setup-apply.ps1`）、Codex 的 `--repair`/`--remove` 与旧条目迁移（`tests/m5-codex-setup.ps1`）、DSH 按 `--profile` 的 `--repair`/`--remove` 与旧 `context-mode` package 迁移（`tests/m5-dsh-setup.ps1`）已实现。`upgrade` 从当前本地源刷新 Claude/Codex/DSH 宿主安装，`ctx_upgrade` 工具与 `setup --print` 已实现并通过 `tests/m5-upgrade.ps1`。Claude Code/Codex/DSH 的旧 context-mode 条目由专用 `migrate --agents ... [--yes]` 显式替换；`setup`/`upgrade` 不会自动迁移。Claude Code 已隔离验证 `--plugin-dir` 加载、本地 marketplace 安装/卸载及 MCP `Connected`；Codex 已隔离验证统一包的 plugin/marketplace/MCP 注册。仍未完成：DSH 外部 provider 迁移、跨平台打包发布、真实用户 profile 安装与完整模型回合；Linux 原生 IPC/daemon/执行路径已通过 `tests/linux` 与 GitHub Actions `Linux test` 验证，macOS 未实测。

> npm 发布：`context-moon@0.1.0`（Windows x64 预览）已发布，包含两个 CLI 入口和 Claude Code/Codex/DSH 宿主插件资源；GitHub Actions trusted publishing 已配置。详见 [`docs/NPM.md`](docs/NPM.md)。

## 性能对比

以下数据来自同一台机器、同一仓库、同一负载，比较本实现与官方 `context-mode@2.2.25`。

- 环境：Windows 11 LTSC、AMD Ryzen 7 7840HS、31.2 GB RAM、Node `v26.13.1`
- 官方：`npm install --prefix _build/bench-official context-mode@2.2.25`
- 结果日期：2026-12-26

### Hook：PostToolUse 大输出

负载为一次 189,201 字节的 Bash 输出；3 次预热，12 次采样；时间包含进程启动，官方每次调用启动一个 Node 进程，本实现连接常驻 daemon。

| 引擎 | p50 | p95 | 每次 hook 的内存 |
| --- | ---: | ---: | ---: |
| **context-moon** | **199.7 ms** | **232.1 ms** | **24.4 MB**（CLI 峰值 10.7 + 共享 daemon 13.7） |
| context-mode@2.2.25 | 293.0 ms | 308.6 ms | 59.4 MB（Node hook 进程峰值） |
| 改善 | **1.47× 更快** | 低约 25% | **低 59.0%（2.44× 更低）** |

结论：这个最常见的 hook 路径中，本实现每次少约 93 ms，内存约为官方的 41%。

### MCP 工具：持久进程内调用

内容为 46,889 字节；2 轮预热后做 8 轮完整 `index → search → resume → stats → doctor → purge` 循环。时间不含进程启动，内存为预热后的工作集（本实现包含 MCP 进程 + 共享 daemon，官方为其 MCP server）。

| 操作 | context-moon p50 / p95 | 官方 p50 / p95 | 对比 |
| --- | ---: | ---: | --- |
| `ctx_index` | 34.9 / 47.2 ms | 32.4 / 37.2 ms | 官方快 1.08×（差约 2.5 ms） |
| `ctx_search` | 5.0 / 6.3 ms | 12.9 / 15.2 ms | **本实现快 2.59×** |
| `ctx_resume` | 2.3 / 2.9 ms | 7.2 / 8.6 ms | **本实现快 3.07×** |
| `ctx_stats` | 6.1 / 7.0 ms | 6.2 / 8.7 ms | 基本持平（1.02×） |
| `ctx_doctor` | 24.8 / 31.7 ms | 1321.1 / 1370.2 ms | 本实现快 53×（口径不同，见下） |
| `ctx_purge` | 53.1 / 70.0 ms | 20.3 / 33.1 ms | 官方快 2.61× |

MCP 常驻内存：**context-moon 27.2–28.5 MB**，官方 **62.5 MB**，约低 **55%**。

口径说明：`ctx_doctor` 不是完全同口径——官方还会检查宿主安装、配置、hooks 等；本实现当前主要检查数据库。`ctx_index` 已改为复用 prepared statement 和 `sqlite3_last_insert_rowid`，从 41.3 ms 降到 34.9 ms，与官方差距缩到约 2.5 ms；`ctx_purge` 仍慢，主要成本是每次 purge 都做三个 FTS5 `integrity-check`。这两项没有被包装成“全面领先”。

### 复现

```powershell
npm install --prefix _build/bench-official context-mode@2.2.25
powershell -NoProfile -ExecutionPolicy Bypass -File bench\compare-hooks.ps1
node bench\compare-mcp.mjs
```

脚本：[bench/compare-hooks.ps1](bench/compare-hooks.ps1)、[bench/compare-mcp.mjs](bench/compare-mcp.mjs)。

## 主要目标

- 把大工具结果、长文件挡在上下文窗口外：完整内容落共享 SQLite 索引，模型只拿短片段/检索入口。
- 用原生二进制 + 共享 daemon 取代每会话一套 Node/MCP 引擎；会话状态放在数据库里，不随会话复制。
- **完整替代**：外部调用方式和数据沿用上游——两个可执行名、`context-mode` MCP server 名、
  `ctx_*` 工具、上游 CLI 调用形态、宿主插件身份。当前已实现 9 个工具，目标工具面见
  [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md)。
- **同一份数据**：读写 `~/.context-mode/projects/<projectKey>/context.db`（schema 基线 v12，
  支持 `CONTEXT_MODE_DATA_DIR`），方便用户在两个引擎之间切换。
- 宿主按原生机制接入，不做通用适配器框架：
  Claude Code / Codex 用原生 hooks + MCP 薄桥；DSH 伴生插件在本仓库 `hosts/dsh/`，独立于 `dsh-context-enhance`。

## 文档

实现前先读 [`docs/README.md`](docs/README.md)；重点：

- [目标与边界](docs/GOALS.md)
- [替代 Context Mode 的兼容范围](docs/COMPATIBILITY.md)
- [总体架构](docs/ARCHITECTURE.md)
- [数据与存储兼容](docs/STORAGE.md)
- [对外契约](docs/CONTRACTS.md)
- [宿主接入](docs/HOSTS.md)
- [npm 发布与 trusted publishing](docs/NPM.md)
- [实施与验收](docs/IMPLEMENTATION.md)
- [M3 hooks 记录](docs/M3-HOOKS.md)（含真实 DSH 沙盒验证）
- [官方测试对照](docs/OFFICIAL-TESTS.md)（已复刻行为与未完成项）
- [参考资料](docs/REFERENCES.md)（含上游 Context Mode 仓库与许可证提醒）

## 参考项目

行为、数据和宿主格式的参考是上游 [mksglu/context-mode](https://github.com/mksglu/context-mode)。
本项目做原生、共享实例的独立实现；上游使用 ELv2，**不要直接复制其代码或文档文本**。
