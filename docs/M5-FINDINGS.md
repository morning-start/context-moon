# M5 安装/升级：只读探测与 Claude Code apply

> 日期：2026-12-27。范围：`setup --list`/`--dry-run`/`--json`/`--agents` 的只读探测；以及 `--repair`/`--remove` 的 Claude Code 隔离安装路径。`upgrade`/`ctx_upgrade`、其他宿主 apply 尚未实现。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `cmd/context-moon/setup.mbt` | 四宿主配置探测、`--list`/`--dry-run` human/JSON、`--agents` 过滤、apply/remove 参数校验 |
| `cmd/context-moon/setup_apply.mbt` | Claude Code apply/remove：调用本机 `claude` CLI、marketplace/plugin 状态检查、失败回滚、配置备份/恢复 |
| `cmd/context-moon/stdio_stub.c` | 读取文本、列出目录、写/删除备份文件的跨平台 CLI stub |
| `cmd/context-moon/main.mbt`、`runner.mbt`、`cli.mbt` | 分发 `setup`；help 增加 setup 入口 |
| `tests/m5-setup.ps1` | fixture home 下的 list/dry-run/filter/错误/只读不变检查 → `M5_SETUP_OK` |
| `tests/m5-setup-apply.ps1` | 临时 `CLAUDE_CONFIG_DIR` 下 repair/幂等/remove/失败回滚/参数校验 → `M5_SETUP_APPLY_OK` |

## 2. 探测与 apply 约定

- 默认 home：`CONTEXT_MOON_SETUP_HOME`（测试/隔离用）→ `USERPROFILE` → `HOME` → `.`；Claude 探测在 `CLAUDE_CONFIG_DIR` 存在时改用它。
- `claude-code`：默认 `~/.claude.json`、`~/.claude/settings.json`、`~/.claude/plugins/installed_plugins.json`；设置 `CLAUDE_CONFIG_DIR` 时改读该目录下的 `.claude.json`、`settings.json`、`plugins/installed_plugins.json`。
- `codex`：`~/.codex/config.toml`、`~/.codex/hooks.json`、`~/.codex/plugins/installed_plugins.json`。
- `pi`：`~/.pi/agent/settings.json`、`~/.pi/settings.json`、`~/.pi/agent/packages.json`、`~/.pi/agent/packages/context-mode/package.json`、`~/.pi/agent/packages/context-moon/package.json`。
- `dsh`：枚举 `~/.dsh/profiles/*/` 下的 `package.json`、`cordis.patch.yml`、`cordis.yml`。
- 文本扫描：包含 `context-moon` 记为 `current`；包含 `context-mode` 且不含 `context-moon` 记为 `legacy`；`mentionsContextMode` 始终报告 `context-mode` 出现。
- `setup --repair --agents claude-code --yes [--json]`（`--apply` 是别名）：
  - 目标配置目录为 `CLAUDE_CONFIG_DIR` 或 `~/.claude`；市场根目录为当前仓库根，必须存在 `.claude-plugin/marketplace.json`。
  - 已安装 `context-mode@context-mode` 时幂等 no-op；已有同名 marketplace 但指向别处时拒绝替换。
  - 添加本地 marketplace，再执行 `claude plugin install context-mode@context-mode --json -y`，并回读 plugin list 确认。
  - 失败时执行逆向 CLI 操作，并恢复 `settings.json`、`.claude.json`、`settings.local.json`、`plugins/installed_plugins.json`、`plugins/known_marketplaces.json` 的内容。
- `setup --remove --agents claude-code --yes [--json]`：只移除指向当前仓库的本地 marketplace 与 `context-mode@context-mode`；不存在时幂等 `already-absent`；失败时恢复配置备份。
- apply/remove 目前强制要求 `--yes` 和显式 `--agents claude-code`；其他宿主仍只支持只读探测。`--json` 输出包含 `command`、`mode`、`host`、`ok`、`outcome`、`steps`、`error`。

## 3. Gate 与证据

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-setup.ps1         # M5_SETUP_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-setup-apply.ps1   # M5_SETUP_APPLY_OK
```

2026-12-27 本地结果：`tests/m5-setup.ps1` 保持通过（只读探测/无写入）；新增 `tests/m5-setup-apply.ps1` 通过，覆盖：repair 安装 marketplace+plugin、幂等 repair、remove 清空插件/市场、幂等 remove、缺 `--yes`/错误宿主/缺 `--agents` 的参数拒绝、坏 marketplace 导致的失败回滚，以及真实 `~/.claude` 顶层与关键文件 hash 不变。Claude Code 版本 2.1.358。

## 4. 限制 / 下一步

- apply/remove 目前只支持 `claude-code`；DSH、Codex、Pi 的 apply/rollback 尚未实现。
- apply 假定从包含 `.claude-plugin/marketplace.json` 的仓库根运行；打包发行后如何定位本地 marketplace/插件目录仍需在发行方案里解决。
- 只读探测只做文本标记，不解析 JSON/TOML/YAML；同一文件同时包含 `context-mode` 与 `context-moon` 时只报 `mentionsContextMode`，不精确判定旧条目。
- 尚未实现 `--print`、旧 context-mode 条目替换、`upgrade` CLI 和 `ctx_upgrade` 工具；Claude 的 `plugin uninstall` 会留下 `.orphaned_at` 缓存，失败回滚也可能留下未被引用的缓存文件。
- 真实用户 profile 的安装/升级与完整模型回合仍未执行；现有验证都在隔离 `CLAUDE_CONFIG_DIR` 中进行。
