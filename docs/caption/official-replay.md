# Caption: 继续完成官方测试复刻（Host replay + toolerr 语义）
- Task: 承接上一轮“继续按官方 context-mode 2.2.25 测试复刻”的计划：补齐官方形状的 Host payload replay，修复 `PostToolUseFailure` 的 toolerr 行元数据，并把验证写入可复跑 gate；本轮不扩展到 `ctx_execute`/`ctx_batch`/`ctx_upgrade`、setup/doctor 或全部 11 个宿主。
- Criteria: (1) 新增 `tests/m3-upstream-replay.ps1`，用自建 fixture 复刻 Claude 2.1.283 / Codex 0.156.1 的 host payload 形状，覆盖 SessionStart/UserPromptSubmit/PreToolUse/PostToolUse/PostToolUseFailure、allow/deny/replace/无 replace、hint once、unknown agent；(2) toolerr 行包含 `key`、`path`、`exit_code`，且小失败也写入；(3) 既有 m3-hooks/pi/dsh/sandbox gate 与 `moon check`/`moon test` 仍绿；(4) 更新 `docs/OFFICIAL-TESTS.md` 与 `docs/M3-HOOKS.md` 记录完成项/未完成项。
- Gate: `tests/m3-upstream-replay.ps1` 输出 `M3_UPSTREAM_REPLAY_OK` 且 exit 0；`tests/m3-hooks.ps1` → `M3_HOOKS_OK`；`moon check --target native` / `moon test --target native` 通过。
- Flow: A (code)
- Approved: 用户“继续完成”承接上一轮提出的官方测试复刻计划；本轮范围限定为 Host payload replay + toolerr 元数据，不扩展到尚未实现的工具。
## Plan
- [x] 1. 建立官方形状 Host payload replay gate（Claude/Codex，自建 fixture，覆盖 allow/deny/replace/无 replace、hint once、unknown agent）— gate: `tests/m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK`（entry 1）
- [x] 2. 补齐 `PostToolUseFailure` 的 toolerr 行元数据（`key`/`path`/`exit_code`，小失败也记录）— gate: replay DB 校验 `kind=toolerr, ok=0, key, path, exit_code`（entry 2）
- [x] 3. 更新官方测试对照/M3 文档并回归全部 gate — gate: `docs/OFFICIAL-TESTS.md` 更新 + 现有 gate 全绿（entry 3）

## 1. 官方形状 Host payload replay
- Saw: 官方 2.2.25 的 Claude 2.1.283 / Codex 0.156.1 fixture 字段与本仓库旧合成 fixture 不完全同形；本仓库已有 Codex shape/no-replace、hint once、unknown agent 修复，但没有专门 replay gate。
- Decided: 自建 `tests/fixtures/official/**`，按官方字段形状但使用本仓库自己的文本；新增 `tests/m3-upstream-replay.ps1` 作为黑盒 replay gate，不复制官方测试代码。
- Did: 写 10 个官方形状 fixture（Claude/Codex 的 SessionStart、UserPromptSubmit、PreToolUse、PostToolUse、PostToolUseFailure 等）；新增 replay gate 和 `verify_m3_upstream_replay.mjs`；覆盖 allow/deny、Claude replace、Codex 无 replace、hint once、unknown agent 和 DB/FTS。
- Evidence: `tests/m3-upstream-replay.ps1` exit 0，`M3_UPSTREAM_REPLAY_OK`；通过 13 个 CLI 断言与 12 个 DB 断言；其中映射到官方测试的行为见 `tests/m3-hooks.ps1`（`M3_HOOKS_OK`）。
- Outcome: done

## 2. toolerr 的 key/path/exit_code
- Saw: `PostToolUseFailure` 已写 `toolerr`/`ok=0`，但 `key`、`path`、`exit_code` 为空；官方 2.2.25 的 failure 测试要求 `Grep:{"path":"lib","pattern":"y"}`、`path=lib`、exit code 数字。CLI 之前没有把 `tool_input` 传给 `hook.post`。
- Decided: 在 CLI post payload 增加 `tool_input`；daemon 用稳定排序 JSON 生成 toolerr key、从 input 取 path、从首行 `Exit code N` 解析 exit_code；小失败也写 toolerr 行；大失败按未替换计 returned_bytes。
- Did: `hook_adapter.mbt` 传 `tool_input`；`daemon/daemon.mbt` 增加 `stable_json`/`tool_path_of`/`exit_code_of`/`insert_toolerr_event` 并接线；replay verifier 增加 key/path/exit_code 断言；补 `claude-posttoolusefailure-small.json`。
- Evidence: `m3-upstream-replay` 的 `replay_small_toolerr`、`replay_toolerr_stable_key`、`replay_toolerr_path`、`replay_toolerr_exit_code` 全 PASS；`m3-hooks` 的 `claude_failure_event` / `claude_small_failure_event` PASS。
- Outcome: done

## 3. 文档与全量回归
- Saw: 新 gate 与 toolerr 语义需要在官方测试对照和 M3 文档中单独立项，否则下一轮会重复找。
- Decided: 更新 `docs/OFFICIAL-TESTS.md`、`docs/M3-HOOKS.md`，并在本轮结束前跑全部既有 gate、`moon check`/`moon test`。
- Did: 文档补充 replay gate、toolerr 元数据和未完成差异；重跑 `m3-hooks`、`m3-pi`、`m3-dsh`、`m3-dsh-sandbox`、`m3-upstream-replay`、`moon check`、`moon test`。
- Evidence: 5 个 gate 全 exit 0（`M3_HOOKS_OK`、`M3_PI_OK`、`M3_DSH_OK`、`M3_DSH_SANDBOX_OK`、`M3_UPSTREAM_REPLAY_OK`）；`moon check` 0 errors；`moon test` 30/30。
- Outcome: done

## Close
- Gate: `tests/m3-upstream-replay.ps1` → `M3_UPSTREAM_REPLAY_OK`；`tests/m3-hooks.ps1` → `M3_HOOKS_OK`；`m3-pi`/`m3-dsh`/`m3-dsh-sandbox` 全绿；`moon check --target native` 0 errors、`moon test` 30/30。
- Criteria: (1) 官方形状 Host payload replay gate 已建立并通过 ✅；(2) toolerr 行 `key`/`path`/`exit_code`、小失败记录已实现并通过 replay DB 断言 ✅；(3) 既有 gate 与 check/test 全绿 ✅；(4) 官方测试对照/M3 文档已更新 ✅。
- Dead ends: 官方 fixture 最初以 pretty JSON 写入，而 hook stdin 只读一行，replay 初次 `SessionStart context shape` 失败 → 把 replay fixture 规范化为一行 JSON（真实 host 发送单行 payload）；再次失败排查发现这是 stdin 行读取问题。另：构建时旧测试 daemon 锁住 exe 导致 LNK1104 → 停止测试 daemon 后重建。
- Unverified: `edit`/`index`/`cost`/`decision` 行、`cmd` 的 key/path、BM25 片段替换、11 个宿主与 setup/doctor/upgrade/BOM/CRLF、`ctx_execute`/`ctx_batch`/`ctx_upgrade`、DSH 会话生命周期与真实模型回合仍未验证；本仓库仍不能宣称整体功能完成。

