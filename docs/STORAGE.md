# 数据与存储

## 1. 数据目录：与上游共用

**根目录固定为 `~/.context-mode`**（兼容目的，不用 `~/.context-moon`）。Windows 下即
`%USERPROFILE%\.context-mode`。兼容上游的 `CONTEXT_MODE_DATA_DIR`（非空时覆盖根目录，与上游同义）；
测试隔离也使用这个环境变量，正常安装不改变默认值。

```
~/.context-mode/
  projects/
    <projectKey>/
      context.db              ← 与上游 Context Mode 共用的数据文件
      owners/                 ← 上游的活跃 server 标记；见 §6
  context-moon/               ← 仅本引擎使用的运行文件，不属于上游数据契约
    run/                      ← socket/端点元数据、daemon 锁
    logs/                     ← 本地日志
```

- 本引擎自己的运行文件（锁、端点、日志、临时文件）不得写进 `context.db` 或上游的项目数据目录；
  全部放在 `~/.context-mode/context-moon/` 下。
- 不创建另一个 SQLite 文件，不创建自定义的私有表，不改名上游的 `context.db`。
- 清理数据库只能通过明确的 `ctx_purge` 等工具；v1 不额外按时间/大小自动删除，避免与上游清理策略打架。

## 2. 兼容基线：上游 schema v12

本次文档和实现针对的上游基线：

- 仓库：`https://github.com/mksglu/context-mode`
- commit：`db51100989884551ccb3e00546c9faea9ee7362e`（2026-12-26）
- package：`context-mode@2.2.25`
- 数据库：`PRAGMA user_version = 12`

**权威 DDL 在参考仓库的 `src/core/store/schema.ts`。** 本文件只写必须遵守的数据契约，
遇到列名/索引/迁移细节以该文件与上游 `docs/architecture/modules/02-store.md` 为准（参考性质，独立实现）。

兼容基线中的表（均为上游 schema 的一部分）：

| 表/虚拟表 | 作用 |
|---|---|
| `events` | session journal：prompt、edit、cmd、toolerr、index、cost、decision 等事件 |
| `sources` | 已索引内容的来源：路径、文本、URL 等元数据 |
| `chunks` | FTS5 文本块索引；带 `title` 和 porter/unicode61 tokenizer |
| `chunks_tri` | 用于路径、标识符、部分词的 trigram FTS 索引（contentless） |
| `chunks_vocab` | `chunks` 的词表（fts5vocab） |
| `line_units` | 已存储工具输出的行级单位，用于压缩后召回 |
| `meta` | 上游 schema 的键值元数据 |

要求：

1. 新建数据库必须按上游迁移链建到 v12；已有数据库只有在 `user_version = 12` 时才直接读写。
2. 遇到 `user_version > 12`：**只读检查后拒绝写入**并报 schema 不支持；不能猜测列、不能改版本号。
3. 遇到 `user_version < 12`：v1 不自行设计私有迁移；报可操作的错误，提示先用上游版本打开/迁移，
   或由后续版本实现与上游一致的迁移步骤。迁移必须走和上游同样的 `user_version` 规则，不能改“表结构更简单”的版本。
4. 不在共享库里加自定义表、触发器或私有列；如果本引擎需要额外运行态，放在 `context-moon/` 文件里。
5. 我们的写入必须让上游 reader 能读：核心路径至少完整维护 `events`、`sources`、`chunks`；
   工具输出索引还要按上游数据契约维护行级结构（`line_units`）与相关 FTS 结构；
   不得只写“自己看得懂”的一部分表。
6. 我们的读取必须兼容上游已写入的数据（含不同 session/worktree/agent、cost/decision 等既有行）。
7. 上游升级 schema 时，先更新本文件的兼容基线、实现迁移/适配测试，再发布支持；不能静默兼容未知版本。

`meta` 键和 `owners/` 活跃标记也是上游外部数据契约的一部分：需要使用它们时按上游语义书写和清理，
不要发明替代格式。宿主安装器（`setup`）可以使用自己的运行状态，但不要把私有数据塞进共享 DB。

## 3. 项目解析与 projectKey

沿用上游规则，确保同一个项目切换引擎后进入同一个目录：

- 在项目目录中解析 git 的 **common dir**（不是单个 worktree 根）：
  `realpath(git common dir)`；`projectKey = sha256(该路径).hex().slice(0, 16)`。
- 非 git 目录：`project = realpath(目录)`；从项目目录向上寻找 `.git`，找不到则项目就是该目录自身
  （嵌套的非 git 子目录是它自己的项目）；不存在的目录按最近的已存在父目录处理。
- `worktree`：git 仓库为 `git rev-parse --show-toplevel` 的 realpath；非 git 项目为项目目录自身。
- 所有路径在持久化前规范化；日志与数据库路径不因斜杠/相对路径变化而分裂。

`projectRoot`/`cwd` 由宿主入口传入；daemon 仍要做存在性/规范化校验。为测试隔离可以设置
`CONTEXT_MODE_DATA_DIR`，但 projectKey 算法本身不变。

## 4. SQLite 访问规则

- 使用内嵌 SQLite，不调用外部 `sqlite3` 进程；必须启用 FTS5，且 tokenizer 与上游一致。
- 连接参数：`busy_timeout = 5000ms`、`journal_mode = WAL`；其他 pragma 以参考 schema 为准。
- 读可并发；写必须在 `BEGIN IMMEDIATE` 事务中完成，并尽量短。
- 写事务失败要回滚，不能留下半条 content/source/chunk；不要吞掉 `SQLITE_BUSY` 错误。
- 事务中不要执行耗时的子进程、网络访问或等待慢客户端；这些动作放在事务之外。
- 每个项目一个句柄；daemon 使用有界 LRU 句柄池（数量是常量，不在文档里写死；实现时集中定义）。
  空闲关闭句柄并 checkpoint；关闭后不保留无效内存引用。
- 不实现只在本进程内的“逻辑锁”来代替 SQLite 锁；上游或其他进程也可能打开同一个 DB。
  允许在 SQLite 之上做队列/合并，但不能假设没有其他写者。
- 遇到损坏库：报告并提示诊断；不要自动删除、重建或覆盖用户的数据库文件。

## 5. 写入、检索与上下文恢复

### 5.1 索引与分块

- `ctx_index` 和 post-tool 外部索引走同一个写入路径。加入索引前先完整分块；失败则整个操作回滚。
- 分块必须保持完整文本和顺序；不允许有损摘要替代原文。块大小、Markdown 标题/代码块处理等
  以参考项目 `docs/algorithms.md` 与 `docs/architecture/modules/05-tools-index.md` 为行为基线，
  并且满足共享 schema 要求的表结构（如 `sources` 的计数/rowid span、`chunks` 的 rowid 与 `chunks_tri` 对齐）。
- 全文/来源元数据写清 session、worktree、agent、来源种类、时间、字节数等上游非空/契约字段。
- `sources` 的 label 使用跨平台一致的相对路径/文本标签规则（Windows 路径不能留下反斜杠格式与上游分裂）。
- 对工具输出的行级索引（`line_units`）与 `chunks` 分开维护：行级用于压缩后/召回选择，
  chunk 级用于一般检索。删除 source 时同步清理相关 FTS 行；FTS5 contentless 表的删除方式按参考实现处理，
  不能留下孤立/损坏行。

### 5.2 检索

- `ctx_search` 使用共享 FTS5 表；支持上游既有数据。检索范围（scope）：`session`、`worktree`、`project`，
  默认值与上游一致（`worktree`）；过滤条件必须在 rank 之前应用。
- 基本排序：FTS5 BM25；项目范围内结合最近访问/时间排序做融合（参考上游的 RRF 行为）；
  `sort: "timeline"` 走真实时间/seq 游标而不是行号偏移。
- 返回的是有界的匹配片段/指针，不把完整大块重新塞回上下文；可能提供 `More:`/offset 分页。
- 空结果的处理、词形/拼写回退、CJK/trigram 限制等按参考行为实现或明确降级；
  不为了“看起来更聪明”引入外部模型/网络服务。

### 5.3 journal 与压缩恢复

- `events` 记录会话事件；字段按上游 schema 填写，`kind` 只能使用 schema 允许的枚举。
  本引擎至少负责 `prompt`、`edit`、`cmd`、`toolerr`、`index`；未实现 `cost`/`decision` 时不伪造。
- 每个事件带 session_id、worktree、agent、turn、时间；字节/返回字节/退出码等有则填，
  不使用“看起来差不多”的占位值掩盖未知。
- 压缩后恢复的状态块：从当前 session 的 journal 生成，**有界（默认 `STATE_BUDGET`）**、
  **确定性**（同样的数据得到同样的字节）、**整行或指针**（不截断某一行文本；放不下就生成 `ctx_resume` 指针）。
- 优先保留最近请求、未解决错误、修改文件、较早请求、已索引 source 等；权重/衰减/游标策略
  参考上游 `ADR-0009`/`modules/06-tools-session.md`，常量集中管理。
- 会话间不泄漏：状态/召回查询必须限定 session（或明确的 worktree/project 召回范围，若实现的话）。

### 5.4 统计、清理与诊断

- `ctx_stats` 基于已存储行和/或统计计数，不能仅报进程内累计值（重启会丢）。
- `ctx_purge` 只做显式删除；删除 source/chunk/event 时要维护 FTS 与计数一致性；
  按 session/source/project 过滤必须先在共享 DB 中验证范围，不能越界删除。
- `ctx_doctor` 只读检查：数据目录、schema 版本、完整性、FTS 可用性、daemon/锁/端点、
  上游兼容基线；修复动作如涉及改名/重建必须显式确认，不能暗中进行。

## 6. 与上游共存时的生命周期

**同一份数据允许两个引擎先后或同时打开**，但语义上仍要协调：

- SQLite WAL 允许多进程并发读写；依赖 `busy_timeout` 和短事务，不假设只有本 daemon 一个写者。
- 上游使用 `<projectDir>/owners/<serverId>.pid` 记录活跃 server，清理任务据此避免删除仍有 owner 的项目。
  本 daemon 若活跃使用某项目，必须遵守这一约定（写入兼容的 owner 标记，或在实现中采用等价且明确的保护），
  不能让上游在项目仍有活跃使用时把数据清掉；退出/释放项目时清理自己的标记。
- 本 daemon 不新增自动 TTL 清理。显式 `ctx_purge` 与上游清理同时发生时，仍以 SQLite 事务和真实 live owner 判断为准。
- 同一宿主不要同时注册上游和 context-moon 两套同名 `context-mode` 工具；完整替代安装时先停用上游插件。
  共享的是**数据层**，不是让模型在一轮对话里同时看到两套重复工具。
- 若发现未知 schema 或数据库正在由更新版本写入：报错并停止写入，避免把共享数据降级。

## 7. 与“简单”的关系

共享 schema 不是让我们实现上游所有功能；它是**数据接口的硬约束**：

- 复用 SQLite FTS5 和既有的表，避免另写搜索引擎与迁移器。
- 只实现本项目的核心读写路径；复杂度集中在必须兼容的数据契约和事务边界上。
- 任何想“为了简单改成自有 schema/自有数据库”的方案，都会破坏 G3（同一份数据），需要先改目标文档。
