# morning-start/context-moon

用 MoonBit 原生重写 Context Mode，做成可直接替换它的本地上下文减负引擎：
**每用户一个共享实例**，同时支持 **`context-moon` 与 `context-mode`** 两个调用名，
沿用 `~/.context-mode` 数据、工具面与外部调用方式，并接入 Claude Code、Codex、Pi 与 DSH。

> **状态（2026-12-26）**：核心引擎、M1/M2、Claude/Codex/Pi/DSH 的 hooks 主链路已实现并通过本地 gate；DSH 伴生插件已在隔离的真实 DSH 沙盒中加载并调用全部 6 个 `ctx_*` 工具。M4 执行工具、M5 安装/升级、真实宿主加载与完整模型回合仍未完成；当前实现 6 个 `ctx_*`，兼容目标中的 `ctx_execute`/`ctx_batch`/`ctx_upgrade` 尚未实现。

## 性能对比

以下数据来自同一台机器、同一仓库、同一负载，比较本实现与官方 `context-mode@2.2.25`。

- 环境：Windows 11 LTSC、AMD Ryzen 7 7840HS、31.2 GB RAM、Node `v26.13.1`
- 官方：`npm install --prefix _build/bench-official context-mode@2.2.25`
- 结果日期：2026-12-26

### Hook：PostToolUse 大输出

负载为一次 189,201 字节的 Bash 输出；3 次预热，12 次采样；时间包含进程启动，官方每次调用启动一个 Node 进程，本实现连接常驻 daemon。

| 引擎 | p50 | p95 | 每次 hook 的内存 |
| --- | ---: | ---: | ---: |
| **context-moon** | **217.3 ms** | **258.8 ms** | **27.4 MB**（CLI 峰值 10.7 + 共享 daemon 16.7） |
| context-mode@2.2.25 | 280.7 ms | 306.4 ms | 59.4 MB（Node hook 进程峰值） |
| 改善 | **1.29× 更快** | 低约 15% | **低 53.8%（2.17× 更低）** |

结论：这个最常见的 hook 路径中，本实现每次少约 43 ms，内存约为官方的 46%。

### MCP 工具：持久进程内调用

内容为 46,889 字节；2 轮预热后做 8 轮完整 `index → search → resume → stats → doctor → purge` 循环。时间不含进程启动，内存为预热后的工作集（本实现包含 MCP 进程 + 共享 daemon，官方为其 MCP server）。

| 操作 | context-moon p50 / p95 | 官方 p50 / p95 | 对比 |
| --- | ---: | ---: | --- |
| `ctx_index` | 41.3 / 59.6 ms | 27.0 / 34.4 ms | 官方快 1.53× |
| `ctx_search` | 3.9 / 4.2 ms | 10.1 / 12.7 ms | **本实现快 2.61×** |
| `ctx_resume` | 1.8 / 2.2 ms | 5.4 / 8.3 ms | **本实现快 2.97×** |
| `ctx_stats` | 4.0 / 5.6 ms | 5.4 / 6.6 ms | **本实现快 1.33×** |
| `ctx_doctor` | 18.0 / 23.1 ms | 1195.8 / 1249.5 ms | 本实现快 66×（口径不同，见下） |
| `ctx_purge` | 43.0 / 45.5 ms | 18.4 / 30.9 ms | 官方快 2.33× |

MCP 常驻内存：**context-moon 27.1–27.8 MB**，官方 **62.6 MB**，约低 **56%**。

口径说明：`ctx_doctor` 不是完全同口径——官方还会检查宿主安装、配置、hooks 等；本实现当前主要检查数据库。`ctx_index`/`ctx_purge` 本实现较慢，主要因为额外维护 `line_units` 与更细的清理范围；这两项没有被包装成“全面领先”。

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
  `ctx_*` 工具、上游 CLI 调用形态、宿主插件身份。当前已实现 6 个工具，目标工具面见
  [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md)。
- **同一份数据**：读写 `~/.context-mode/projects/<projectKey>/context.db`（schema 基线 v12，
  支持 `CONTEXT_MODE_DATA_DIR`），方便用户在两个引擎之间切换。
- 宿主按原生机制接入，不做通用适配器框架：
  Claude Code / Codex 用原生 hooks + MCP 薄桥，Pi 用原生扩展；DSH 伴生插件在本仓库 `hosts/dsh/`，独立于 `dsh-context-enhance`。

## 文档

实现前先读 [`docs/README.md`](docs/README.md)；重点：

- [目标与边界](docs/GOALS.md)
- [替代 Context Mode 的兼容范围](docs/COMPATIBILITY.md)
- [总体架构](docs/ARCHITECTURE.md)
- [数据与存储兼容](docs/STORAGE.md)
- [对外契约](docs/CONTRACTS.md)
- [宿主接入](docs/HOSTS.md)
- [实施与验收](docs/IMPLEMENTATION.md)
- [M3 hooks 记录](docs/M3-HOOKS.md)（含真实 DSH 沙盒验证）
- [官方测试对照](docs/OFFICIAL-TESTS.md)（已复刻行为与未完成项）
- [参考资料](docs/REFERENCES.md)（含上游 Context Mode 仓库与许可证提醒）

## 参考项目

行为、数据和宿主格式的参考是上游 [mksglu/context-mode](https://github.com/mksglu/context-mode)。
本项目做原生、共享实例的独立实现；上游使用 ELv2，**不要直接复制其代码或文档文本**。
