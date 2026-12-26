# Caption: 确认沙盒测试
- Task: 回答“有沙盒测试吗？”：确认仓库里是否有可复现的 DSH 沙盒测试，并在当前代码上跑通证明；不修改用户 DSH profile。
- Criteria: (1) 指出测试入口与隔离方式；(2) 当前代码上 `tests/m3-dsh-sandbox.ps1` exit 0 且输出 `M3_DSH_SANDBOX_OK`；(3) 给出实际通过项与未验证项。
- Gate: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-dsh-sandbox.ps1` → exit 0，输出 `M3_DSH_SANDBOX_OK`。
- Flow: B (docs) — 只回答问题并验证既有测试，不改代码。
- Approved: 用户直接提问“有沙盒测试吗？”，只做只读验证与回答；不改代码或用户 DSH profile。
## Plan
- [x] 1. 核验并运行 DSH 沙盒测试，记录真实输出 — gate: `tests/m3-dsh-sandbox.ps1` 输出 `M3_DSH_SANDBOX_OK` 且 exit 0（entry 1）

## 1. 运行 DSH 沙盒测试
- Saw: 仓库已有 `tests/m3-dsh-sandbox.ps1`、`tests/fixtures/dsh-sandbox-probe/` 与 `hosts/dsh/`；脚本用隔离的 `_build/dsh-sandbox-home` + shipped `headless` profile 安装 bundle 并真实启动 DSH，不改用户 profile。
- Decided: 这是只读确认问题，无需改代码；直接重跑既有 gate，作为“是否有沙盒测试”的证据。
- Did: 执行 `powershell -NoProfile -ExecutionPolicy Bypass -File tests\m3-dsh-sandbox.ps1`。
- Evidence: exit 0；输出 `M3_DSH_SANDBOX_OK`；PASS 行覆盖 profile 组合、6 个 `ctx_*` 工具可见、pre hook 拒绝大文件整读、post hook 替换大文本结果、`ctx_search` 找回索引内容。
- Outcome: done

## Close
- Gate: `tests/m3-dsh-sandbox.ps1` exit 0 → `M3_DSH_SANDBOX_OK`。
- Criteria: (1) 测试入口与隔离方式已确认：`tests/m3-dsh-sandbox.ps1` + `tests/fixtures/dsh-sandbox-probe/`，隔离在 `_build/dsh-sandbox-home`；(2) 当前代码上 gate 实测通过；(3) 回复中说明通过项与未验证项。
- Dead ends: none.
- Unverified: 未安装进当前用户 DSH profile；未做带模型凭据的完整模型回合；DSH 管理页的 locale/icon 渲染未验证。

