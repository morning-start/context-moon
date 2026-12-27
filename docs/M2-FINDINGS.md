# M2 第一段验证结论（会话连续性 / hook.pre / 管理工具）

> 日期：2026-12-26。范围：[IMPLEMENTATION.md](IMPLEMENTATION.md) 的 M2 第一段；
> 未做 daemon 空闲退出、句柄池、并发 in-flight、上游 owner/cleanup 共存与真实宿主接入。

## 1. 已落地

| 模块 | 内容 |
|---|---|
| `core/session` | `start` 写共享 `meta` hint；`prompt` 写 `events(kind=prompt)`；`state_block` 从当前 session 的 journal（`seq DESC`）生成 ≤2048 字节、确定性的状态块；短 prompt 整行内联，大事件只给 `ctx_resume(seq=N)` 指针，不切半行 |
| daemon RPC | 新增 `session.start/prompt/compact/state/end`、`hook.pre`；`ctx_resume` 无 seq 返回状态块；session 状态完全来自 DB |
| `hook.pre` | read/read_file 无 offset/limit 且 >16384 字节 → deny；有范围/小文件 → allow；stat 失败/daemon 不可用 → 放行；拒绝文案只建议 ranged read，不推荐未实现的 `ctx_execute`；CLI `hook --agent claude-code` 输出 `permissionDecision=deny` 形状 |
| `core/admin` + 工具 | `stats`（SQL 聚合，session + project 两段）、`purge`（session/source/project 单事务，FTS 一致，提交前 FTS integrity-check）、`doctor`（只读 schema/integrity/FTS5/表检查）；接入 `ctx_stats`/`ctx_purge`/`ctx_doctor` |
| `doctor` CLI | `context-moon doctor [--cwd <dir>]`；只读打开已有 v12 库（`Store::open_readonly`）；健康 exit 0 / 损坏或非 v12 exit 1 |
| 只读打开 | `core/sqlite` 增加 `Db::open_readonly`；`core/store` 增加 `Store::open_readonly`（不建表、不改 journal mode） |

## 2. Gate 与证据

```powershell
moon check --target native   # exit 0
moon test  --target native   # Total tests: 30, passed: 30, failed: 0.
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m2-gate.ps1   # M2_GATE_OK
node spike\admin_probe\verify.mjs                                      # ALL PASS (140 checks)
moon run --target native spike/session_probe -- _build/session-probe/session.db  # SESSION_OK
```

`tests/m2-gate.ps1` 覆盖：

- daemon + `session.start/prompt/state/compact`；状态块含 prompt、`sess-B` 无泄漏；`session.state` 重启后仍返回 `remember session A`；
- 2500 行（约 118KB）PostToolUse 输出：hook 返回短指针（<2000 字符），MCP `ctx_search` 命中 `m2bigtoken`，独立 DB 校验确认 2000+ chunks、cmd 事件完整 body、`chunks_tri` 可查；
- PreToolUse：20000 字节整读 deny（文案不含 `ctx_execute`）、ranged allow、小文件 allow、无 daemon fail-open；
- MCP 调 `ctx_index` → `ctx_stats` → `ctx_doctor` → `ctx_purge(session:true)` → 再 search 无结果 → stats 清零；
- `doctor` 健康 exit 0 / 损坏文件 exit 1；另用 `user_version=11` 副本验证 exit 1；
- 独立 node:sqlite 校验（`M2_DB_OK`）：purge 的 session 五表为 0、FTS 无 `purgefeather`、其他 session 数据保留、`big-session` 数据/事件在、`chunks` 与 `chunks_tri` 可查、integrity ok；
- `shutdown` 后 daemon exit 0；通过 MCP 自动拉起后 `ctx_resume` 仍返回 `remember session A`。

`node spike/admin_probe/verify.mjs` 的 140 项检查覆盖 stats 数字与 SQL 逐项相等、多种 purge（session/source/project）、FTS 残留、非法参数、doctor 缺表/坏版本/缺库/坏文件等。

## 3. 已知限制 / 未验证（本轮不做）

- **未做**：daemon 空闲退出 / Store 句柄池 / 并发 in-flight（仍是顺序一个 Conn + 每请求 open/close）、上游 owner/cleanup 共存测试、协议版本不一致的强制拒绝。
- **验收范围**：本轮 gate 是单会话 118KB 输出 + 多会话隔离 + 重启/清理，不是“多进程并发写 10 万级字节”的完整压力验收（M1 的 2 writer × 80 行并发测试仍有效）。
- `session.compact` 直接返回同一状态块；`session.end` 仅确认，无清理；`ctx_resume` 状态块是最新事件优先的 M2 最小实现，不是上游 ADR-0009 的完整评分/衰减算法。
- `ctx_purge` 的 `session=true` 仅允许当前 session；按 `source` 删除不删除 `events`（事件是 session 维度）；`project=true` 会清空项目所有数据（明确危险操作）。
- `hook` 仍只覆盖 Claude PostToolUse（stdout 对象）与 PreToolUse（read 整读）两种形状；fixtures 为手工构造的 Claude 形状，不是真实宿主录制；DSH/Codex 接入仍是 M3（Pi 支持后来已移除）。
- MCP 会话身份仍来自 `CONTEXT_MOON_SESSION_ID`/`CLAUDE_SESSION_ID` 环境；工具参数不能改身份。
- `doctor` 的“真正损坏库到达 doctor”路径在 `Store::open` 就会因无法读取/校验 schema 抛错而被 CLI 转成 exit 1；admin 内部的 `integrity_check != ok` 分支只能由构造的坏库触发，未做真实磁盘损坏测试。
- 上游 `context-mode@2.2.25` fixture 仍未重生成（M0 遗留）；Unix socket/跨用户 ACL 未测。

## 4. 下一步（M2 余下 + M3）

daemon 空闲退出与句柄池、并发 in-flight 设计、上游 owner/cleanup 共存、真实宿主 payload（Claude/Codex/DSH 适配器）、以及 M3 的 DSH 插件切换到本机 RPC。
