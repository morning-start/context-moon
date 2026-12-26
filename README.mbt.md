# morning-start/context-moon

用 MoonBit 原生重写 Context Mode，做成可直接替换它的本地上下文减负引擎：
**每用户一个共享实例**，同时支持 **`context-moon` 与 `context-mode`** 两个调用名，
沿用现有的 `~/.context-mode` 数据、工具面与外部设计，并接入 Claude Code、Codex、Pi 与 DSH。

> **状态：设计文档已完成，尚未开始实现。** 当前仓库仍是 MoonBit 模板。

## 主要目标

- 把大工具结果、长文件挡在上下文窗口外：完整内容落共享 SQLite 索引，模型只拿短片段/检索入口。
- 用原生二进制 + 共享 daemon 取代每会话一套 Node/MCP 引擎；会话状态放在数据库里，不随会话复制。
- **完整替代**：外部调用方式和数据沿用上游——两个可执行名、`context-mode` MCP server 名、
  9 个 `ctx_*` 工具、上游 CLI 调用形态、宿主插件身份。兼容范围见
  [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md)。
- **同一份数据**：读写 `~/.context-mode/projects/<projectKey>/context.db`（schema 基线 v12，
  支持 `CONTEXT_MODE_DATA_DIR`），方便用户在两个引擎之间切换。
- 宿主按原生机制接入，不做通用适配器框架：
  Claude Code / Codex 用原生 hooks + MCP 薄桥，Pi 用原生扩展，DSH 插件放在 `dsh-context-enhance`。

## 文档

实现前先读 [`docs/README.md`](docs/README.md)；重点：

- [目标与边界](docs/GOALS.md)
- [替代 Context Mode 的兼容范围](docs/COMPATIBILITY.md)
- [总体架构](docs/ARCHITECTURE.md)
- [数据与存储兼容](docs/STORAGE.md)
- [对外契约](docs/CONTRACTS.md)
- [宿主接入](docs/HOSTS.md)
- [实施与验收](docs/IMPLEMENTATION.md)
- [参考资料](docs/REFERENCES.md)（含上游 Context Mode 仓库与许可证提醒）

## 参考项目

行为、数据和宿主格式的参考是上游 [mksglu/context-mode](https://github.com/mksglu/context-mode)。
本项目做原生、共享实例的独立实现；上游使用 ELv2，**不要直接复制其代码或文档文本**。
