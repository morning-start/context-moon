# morning-start/context-moon

用 MoonBit 原生重写 Context Mode，做成可直接替换它的本地上下文减负引擎：
**每用户一个共享实例**，同时支持 **`context-moon` 与 `context-mode`** 两个调用名，
沿用 `~/.context-mode` 数据、工具面与外部调用方式，并接入 Claude Code、Codex 与 DSH。

## 下载与使用

普通用户请从 [GitHub Releases](https://github.com/morning-start/context-moon/releases) 下载二进制包，不需要 npm：

- Windows x64：`context-moon-v<version>-windows-x64.zip`
- Linux x64：`context-moon-v<version>-linux-x64.tar.gz`（glibc 2.34+，在 Ubuntu 22.04 上构建）

Windows 解压后运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
context-moon --version
context-moon setup --list
```

Linux 解压后运行：

```bash
bash install.sh
exec "$SHELL" -l
context-moon --version
context-moon setup --list
```

然后按宿主接入：

```powershell
context-moon setup --repair --agents claude-code --yes
context-moon setup --repair --agents codex --yes
context-moon setup --repair --agents dsh --profile <profile> --yes
```

完整说明、便携运行和卸载见 [二进制安装](docs/BINARY.md)。当前发布包支持 Windows x64 和 Linux x64；macOS 未实测。安装 `context-moon` 本身不需要 Node.js 或 npm。

> **状态（2026-12-27）**：核心引擎、M1/M2、Claude/Codex/DSH 的 hooks 主链路已实现并通过本地 gate；DSH 伴生插件已在隔离的真实 DSH 沙盒中加载并暴露 9 个 `ctx_*` 工具（实现 `ctx_upgrade` 后），其中 6 个在沙盒内实际调用。M4 的 `ctx_execute`/`ctx_batch` 已实现并通过 `tests/m4-exec.ps1`，执行已隔离到短命 worker，daemon 在长执行期间仍可服务其他请求。`setup` 已提供只读的 `--list`/`--dry-run`/`--json`/`--agents` 宿主探测（`tests/m5-setup.ps1`）；Claude Code 的 `--repair`/`--remove`（`tests/m5-setup-apply.ps1`）、Codex 的 `--repair`/`--remove` 与旧条目迁移（`tests/m5-codex-setup.ps1`）、DSH 按 `--profile` 的 `--repair`/`--remove` 与旧 `context-mode` package 迁移（`tests/m5-dsh-setup.ps1`）已实现。`upgrade` 从当前本地源刷新 Claude/Codex/DSH 宿主安装，`ctx_upgrade` 工具与 `setup --print` 已实现并通过 `tests/m5-upgrade.ps1`。Claude Code/Codex/DSH 的旧 context-mode 条目由专用 `migrate --agents ... [--yes]` 显式替换；`setup`/`upgrade` 不会自动迁移。Claude Code 已隔离验证 `--plugin-dir` 加载、本地 marketplace 安装/卸载及 MCP `Connected`；Codex 已隔离验证统一包的 plugin/marketplace/MCP 注册。仍未完成：DSH 外部 provider 迁移、跨平台打包发布、真实用户 profile 安装与完整模型回合；Linux 原生 IPC/daemon/执行路径已通过 `tests/linux` 与 GitHub Actions `Linux test` 验证，macOS 未实测。

> 二进制发布：Windows x64 与 Linux x64 的构建、安装脚本和 GitHub Release 工作流已加入；npm 包 `context-moon@0.1.0` 仅作为历史/兼容渠道保留。详见 [`docs/BINARY.md`](docs/BINARY.md) 和 [`docs/NPM.md`](docs/NPM.md)。

## 性能对比

以下数据来自同一台机器、同一仓库、同一负载，比较本实现与官方 `context-mode@2.2.25`。
本轮（2026-12-28）在 MoonBit 迁移后的当前代码上重新采样。

- 环境：Windows 11 LTSC、AMD Ryzen 7 7840HS、31.2 GB RAM、Node `v26.13.1`
- 官方：`npm install --prefix _build/bench-official context-mode@2.2.25`
- 结果日期：2026-12-28

### Hook：PostToolUse 大输出

负载为一次 189,201 字节的 Bash 输出；3 次预热，12 次采样；时间包含进程启动，
官方每次调用启动一个 Node 进程，本实现连接常驻 daemon。

| 引擎 | p50 | p95 | 每次 hook 的内存 |
| --- | ---: | ---: | ---: |
| **context-moon** | **201.6 ms** | **231.9 ms** | **29.8 MB**（CLI 峰值 12.0 + 共享 daemon 17.8） |
| context-mode@2.2.25 | 277.4 ms | 290.6 ms | 43.9 MB（Node hook 进程峰值） |
| 改善 | **1.38× 更快** | **1.25× 更快** | **低 32%（1.47× 更低）** |

结论：这个最常见的 hook 路径中，本实现每次少约 76 ms，内存约为官方的 68%。

### MCP 工具：持久进程内调用

内容为 46,889 字节；2 轮预热后做 8 轮完整 `index → search → resume → stats → doctor → purge`
循环，重复 3 轮，表中取中位数。时间不含进程启动，内存为预热后的工作集（本实现包含
MCP 进程 + 共享 daemon，官方为其 MCP server）。

| 操作 | context-moon p50 / p95 | 官方 p50 / p95 | 对比 |
| --- | ---: | ---: | --- |
| `ctx_index` | 24.8 / 37.0 ms | 31.2 / 40.9 ms | **本实现 p50 快 1.26×，p95 快 1.11×** |
| `ctx_search` | 4.0 / 4.6 ms | 10.9 / 15.1 ms | **本实现快 2.73×** |
| `ctx_resume` | 1.9 / 2.4 ms | 6.6 / 8.5 ms | **本实现快 3.47×** |
| `ctx_stats` | 4.5 / 5.0 ms | 5.4 / 8.0 ms | **本实现快 1.20×** |
| `ctx_doctor` | 18.8 / 22.6 ms | 1420.4 / 1539.2 ms | 约快 76×，但口径不同，见下 |
| `ctx_purge` | 32.8 / 37.8 ms | 26.2 / 31.7 ms | **官方快 1.25×** |

MCP 常驻内存：**context-moon 29.3 MB**，官方 **47.3 MB**，约低 **38%**（低 1.61×）。

### 慢项与保留收益

- **`ctx_purge` 比官方慢约 1.25×（32.8 vs 26.2 ms）**：本实现每次 purge 都在事务内对
  `chunks`、`chunks_tri`、`line_units` 三张 FTS5 表执行 `integrity-check`，官方不做。
  这是有意保留的安全收益：`chunks_tri` 是 contentless FTS5 表，删除必须依赖精确的
  `'delete'` 命令重建 rowid/body/title；检查在提交前验证三个 FTS 索引一致，失败时回滚
  purge 事务，避免把“已删除但搜索索引损坏”的状态提交到共享数据库。purge 是低频、
  用户显式触发的操作，代价集中在这次调用，不影响 hook/search/resume/stats 热路径；
  如果去掉检查，速度会更接近官方，但会把索引一致性交给调用方和之后的 doctor。
  官方选择不做这项检查，因此这里不是“同样工作更慢”，而是用少量延迟换事务级完整性保护。
- **逐行删除已经去掉**：此前 `ctx_purge` 还会逐行执行 trigram `delete` 和
  `DELETE FROM chunks WHERE rowid = ?`；这部分没有收益，已改为与官方相同的集合式
  `INSERT ... SELECT` + `DELETE ... WHERE`。优化后 p50 从约 40.7 ms 降到 32.8 ms，
  与官方的 p50 差距从约 1.48× 缩到 1.25×。
- **`ctx_index` 不再列为慢项**：单轮结果会有波动，3 轮中位数下 p50/p95 都更快；
  后续对比应以多轮中位数为准。
- **`ctx_doctor` 不是同口径对比**：官方还会检查宿主安装、配置、hooks 等，本实现当前主要检查数据库，
  所以本实现的约 76× 不能解读为数据库诊断性能的通用倍数。
- `ctx_search`、`ctx_resume`、`ctx_stats` 本实现更快；hook 路径和常驻内存本实现也更好。

### 复现

```powershell
npm install --prefix _build/bench-official context-mode@2.2.25
powershell -NoProfile -ExecutionPolicy Bypass -File bench\compare-hooks.ps1
node bench\compare-mcp.mjs
```

脚本：[bench/compare-hooks.ps1](bench/compare-hooks.ps1)、[bench/compare-mcp.mjs](bench/compare-mcp.mjs)。

## 官方测试对照（摘要）

官方 `context-mode@2.2.25` 的测试规模远大于本仓库当前 gate。下面只列已检查的 6 个官方测试文件，
合计 **819 个测试**；这不是官方测试总数。本仓库用黑盒 CLI/MCP/DSH fixture 和进程级 gate 复刻行为，
不能直接运行官方的白盒 TypeScript 测试。详细差异见 [OFFICIAL-TESTS.md](docs/OFFICIAL-TESTS.md)。

| 能力域 | 官方测试（示例） | 官方测试数 | 本仓库对应验证 | 状态 |
| --- | --- | ---: | --- | --- |
| Hook 运行时：事件、替换、失败、提示一次、toolerr | `prd10-hooks-runtime.test.mjs` | 224 | [m3-hooks.ps1](tests/m3-hooks.ps1)、[m3-upstream-replay.ps1](tests/m3-upstream-replay.ps1) | ◐ 主链路对齐；`cost`/`decision` 等未补齐 |
| 命令与输出拦截 | `0008-enforcement.test.mjs` | 187 | [m3-hooks.ps1](tests/m3-hooks.ps1)、[m2-gate.ps1](tests/m2-gate.ps1)、[m4-exec.ps1](tests/m4-exec.ps1) | ◐ 核心阈值与大输出覆盖；命令解析/危险策略未全复刻 |
| 宿主配置：合并、BOM/CRLF、JSONC/TOML、原子写 | `0019-host-config.test.mjs` | 103 | [m5-setup.ps1](tests/m5-setup.ps1)、[m5-migrate.ps1](tests/m5-migrate.ps1)、[m5-codex-setup.ps1](tests/m5-codex-setup.ps1)、[m5-dsh-setup.ps1](tests/m5-dsh-setup.ps1) | ◐ 主链路已实现；配置合并细节未全对齐 |
| 11 宿主适配器 | `0020-adapters.test.mjs` | 216 | [m3-hooks.ps1](tests/m3-hooks.ps1)、[m3-upstream-replay.ps1](tests/m3-upstream-replay.ps1)、[m3-dsh.ps1](tests/m3-dsh.ps1) | ◐ 只支持 Claude Code/Codex/DSH 三宿主 |
| 安装闸门：Pi/Copilot/Claude | `0020-gates-pi-copilot-claude.test.mjs` | 57 | [m5-setup.ps1](tests/m5-setup.ps1)、[m5-claude-install-sandbox.ps1](tests/m5-claude-install-sandbox.ps1)、[m5-upgrade.ps1](tests/m5-upgrade.ps1) | ◐ Pi 已移除，未支持 Copilot |
| 各宿主 hooks 写入/信任/doctor | `0020-hooks-all.test.mjs` | 32 | [m5-setup.ps1](tests/m5-setup.ps1)、[m3-claude-sandbox.ps1](tests/m3-claude-sandbox.ps1)、[m3-dsh-sandbox.ps1](tests/m3-dsh-sandbox.ps1) | ◐ 三宿主主链路，非完整宿主矩阵 |
| 插件打包、检索、生命周期、并发、upgrade、沙箱 | `0020-plugins.test.mjs`、`prd8-index-search.test.mjs` 等 | 未单列 | [m3-tools.ps1](tests/m3-tools.ps1)、[m2-stress.ps1](tests/m2-stress.ps1)、[m4-exec.ps1](tests/m4-exec.ps1)、[m5-upgrade.ps1](tests/m5-upgrade.ps1) | ◐ 核心检索/压力/执行/升级/DSH 沙箱 |
| 核心 daemon/store/RPC/session/index/search/purge/doctor | 分散在官方测试 | 未单列 | [m1-gate.ps1](tests/m1-gate.ps1)、[m2-gate.ps1](tests/m2-gate.ps1)、[m2-completion.ps1](tests/m2-completion.ps1)、[m2-stress.ps1](tests/m2-stress.ps1) + 32 个 native 单元测试 | ✅ 本仓库核心范围 |
| `ctx_execute` / `ctx_batch` | 官方 runtime/URL 探测分散 | 未单列 | [m4-exec.ps1](tests/m4-exec.ps1)、[smoke.py](tests/linux/smoke.py) | ◐ 基础执行/超时/进程树/索引/批处理；非全部运行时与 URL |
| `setup` / `migrate` / `upgrade` / `ctx_upgrade` | 部分包含在宿主配置/安装测试 | 未单列 | [m5-setup.ps1](tests/m5-setup.ps1)、[m5-migrate.ps1](tests/m5-migrate.ps1)、[m5-upgrade.ps1](tests/m5-upgrade.ps1) | ◐ 主路径已实现；配置合并细节未全复刻 |

说明：✅ 表示本仓库对应范围有通过的 gate；◐ 表示只覆盖主链路或部分行为，不代表已完整复刻官方测试。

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
