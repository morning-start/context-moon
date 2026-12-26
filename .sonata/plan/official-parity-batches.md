# Plan: 官方测试复刻的三批

- Task: 规划并依次落地 `context-mode@2.2.25` 官方测试中已确认的三个后续批次：Journal 行语义、替换片段选择、工具面完整性与 scope。
- Sources: `docs/OFFICIAL-TESTS.md:32-45`、`docs/IMPLEMENTATION.md:111-152`、`docs/STORAGE.md:116-127`、`docs/M3-HOOKS.md:41-72`；仓库没有 `.sonata/product/` 或 `.sonata/spec/`，见 Open questions。
- Criteria: 没有正式 spec change；本 plan 只覆盖三个功能批次，临时 bar 为 `docs/OFFICIAL-TESTS.md:32-45` 与 `docs/IMPLEMENTATION.md:111-152` 的 M3 边界。宿主静态配置、setup/doctor、M4/M5 不在本 plan。
- Gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-upstream-replay.ps1`（`M3_UPSTREAM_REPLAY_OK`）、`tests\m3-dsh-sandbox.ps1`（`M3_DSH_SANDBOX_OK`）、`moon check --target native`、`moon test --target native`；batch 0 把这些收口到 `tests/m3-next.ps1`。
- Approved: 用户“继续当前会话正在进行的任务”批准按本计划的三批执行（2026-12-26）。

## Approach

只规划三个连续功能批次，不扩到宿主配置/安装器：
1. 先把 Journal 从“只有 toolerr 元数据”补到可用的 `edit`/`index`/`cmd` 行；
2. 再把大输出的单指针替换升级为官方 2.2.25 的有界 BM25 片段选择；
3. 最后把“6 个工具可见”推进到“6 个工具在真实 DSH/MCP/Pi 路径中可调用、scope 与 purge 正确”。

现状证据：`daemon/daemon.mbt:274-311` 的 `handle_hook_post` 仍只返回 pointer；`daemon/daemon.mbt:232-248` 只有 `toolerr` 元数据；`core/tools/tools.mbt:100-144` 列出 6 个工具；但真实 DSH 探针只实际调用 `ctx_search`（`tests/fixtures/dsh-sandbox-probe/index.js:26-30`），沙盒 gate 只检查工具名与搜索（`tests/m3-dsh-sandbox.ps1:44-52`）。

本计划**不做**：宿主静态配置、BOM/CRLF/原子写、`setup`/`doctor`/upgrade/安装器、11 个宿主全量适配、`cost`/`decision` 行（`docs/STORAGE.md:118-119` 要求未实现时不伪造）、`ctx_execute`/`ctx_batch`/`ctx_upgrade`、DSH 会话生命周期、真实宿主加载与真实模型回合。上游是 ELv2；只借鉴行为与字段契约，不复制其代码或测试文本。

## Where it lands

| File / module | Change |
| --- | --- |
| `new: tests/m3-next.ps1` | 总验收入口：跑既有 5 个 M3 gate、`moon check`/`moon test`，交叉检查 DSH 工具名与 `core/tools/tools.mbt` 的 `ctx_*` 列表。 |
| `daemon/daemon.mbt` | Batch 1 补 `edit`/`index`/`cmd` 行与 key/path；Batch 2 接替换片段选择（当前接缝 `handle_hook_post`，`274` 起）。 |
| `cmd/context-moon/hook_adapter.mbt` | 保持 `tool_input` 上传（`261-267`）；若替换结果需要新宿主形状，只在此适配。 |
| `new: tests/fixtures/official/claude-post-edit.json` | 官方形状的 Edit/Write payload fixture，用于 `edit` 行断言。 |
| `tests/fixtures/verify_m3_upstream_replay.mjs` | 增加 `edit`/`index`/`cmd` 行、key/path、替换片段预算的 SQLite 断言。 |
| `tests/m3-upstream-replay.ps1` | 增加三个批次的 replay 用例与失败输出；保持 Claude/Codex 官方形状。 |
| `new: core/index/select.mbt` | 纯函数端口：由 intent + 已索引片段选出有界片段，不新增 FTS 表。 |
| `core/index/index.mbt` | 复用 `search`（`258` 起）提供候选片段；不改 schema、不新增私有表。 |
| `tests/fixtures/dsh-sandbox-probe/index.js` | 实际调用 6 个 `ctx_*` 工具并做 session 隔离/purge 探针，而非只调用 `ctx_search`。 |
| `tests/m3-dsh-sandbox.ps1` | 扩展真实 DSH 沙盒断言（现有仅检查工具名与 `ctx_search`，`44-52`）。 |
| `new: tests/m3-tools.ps1` | MCP/CLI/Pi 路径的 6 个 `ctx_*` 工具功能、scope 与失败路径回归。 |
| `new: tests/fixtures/verify_m3_tools.mjs` | 工具调用后的 FTS/event/source 一致性与 purge 无残留校验。 |
| `docs/OFFICIAL-TESTS.md`, `docs/M3-HOOKS.md` | 每批完成后按真实状态更新已复刻项、未复刻项与 gate 结果。 |

## Models and ports

不新增数据库表、列或 schema 版本，继续使用 `schema v12`（`docs/STORAGE.md:25-58`）。不新增外部依赖，仍由内嵌 SQLite/FTS5 承担检索。

唯一新增的内部端口是 `core/index/select.mbt` 的纯选择函数：输入为工具 intent 与已写入的 source/chunks，输出受字节预算约束的片段文本；无命中或超预算时回退到当前 pointer。

不变量（每项都有可失败的测试）：
- `events.kind` 只能落在 schema 枚举内；`toolerr` 必须 `ok=0`；`edit` 行必须带 path；`cmd` 的 key 是原子化后的 tool + command。
- 替换文本不得超过协议的返回预算；返回前完整原文必须已经写入索引；选择失败必须 fail-open 到当前 pointer，不丢原文。
- `ctx_purge(session|source|project)` 只删除目标范围，FTS/source/chunk/event 无残留；跨 session 不可见。

失败行为沿用现有契约：hook 任何 RPC/索引失败都返回 allow（`docs/M3-HOOKS.md:36`）；工具错误返回可读 `isError`；不新增错误码体系。

## Batches

| Batch | Harm removed | Items | Where it lands | Acceptance | Risk | Rollback |
| --- | --- | --- | --- | --- | --- | --- |
| 0 | 后续批次各自为政，没人能一键确认 gate 与工具清单没有漂移 | 1 | `new: tests/m3-next.ps1` | `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK`；包含 5 个既有 gate 与 `moon check`/`moon test` | 低：只增加只读编排/交叉检查 | `git revert` 该 commit |
| 1 | hook 只写部分事件，`ctx_resume`/压缩看不到编辑、索引与命令上下文 | 2 | `daemon/daemon.mbt`; `new: tests/fixtures/official/claude-post-edit.json`; `tests/fixtures/verify_m3_upstream_replay.mjs`; `tests/m3-upstream-replay.ps1` | `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK`；新增 edit/index/cmd key/path 断言全绿 | 中：事件语义影响 resume/compact | `git revert` 该 commit；旧 DB 只读不受影响 |
| 2 | 大输出替换仍把模型挡在完整 pointer 后面，官方 2.2.25 返回 BM25 选中的整块片段 | 3 | `new: core/index/select.mbt`; `core/index/index.mbt`; `daemon/daemon.mbt`; `tests/m3-upstream-replay.ps1`; `tests/fixtures/verify_m3_upstream_replay.mjs` | `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK`；大输出片段 ≤ 预算、命中相关行、全文仍可检索 | 高：替换协议与宿主结果形状 | `git revert` 该 commit；保留 pointer 回退分支 |
| 3 | 六个工具只是“注册可见”，除 `ctx_search` 外没有在真实 DSH/隔离会话中证明可用 | 4 | `tests/fixtures/dsh-sandbox-probe/index.js`; `tests/m3-dsh-sandbox.ps1`; `new: tests/m3-tools.ps1`; `new: tests/fixtures/verify_m3_tools.mjs` | `tests\m3-dsh-sandbox.ps1` → `M3_DSH_SANDBOX_OK` 且 `tests\m3-tools.ps1` → `M3_TOOLS_OK`；6 工具 + session 隔离 + purge 清理 | 中：purge 可能误删；用隔离 `_build` 数据根 | `git revert` 该 commit；测试数据根可丢弃 |

> 共 3 个功能批次；batch 0 只是验收闸门。代码批次均不超过 5 个文件；batch 2 是替换协议变更，单独占一批。

## Dependencies

- Batch 1 等待 Batch 0（验收入口先落地）。
- Batch 2 等待 Batch 1（替换片段依赖 Journal/输入语义先稳定）。
- Batch 3 只等待 Batch 0；与 Batch 2 路径不相交时可并行，但建议按表顺序合并，避免同时改 replay/test 文件。

## Progress

| Batch | Content | State | Commit |
| --- | --- | --- | --- |
| 0 | 总验收入口与交叉检查 | not started | — |
| 1 | Journal 行语义补齐 | not started | — |
| 2 | 大输出替换片段选择 | not started | — |
| 3 | 工具面完整性与 scope | not started | — |

## Tasks

- [ ] 1. 建立 `tests/m3-next.ps1` 总验收/交叉检查入口 — gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-next.ps1` → `M3_NEXT_OK` | deps:
- [ ] 2. 补 `edit`/`index`/`cmd` Journal 行与 key/path — gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 1
- [ ] 3. 大输出按 BM25 选片段替换（保留 pointer 回退）— gate: `tests\m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK` | deps: 2
- [ ] 4. 在真实 DSH/MCP/Pi 验 6 个 `ctx_*` 工具、scope 与 purge — gate: `tests\m3-dsh-sandbox.ps1` → `M3_DSH_SANDBOX_OK`；`tests\m3-tools.ps1` → `M3_TOOLS_OK` | deps: 1

## Out of this plan

- 宿主静态配置（manifest/matcher/timeout/tool prefix）与 `hosts/*` 变更：放到这三个批次之后单独规划。
- `setup`/`doctor`/upgrade/安装器、BOM/CRLF/原子写、11 个宿主全量适配：属 M5，需要单独 spec。
- `ctx_execute`/`ctx_batch`/`ctx_upgrade`：属 M4/M5，本文不验收不实现。
- `cost`/`decision` 行：在对应功能不存在时不伪造（`docs/STORAGE.md:118-119`）。

## Open questions

1. `.sonata/product/` 与 `.sonata/spec/` 目前都不存在。本计划没有正式 scenario id/spec delta；执行前需要运行 `/sonata-spec official-test-parity` 生成验收 delta。若 product 场景也未决定，应先运行 `/sonata-product`。
2. `ctx_execute`/`ctx_batch`/`ctx_upgrade` 以及宿主配置/安装器是否放在下一轮 plan？本计划明确不纳入，需另开 spec。
3. `cost`/`decision` 行是否需要在未来实现并纳入验收？当前按 `docs/STORAGE.md:118-119` 暂不处理。

## Self-check

- [ ] Source/scope: `.sonata/product/` 与 `.sonata/spec/` 缺失；已作为 Open question 1 记录，未伪造正式 requirement。
- [x] 所有 `Where it lands` 路径为真实路径或 `new:` 路径；关键现状陈述带 `file:line` 或现有文档引用。
- [x] Batch 0 是 gate/交叉检查；共 3 个功能批次，每个都有 acceptance、risk、rollback 和依赖。
- [x] Progress 全部为 `not started`，没有无 commit 的 done。
- [x] 没有新增 schema/表/外部依赖；替换协议变更单独成 batch。
- [x] 明确列出 not doing 边界，未把 M4/M5 未实现功能纳入验收。
