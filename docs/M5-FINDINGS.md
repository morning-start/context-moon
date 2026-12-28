# M5 安装/升级：只读探测、宿主 apply/remove、显式迁移与升级

> 日期：2026-12-27。范围：`setup --list`/`--dry-run`/`--json`/`--agents`/`--print`；Claude Code/Codex 的 `--repair`/`--remove`；DSH 按 `--profile` 的 bundle 安装/移除；仅由用户显式执行的 `migrate` 旧条目替换；`upgrade` 从本地源刷新安装；`ctx_upgrade` 工具的升级/卸载与数据删除。Pi 支持已移除。

## 1. 已落地

| 路径 | 内容 |
|---|---|
| `cmd/context-moon/setup.mbt` | 三宿主配置探测、`--list`/`--dry-run` human/JSON、`--agents` 过滤、`--profile`、apply/remove 参数校验；遵守 `CLAUDE_CONFIG_DIR`/`CODEX_HOME`/`DSH_HOME` |
| `cmd/context-moon/setup_apply.mbt` | Claude Code apply/remove：调用本机 `claude` CLI、marketplace/plugin 状态检查、失败回滚、配置备份/恢复；带 host 的 JSON/文本报告 |
| `cmd/context-moon/setup_other.mbt` | Codex apply/remove/旧条目清理；DSH profile bundle apply/remove；通用备份恢复、`.cmd` 调用包装 |
| `cmd/context-moon/migrate.mbt` | 显式迁移：Claude Code/Codex 旧 marketplace/plugin、旧 hook 与旧 MCP 条目；DSH 旧 `context-mode` package；预览/替换/校验 |
| `cmd/context-moon/setup_print.mbt` | `setup --print <id>` 手动步骤生成：Claude/Codex/DSH 的本机命令与 JSON steps；只读 |
| `cmd/context-moon/upgrade.mbt` | `upgrade` CLI：从当前本地源安装/更新 Claude/Codex/DSH 宿主接入；JSON/human 报告、dry-run、失败回滚；不下载 npm 包 |
| `core/tools/upgrade_tool.mbt` | `ctx_upgrade` 工具：调用本机 `context-moon upgrade`/`setup --remove`，输出升级/卸载表；`mode=uninstall` 时支持 `confirmDelete` 清除项目数据 |
| `cmd/context-moon/stdio_stub.c` | 仅保留 stdin TTY 探测；文本/目录/备份文件操作已移到 `cli_fs.mbt` 的 `@fs` 封装 |
| `cmd/context-moon/main.mbt`、`runner.mbt`、`cli.mbt` | 分发 `setup`/`migrate`/`upgrade`；help 增加相应入口 |
| `hosts/claude-code/.codex-plugin/` | 统一安装包中的 Codex manifest/hooks/MCP；根 `.claude-plugin/marketplace.json` 的 source 因此同时支持 Claude Code 与 Codex |
| `tests/m5-setup.ps1` | fixture home 下的 list/dry-run/filter/错误/只读不变检查 → `M5_SETUP_OK` |
| `tests/m5-setup-apply.ps1` | 临时 `CLAUDE_CONFIG_DIR` 下 repair/幂等/remove/失败回滚/参数校验 → `M5_SETUP_APPLY_OK` |
| `tests/m5-migrate.ps1` | 隔离 `CLAUDE_CONFIG_DIR` 下 preview/guard/旧 hook+MCP 清理/旧 marketplace 替换/幂等/真实配置不变 → `M5_MIGRATE_OK` |
| `tests/m5-codex-setup.ps1` | 隔离 `CODEX_HOME` 下 Codex 手动旧条目迁移、旧 marketplace/plugin 迁移、repair/remove 幂等、真实配置不变 → `M5_CODEX_SETUP_OK` |
| `tests/m5-dsh-setup.ps1` | 隔离 `DSH_HOME` 下 DSH profile 安装/移除、bundle 组合、旧 package 迁移、provider guard、真实 profile 不变 → `M5_DSH_SETUP_OK` |
| `tests/m5-upgrade.ps1` | `setup --print` 三宿主/冲突/只读；隔离 home 下 `upgrade` 安装与再次更新 Claude/Codex/DSH；`ctx_upgrade` 工具升级、卸载、确认删除项目数据 → `M5_UPGRADE_OK` |

## 2. 探测与 apply 约定

- 默认 home：`CONTEXT_MOON_SETUP_HOME`（测试/隔离用）→ `USERPROFILE` → `HOME` → `.`。
- `claude-code`：默认 `~/.claude.json`、`~/.claude/settings.json`、`~/.claude/plugins/installed_plugins.json`；`CLAUDE_CONFIG_DIR` 存在时改读该目录下的对应文件。
- `codex`：`CODEX_HOME` 或 `~/.codex` 下的 `config.toml`、`hooks.json`、`plugins/installed_plugins.json`。
- `dsh`：`DSH_HOME` 或 `~/.dsh` 下枚举 `profiles/*/package.json`、`cordis.patch.yml`、`cordis.yml`。
- 文本扫描：包含 `context-moon` 记为 `current`；包含 `context-mode` 且不含 `context-moon` 记为 `legacy`；`mentionsContextMode` 始终报告 `context-mode` 出现。
- `setup --repair --agents claude-code --yes [--json]`（`--apply` 是别名）：
  - 目标配置目录为 `CLAUDE_CONFIG_DIR` 或 `~/.claude`；市场根目录为当前仓库根，必须存在 `.claude-plugin/marketplace.json`。
  - 已安装 `context-mode@context-mode` 时幂等 no-op；已有同名 marketplace 但指向别处时拒绝替换。
  - 添加本地 marketplace，再执行 `claude plugin install context-mode@context-mode --json -y`，并回读 plugin list 确认。
  - 失败时执行逆向 CLI 操作，并恢复配置备份。
- `setup --repair --agents codex --yes [--json]`：
  - 使用本机 `codex plugin marketplace add` / `codex plugin add context-mode@context-mode --json`；必须从本仓库根运行，且 `hosts/claude-code/.codex-plugin/plugin.json` 存在。
  - Codex 会从市场 source 目录中的 `.codex-plugin` 读取 manifest；统一包当前放在 `hosts/claude-code/`，因此 Codex MCP 应为 `context-moon mcp --agent codex`，而不是 Claude 的 `--agent claude-code`。
  - 已安装插件必须是本仓库 `hosts/claude-code` 的 source；否则提示先运行 `migrate --agents codex --yes`。
  - 回读 `codex plugin list --json`、`codex plugin marketplace list --json` 和 `codex mcp list --json` 校验 source、marketplace 和 MCP agent。
  - 失败时反向移除 CLI 状态并恢复 `config.toml`/`hooks.json`/插件登记备份。
- `setup --repair --agents dsh --profile <name> --yes [--json]`：
  - `--profile` 必须是已存在的简单 profile 名（拒绝路径分隔符/`..`）；不能借 setup 隐式创建 profile。
  - 通过 `dsh plugin --profile <name> add <repo>/hosts/dsh` 安装 `@context-moon/dsh-plugin`，并检查 profile `package.json` 的 dependency 与 `dsh.profile.bundles`。
- profile 中存在 `context-mode` dependency/bundle 时以 `legacy-entries` 拒绝并提示先运行 `migrate --agents dsh --profile <name> --yes`；存在 `dsh-context-enhance` provider 时也拒绝，且 `migrate` 不会自动改写该外部 provider 路线。
  - 失败时反向移除 bundle 并恢复 profile 的 `package.json`、`cordis.patch.yml`、`cordis.yml`、`pnpm-lock.yaml` 备份。
- `setup --remove` 对 Claude Code/Codex 只移除指向当前仓库的 marketplace/plugin；对 DSH 只移除当前 profile 中的 `@context-moon/dsh-plugin`；不存在时幂等 `already-absent`。
- apply/remove 强制要求 `--yes` 和显式 agent（Claude/Codex/DSH）；Pi 已从支持宿主中移除。DSH 必须带 `--profile`；`--profile` 对其他 agent 无效。`--json` 输出包含 `command`、`mode`、`host`、`ok`、`outcome`、`steps`、`error`。

## 3. 显式迁移命令

- `migrate --agents <claude-code|codex> [--dry-run] [--yes] [--json]`，以及 `migrate --agents dsh --profile <name> [--dry-run] [--yes] [--json]`，是本项目新增的**专用迁移命令**；`setup --repair` 不自动替换旧条目。DSH 必须显式带 `--profile`。
- 不带 `--yes`（或显式 `--dry-run`）只预览；`--yes` 才应用，且必须显式指定单个 agent。预览不写配置，但会调用 `claude`/`codex` CLI 读取状态。
- 若存在旧 hook/MCP 条目而用户只运行 `setup --repair`，命令以 `legacy-entries` 失败并提示先运行 `migrate`；marketplace 指向别处时也提示用 `migrate`。
- Claude Code 迁移范围：
  - 旧 `context-mode` marketplace/plugin；
  - `settings.json`、`settings.local.json`、`.claude.json` 的 `hooks` 下 command 含 `context-mode` 且不含 `context-moon` 的旧 hook 对象；
  - 上述文件顶层 `mcpServers.context-mode` 中 command/args 仍指向旧 `context-mode` 的条目。
- Codex 迁移范围：
  - 旧 `context-mode` marketplace/plugin；判断依据是 marketplace 路径和已安装插件 source，不仅看文本；
  - `config.toml` 中 header 指向 `mcp_servers` + `context-mode` 且块内容不含 `context-moon` 的旧 MCP table（含子 table）；
  - `hooks.json` 中 command 含 `context-mode` 且不含 `context-moon` 的旧 hook 对象。
- DSH 迁移范围：
  - profile `package.json` dependencies 中的旧 `context-mode` key，以及 `dsh.profile.bundles` 中的旧 `context-mode`；
  - 通过 `dsh plugin --profile <name> remove context-mode` 移除，再按需添加本仓库 `hosts/dsh` bundle；
  - 若存在 `dsh-context-enhance`（独立 Provider 路线），`migrate` 拒绝执行并提示人工处理。
- 只删除明确的旧条目；用户自己的 hooks、其他 MCP server、无关设置保留。解析失败（含无法解析的 JSON/JSONC）在写文件前中止；支持 UTF-8 BOM。
- 写入前备份配置；成功后回读 plugin/marketplace 并再次扫描确认旧条目已清空。结果包含 `preview`、`migrated`、`already-migrated`、`no-legacy`、`rolled-back`。
- DSH 的 `dsh-context-enhance` Provider 路线不由 `migrate` 改写；`setup` 会拒绝含旧 DSH provider 的 profile。Pi 支持已移除。

## 4. 升级、工具与手动步骤

- `upgrade [--agents <ids>] [--profile <name>] [--dry-run] [--yes] [--json]`：
  - 升级**本项目在当前本地源的宿主安装**，不下载 npm 包；`--tag` 被接受但不触发下载，输出中明确标记。
  - 从 cwd 及其祖先、`CONTEXT_MOON_ROOT`、`CONTEXT_MOON_BIN`/`CONTEXT_MODE_BIN`、PATH 上的二进制路径逐级查找含 `.claude-plugin/marketplace.json` 的仓库根，因此从其他工作目录调用也可用。
  - 默认自动选择已探测到的 Claude Code/Codex；DSH 必须显式 `--agents dsh --profile <name>` 或单独传 `--profile`。
  - Claude Code：已有本仓库 marketplace/plugin 时调用 `claude plugin update`；未安装时安装；旧的 `context-mode` marketplace 或旧 hook/MCP 条目会以 `legacy-entries` 拒绝，要求先执行显式 `migrate`。
  - Codex：通过 `codex plugin add` 再次注册以刷新已安装插件；旧条目/旧 marketplace/非本仓库 source 拒绝；回读 source、marketplace 与 MCP。
  - DSH：通过 `dsh plugin --profile <name> add <repo>/hosts/dsh` 刷新 bundle；旧 `context-mode` package 与 provider 路线拒绝。
  - 首次应用前备份相关宿主配置；失败时回滚本次新建的 plugin/marketplace/bundle 并恢复备份。`--dry-run` 不写入宿主配置。
  - `--json` 输出 `{command, version, dryRun, ok, outcome, tag, agents[], error}`，每个 agent 含 `id/ok/outcome/steps/error`。
- `ctx_upgrade` 输入为 `{mode?: "upgrade"|"uninstall", confirmDelete?: boolean}`；未知字段拒绝。
  - 默认 `mode=upgrade`：调用本机 `context-moon upgrade --agents <当前 agent> --yes --json`，返回 `Area/Before/After` 表与 `restart needed`。
  - `mode=uninstall`：调用 `context-moon setup --remove --agents <当前 agent> --yes --json`；未指定 `confirmDelete` 时保留项目数据，指定 `true` 时清除当前项目数据。
  - 二进制通过 `CONTEXT_MOON_BIN`/`CONTEXT_MODE_BIN` 或 PATH 查找；DSH 需要 `CONTEXT_MOON_DSH_PROFILE`/`DSH_PROFILE`。
- `setup --print <id>`：只读生成 Claude Code/Codex/DSH 的手动安装命令与校验命令；`--json` 返回 `{command:"setup", print:{agent, steps, verify}}`。`--print` 与 `--list`/`--remove`/`--repair`/`--dry-run`/`--agents` 冲突。
- 工具面现在共 9 个，顺序对齐上游：`ctx_execute`、`ctx_batch`、`ctx_index`、`ctx_search`、`ctx_resume`、`ctx_stats`、`ctx_doctor`、`ctx_upgrade`、`ctx_purge`；DSH 伴生插件也注册这 9 个。

## 5. Gate 与证据

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-setup.ps1         # M5_SETUP_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-setup-apply.ps1   # M5_SETUP_APPLY_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-migrate.ps1       # M5_MIGRATE_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-codex-setup.ps1   # M5_CODEX_SETUP_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-dsh-setup.ps1     # M5_DSH_SETUP_OK
powershell -NoProfile -ExecutionPolicy Bypass -File tests\m5-upgrade.ps1       # M5_UPGRADE_OK
```

2026-12-27 本地结果：

- Claude Code 2.1.358：前三个 gate 通过，覆盖 repair/remove/幂等、旧条目 guard、旧 hook/顶层旧 MCP server 清理、旧 marketplace/plugin 版本替换、真实 `~/.claude` 与 `~/.claude.json` 不变。
- Codex CLI 0.180.0：`m5-codex-setup.ps1` 通过，覆盖手动旧 MCP table 与 hooks 清理、旧插件/marketplace 版本替换、统一包 `.codex-plugin` 安装、`codex mcp list` 的 `--agent codex`、repair/remove 幂等、真实 `~/.codex` 关键配置 hash 不变。
- DSH CLI 0.3.0-rc.5：`m5-dsh-setup.ps1` 通过，覆盖隔离 profile 创建、`dsh plugin add/remove` 安装/移除、bundle 组合、旧 `context-mode` package 迁移、provider guard、缺失 profile 保护、真实 DSH profile 未创建。
- `m5-upgrade.ps1` 通过：隔离环境下的 `setup --print`、Claude/Codex/DSH 升级安装/再次刷新、无 `--yes`/缺 `--profile`/Pi 已移除 guard，以及 `ctx_upgrade` 工具（升级、卸载保留数据、确认删除、非法 mode）。

## 6. 限制 / 下一步

- `upgrade` 只刷新当前本地源，不会从网络下载或替换二进制本身；真正的发布升级需要先完成打包/分发策略。
- `setup`/`migrate`/`setup --print` 仍假定从包含本仓库插件的目录运行；`upgrade`/`ctx_upgrade` 会按 cwd、环境变量和 PATH 上的二进制路径查找源根，但打包发行后的正式目录布局仍待设计。DSH 的 profile 目前需由环境变量提供。
- Pi 支持已从本项目移除，不再作为后续项。
- DSH 仅支持伴生 bundle 与旧 `context-mode` package 迁移；`dsh-context-enhance` Provider 路线的迁移尚未实现，setup/migrate 会拒绝旧 provider 依赖，需要人工停用/移除。DSH profile 必须预先存在。
- Codex 插件 hook 的信任状态未由 setup 写入；Codex 可能要求用户通过 `/hooks` 或重启后信任插件 hooks。现有 gate 验证 plugin、marketplace、MCP 注册，不包含完整模型回合或 hook 实际触发。
- apply/migrate/setup --print 假定从包含 `.claude-plugin/marketplace.json` 的仓库根运行；upgrade/ctx_upgrade 已支持源根查找，但打包发行后如何定位插件目录仍需解决。Codex 本地 marketplace 仍依赖 Git 仓库（上游行为）。
- 只读探测只做文本标记，不解析 JSON/TOML/YAML；同一文件同时包含 `context-mode` 与 `context-moon` 时只报 `mentionsContextMode`，不精确判定旧条目。`migrate` 的清理只针对上述已知结构；项目级 MCP、内联 TOML、自定义包装脚本和未知旧条目不会被改写，需人工检查。
- `migrate` 预览会调用宿主 CLI 读取状态；首次运行时 Claude/Codex 可能初始化自己的配置元数据。迁移回滚后旧 plugin/marketplace 缓存不保证自动恢复。
- 真实用户 profile 的安装/升级与完整模型回合仍未执行；现有验证都在隔离 `CLAUDE_CONFIG_DIR`/`CODEX_HOME`/`DSH_HOME` 中进行。

## 7. npm 发布与 trusted publishing

- 已创建 GitHub 仓库 `morning-start/context-moon`，并发布 `context-moon@0.1.0`（Windows x64 预览）。
- npm 包提供 `context-moon` / `context-mode` 两个薄 Node launcher，内部启动包内原生 exe；包内带 Claude Code/Codex/DSH 宿主资源。
- 已配置 npm trusted publishing：包 `context-moon`，仓库 `morning-start/context-moon`，workflow `npm-publish.yml`，权限 `createPackage`/`createStagedPackage`。
- 后续发布由 `.github/workflows/npm-publish.yml` 在 `v*` tag 或手动触发时完成；版本已存在时跳过。
- 构建、发布和限制说明见 [NPM.md](NPM.md)。当前只有 Windows x64 制品；Linux/macOS 尚未发布。
