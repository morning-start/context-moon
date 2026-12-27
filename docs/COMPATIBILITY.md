# 替代 Context Mode 的兼容范围

## 1. 定位：drop-in replacement

context-moon 要成为 **Context Mode 的直接替代**，而不是一个只能并排安装的新插件：

- 用户、脚本、宿主插件和外部项目原来调用 `context-mode` 的地方，安装我们的实现后可以继续调用；
- 原来读写 `~/.context-mode`、使用 `context.db`、调用 `ctx_*` 工具、使用 `context-mode` MCP server 的
  地方，继续工作；
- 同时本项目自己的名字 **`context-moon`** 也必须可用，两种名字指向同一套引擎，行为一致；
- 内部实现完全独立（MoonBit 原生 + 共享 daemon），外部设计沿用上游 Context Mode。

可以类比“命令/运行时兼容替代”：调用方式、数据、插件身份对齐，底层换成新实现；
不要求也没必要复制上游的 Node 实现。

## 2. 两个调用名

| 名字 | 角色 |
|---|---|
| `context-moon` | 本项目的名字 |
| `context-mode` | 上游兼容名；用于接管现有调用方 |

- 发布产物同时提供两个可执行名（同一实现；同一二进制按 `argv[0]` 分派，或安装硬链接/副本/小包装）。
  两者接受同一套命令行，行为、退出码、stdout/stdin 约定一致。
- 两者都以 `context-mode` 作为 MCP server 名、数据目录和工具名空间（见 §4、§5）。
- 安装器如发现已有的 `context-mode` 命令/插件，必须显式处理冲突（提示、备份或授权替换），不能静默覆盖；
  完整替代安装时先卸载/停用上游宿主插件，避免同一宿主出现两套同名工具。

## 3. 命令行兼容面

上游基线（`context-mode@2.2.25`）的 `cli.mjs` 是一个可执行入口，以下调用外部项目会用到。
我们的两个名字都要接受：

| 调用 | 兼容行为 |
|---|---|
| `<cmd>`（stdin 不是终端/管道输入） | 启动 MCP stdio server（上游 v1 兼容行为） |
| `<cmd>`（终端里、无参数） | 输出帮助，退出 0 |
| `<cmd> server [--agent <id>]` | 启动 MCP stdio server；`server` 是上游主名字；接受 `--agent`，不因旧调用方传它而报错 |
| `<cmd> mcp [--agent <id>]` | `server` 的兼容别名 |
| `<cmd> hook --agent <id>` | 单次宿主 hook：stdin 读宿主 payload，stdout 写宿主响应，失败放行 |
| `<cmd> hook <platform> <event>` | 上游旧形式；支持的 platform 按映射处理，未知/不支持的平台按上游 hook 规则安全放行并记日志 |
| `<cmd> help [command]`、`-h/--help` | 帮助；`help <command>` 等价于 `<command> --help` |
| `<cmd> -v/--version` | 打出版本号（本项目版本；如打包需要，可同时给兼容版本字段，见下） |
| `<cmd> doctor [兼容 flags]` | 只读诊断；目标是对齐上游 `doctor` 的用途与常用 flags/退出码，具体输出格式不要求逐字相同 |
| `<cmd> setup [兼容 flags]` | 只读探测（`--list`/`--dry-run`/`--json`/`--agents`）、`--print` 与 Claude Code、Codex、DSH 的 `--repair`/`--remove` 已实现；旧条目不自动替换，发现旧 hook/MCP 或冲突 marketplace 时要求先执行 `migrate`；Pi apply 待 M5 后续，DSH 需显式 `--profile` |
| `<cmd> upgrade [兼容 flags]` | 从**当前本地源**刷新本项目在 Claude Code/Codex/DSH 的宿主安装；不下载上游 npm 包，也不替换旧 context-mode 条目；接受 `--tag` 但不下载 |

额外命令（本项目扩展，不属于上游兼容面）：

- `<cmd> daemon`：前台运行共享 daemon；
- `<cmd> version`：打印版本（与 `--version` 等价）。
- `<cmd> migrate --agents <claude-code|codex> [--dry-run] [--yes] [--json]` 或 `<cmd> migrate --agents dsh --profile <name> ...`：显式替换旧的 context-mode 安装；默认预览，`--yes` 才应用。它是本项目新增命令，不属于上游兼容面。
- `<cmd> setup ... --agents dsh --profile <name> ...`：DSH 安装/移除必须指定 profile；`--profile` 是本项目新增参数。

退出码遵循上游/CLI 常规约定：`0` 成功、`1` 检查/步骤失败、`2` 用法错误、`130` 被 Ctrl-C 终止；
hook 路径的内部失败按 fail-open 返回，成功/放行不应产生非零退出码（具体以宿主协议为准）。

### agent/platform 标识

- 上游 `--agent` / `<platform>` 是宿主适配器标识；本项目的一等宿主是
  `claude-code`、`codex`、`pi`、`dsh`。其中前三个沿用上游标识，`dsh` 是本项目新增。
- `server/mcp` 收到未知 `--agent` 时不应粗暴拒绝（外部项目可能用上游 agent 名启动通用 MCP server）；
  该参数主要用于默认宿主上下文，不决定工具是否可用。
- `hook` 收到非一等宿主的 agent/platform：没有可靠映射时按 fail-open 放行并记录，不假装实现了该宿主的 hook。
  其他上游宿主（Gemini、Qwen、Copilot 等）的完整 hook 适配属于后续扩展，不在 v1 承诺范围。

## 4. MCP 与工具兼容

- MCP server 名：**`context-mode`**；工具名、参数名、核心返回语义对齐上游。
- 目标工具共 9 个（顺序沿用上游 `TOOL_ORDER`）：
  `ctx_execute`、`ctx_batch`、`ctx_index`、`ctx_search`、`ctx_resume`、`ctx_stats`、`ctx_doctor`、
  `ctx_upgrade`、`ctx_purge`。
- `ctx_upgrade` 是兼容工具：调用时作用于本项目安装（升级/卸载/修复），不是去执行上游的 npm 升级流程；
  其输入（如 `mode?`、`confirmDelete?`）与基本语义对齐上游。升级/卸载通过本项目 CLI 完成；DSH 需要
  `CONTEXT_MOON_DSH_PROFILE` 或 `DSH_PROFILE` 指明 profile。见 [IMPLEMENTATION.md](IMPLEMENTATION.md) M5。
- 对外不重命名工具；新增可选字段可以，删除/改义已有字段不行。未知输入字段仍应拒绝。
- 宿主插件身份在宿主允许的范围内沿用上游：
  - 插件名/服务键使用 `context-mode`；
  - MCP server 键使用 `context-mode`；
  - skills 保持上游名字（如 `ctx-stats`、`ctx-doctor`、`ctx-upgrade`）；
  - 这样依赖 `mcp__plugin_context-mode_context-mode__ctx_*` 这类前缀的外部提示/skills 在同类安装下保持可用。
    每个宿主的前缀规则实现时需按真实安装验证，不能只假设一样。

## 5. 数据、格式与配置兼容

完整的数据契约见 [STORAGE.md](STORAGE.md)。这里列出“替代”所需的对外部分：

- 数据根目录仍为 `~/.context-mode`；支持上游数据目录环境变量 **`CONTEXT_MODE_DATA_DIR`**（非空时覆盖根目录，
  与上游同义；测试隔离也使用它）。
- 每个项目仍是 `projects/<projectKey>/context.db`；projectKey 算法、worktree 规则、上游 schema 基线、
  FTS5 表/tokenizer、`meta` 键和 `owners` 活跃标记都按上游数据契约处理。
- 我们的读取要能处理上游已写入的所有相关数据；我们的写入要让上游（同一 schema 基线）能读。
- 不创建私有表/私有数据库；daemon 运行文件放在 `~/.context-mode/context-moon/`（不属于共享数据格式）。
- 外部的 `~/.context-mode` 内容（索引、journal、统计）切换引擎后继续可用；不需要“导出/重建索引”。
- 宿主接入配置由各自的安装/`setup` 管理。旧 context-mode 条目的替换是**用户显式执行**的
  `migrate` 命令，不在安装或 `setup` 中静默进行；当前支持 Claude Code 与 Codex（各自的旧
  marketplace/plugin、旧 hook 和已知旧 MCP 条目）。DSH 可迁移旧 `context-mode` package；旧
  `dsh-context-enhance` provider 与 Pi 旧 package 迁移尚未实现，
  DSH 发现旧 provider 依赖时会拒绝安装。过程中保留用户自己的条目，不能改坏宿主其他配置。

**不受本项目控制的替代边界：**

- 上游 npm 包名 `context-mode` 和它在 npm registry 的归属不由本项目拥有。外部项目如果硬编码
  `npx context-mode` / 从上游仓库安装，不能靠 PATH 别名“劫持”它的下载源；需要该调用方改成我们的
  发布物，或在 npm 安装层使用 alias/shim（见 IMPLEMENTATION 的发布决策）。
- 上游插件/仓库内部的文件路径（例如直接执行 `node <upstream>/hook.mjs`）不是稳定外部接口；
  替代方案是使用我们的宿主包或调用 `context-mode hook`，不承诺复刻上游源码目录。
- 上游其余 7 个 agent 的专用 hook 适配、Gateway/云端功能不在 v1 范围。

## 6. 分阶段达成

| 兼容层 | 内容 | 目标阶段 |
|---|---|---|
| 运行兼容 | 双调用名、bare-pipe MCP、`server/mcp`、`hook` 两种形式、`--agent` 接受、MCP server/工具名 | M1 |
| 数据兼容 | 共享 `.context-mode`、`context.db` schema、`CONTEXT_MODE_DATA_DIR`、上游数据双向读写 | M1 起持续 |
| 核心工具兼容 | `ctx_index/search/resume`，再补齐统计/诊断/清理 | M1–M2 |
| 执行工具兼容 | `ctx_execute`、`ctx_batch` | M4（基础实现，见 M4-FINDINGS） |
| 宿主身份兼容 | 插件名/服务键/skills 名沿用上游；四个宿主接入 | M3 |
| 运维与发行兼容 | `doctor`、`setup`、`upgrade`、`ctx_upgrade`、别名分发/冲突处理 | M2（doctor）/ M5（其余） |
| 完整验收 | 双名调用、上游 fixtures、外部调用样例、共享数据回归 | M5 |

## 7. 兼容性验收

至少要有以下可重复测试（详见 [IMPLEMENTATION.md](IMPLEMENTATION.md)）：

1. 同名/异名执行：用 `context-mode` 和 `context-moon` 分别完成同样的 `--version`、`server`、`hook`、
   bare-pipe 调用，结果一致。
2. MCP 握手后 `tools/list` 必须包含全部目标工具名；工具输入契约按上游 fixtures 比对关键字段。
3. 直接启动上游 `context-mode` 风格的参数（含 `--agent`、旧 `hook <platform> <event>`）不会因参数形状失败。
4. 上游生成的样本 `context.db` 可打开、检索、写入，并且上游 reader 能读我们的写入。
5. 宿主插件身份：Claude/Codex/Pi/DSH 的插件名、MCP server 键、工具前缀与上游同类安装对照记录。
6. `CONTEXT_MODE_DATA_DIR` 生效；默认目录行为一致。
7. 不支持的 agent/platform 的 hook 走 fail-open，并有日志；不伪造成功。
