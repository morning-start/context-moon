# npm 发布

当前发布物：`context-moon@0.1.0`（Windows x64 预览）。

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

当前包只支持 `win32` / `x64`；Linux 原生路径已由 [`LINUX-TEST.md`](LINUX-TEST.md) 记录的测试验证，
但 Linux/macOS 原生制品尚未发布，macOS 也未实测。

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

首次 `0.1.0` 已手动发布；后续版本由 `.github/workflows/npm-publish.yml` 在 `v*` tag 或手动触发时发布。
workflow 使用 npm trusted publishing（OIDC），不需要在 GitHub 保存 npm token。已为仓库
`morning-start/context-moon` 配置 trusted publisher：

- 包：`context-moon`
- workflow：`npm-publish.yml`
- 权限：`createPackage`、`createStagedPackage`

tag 与 `package.json` 版本不一致时 workflow 会失败。若该版本已存在于 npm，会跳过重复发布。
`v0.1.0` tag 已创建，workflow 验证了包内容并正确跳过已发布的 `0.1.0`。

## 已知限制

- 当前只有 Windows x64 制品；
- `--tag` 仍只是 CLI 兼容参数，不触发 npm 下载；
- 发布包中的 README 来自仓库 README；后续发版前应同步更新；
- npm 首次发布时 registry 可能短暂显示 `0.0.0-stage` 占位版本；实际版本 `0.1.0` 随后成为 `latest`。
