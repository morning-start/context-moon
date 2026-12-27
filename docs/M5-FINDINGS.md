# M5 安装/升级：只读 setup 探测

> 日期：2026-12-27。范围：`context-moon setup --list` / `--dry-run` / `--json` / `--agents`；不修改宿主配置，不实现 apply/remove/repair/upgrade/`ctx_upgrade`。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `cmd/context-moon/setup.mbt` | 四个一等宿主的元数据、配置路径探测、`--list`/`--dry-run` 的 human/JSON 输出、`--agents` 过滤、只读错误路径 |
| `cmd/context-moon/stdio_stub.c` | 读取文本文件与列出目录的跨平台只读 CLI stub |
| `cmd/context-moon/main.mbt`、`runner.mbt`、`cli.mbt` | 分发 `setup`；help 增加 setup 入口 |
| `tests/m5-setup.ps1` | fixture home 下的 list/dry-run/filter/错误/只读不变检查；输出 `M5_SETUP_OK` |

## 2. 探测约定

- 默认 home：`CONTEXT_MOON_SETUP_HOME`（测试/隔离用）→ `USERPROFILE` → `HOME` → `.`。
- `claude-code`：`~/.claude.json`、`~/.claude/settings.json`、`~/.claude/plugins/installed_plugins.json`。
- `codex`：`~/.codex/config.toml`、`~/.codex/hooks.json`、`~/.codex/plugins/installed_plugins.json`。
- `pi`：`~/.pi/agent/settings.json`、`~/.pi/settings.json`、`~/.pi/agent/packages.json`、`~/.pi/agent/packages/context-mode/package.json`、`~/.pi/agent/packages/context-moon/package.json`。
- `dsh`：枚举 `~/.dsh/profiles/*/` 下的 `package.json`、`cordis.patch.yml`、`cordis.yml`。
- 每个已存在文件只在文本层扫描：包含 `context-moon` 记为 `current`；包含 `context-mode` 且不含 `context-moon` 记为 `legacy`。`mentionsContextMode` 始终报告是否出现 `context-mode`。
- 只读模式包括：`setup --list [--json]`、`setup --dry-run [--json]`。不带 `--list`/`--dry-run` 的 `setup`（包括 `setup --json`、`--yes`）明确报 apply 未实现并退出 2；不写任何文件。

## 3. Gate 与证据

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-setup.ps1   # M5_SETUP_OK
```

2026-12-27 本地结果：`tests/m5-setup.ps1` 通过，覆盖四个宿主列表、JSON 形状、legacy/current 检测、DSH 多 profile 聚合、`--agents` 过滤、未知 agent 退出 2、apply 拒绝写入、help、空 home，以及操作前后文件树 hash 一致。

## 4. 限制 / 下一步

- 当前只做文本标记探测，不解析 JSON/TOML/YAML；同一文件同时有 `context-mode` 与 `context-moon` 时只报 `mentionsContextMode=true`，不把它算作 legacy，避免把本项目自己的 `context-mode` 身份误报为旧安装。
- 尚未实现 `setup` 的 apply/remove/repair、`--print`、`--json` 应用结果、`upgrade` CLI 和 `ctx_upgrade` 工具；也尚未改写任何宿主配置或安装副本。
- Pi 的安装目录/包清单在不同版本间可能变化，上述路径需要真实 Pi 安装验证；Claude/Codex 的 plugin marketplace 状态文件也需真实安装验证。
- 下一项：在只读探测稳定后，先实现一个有回滚的 apply/repair 路径（从 DSH 或 Claude 其中一个宿主开始），再扩展 `ctx_upgrade`。
- 相关前置已落地：根 `.claude-plugin/marketplace.json` 与 `tests/m5-claude-install-sandbox.ps1` 已在隔离 `CLAUDE_CONFIG_DIR` 下验证 Claude Code marketplace add/install/uninstall/remove；下一步可在此路径上实现 `setup` 的 apply/repair 与回滚。
