# npm 发布

> **注意**：npm 发布渠道已停止新版本发布。二进制发布（[BINARY.md](BINARY.md)）是当前唯一的用户安装渠道，不需要 npm。本文只记录已经发布过的 `context-moon@0.1.0` 历史。

历史上唯一发布过的版本：`context-moon@0.1.0`（Windows x64 预览）。

```powershell
npm install --global context-moon
context-moon --version
context-moon setup --print codex
```

包内提供两个入口：`context-moon` 和 `context-mode`。两者都是薄 Node launcher，启动包内的原生
`bin/win32-x64/context-moon.exe`，并设置 `CONTEXT_MOON_BIN` 与 `CONTEXT_MOON_ROOT`。引擎本身仍是
MoonBit 原生二进制，不需要 Node 运行时逻辑。

`setup`、`migrate`、`upgrade` 会从包根目录运行，因此包内包含：

- `.claude-plugin/marketplace.json`
- `hosts/claude-code/`
- `hosts/codex/`
- `hosts/dsh/`

历史 npm 包只支持 `win32` / `x64`；Linux x64 二进制包见 [`BINARY.md`](BINARY.md)，macOS 仍未实测。

## 构建与发布

```powershell
moon build --release --target native cmd/context-moon
npm run stage:win
npm run prepack
npm pack --dry-run
```

发布前确认：

- `package.json` 版本与 `moon.mod` 一致；
- `bin/win32-x64/context-moon.exe` 是刚构建的 release 二进制；
- 包内含 Claude Code/Codex/DSH 宿主资源；
- 测试 gate 通过。

`0.1.0` 已手动发布。后续 npm 发布 workflow 已移除；新版本只通过 GitHub Releases 的二进制包发布。

## 已知限制

- 历史 npm 包只有 Windows x64 制品；
- `--tag` 仍只是 CLI 兼容参数，不触发 npm 下载；
- 发布包中的 README 来自仓库 README；后续发版前应同步更新；
- npm 首次发布时 registry 可能短暂显示 `0.0.0-stage` 占位版本；实际版本 `0.1.0` 随后成为 `latest`。
