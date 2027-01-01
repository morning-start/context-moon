# Linux 测试

> 状态（2027-01-01）：Linux x86_64 已在 Linux 容器内验证：50 个 native 单元测试、
> C surface ratchet 和 57 项 smoke 检查全部通过；GitHub Actions 使用默认的 Ubuntu 24.04
> 镜像。macOS 未实测。Linux 验证先在独立 `test` 分支完成，并已并入 `master`。

## 范围

测试入口是 `tests/linux/run.sh`，内部调用 POSIX bash 门禁 `tests/moonbit-migration.sh`
（对应 Windows 的 `tests/moonbit-migration.ps1`）。容器镜像由 `tests/linux/Dockerfile` 构建，
GitHub Actions 工作流是 `.github/workflows/linux-test.yml`。工作流在 `test`/`master`
分支的 push、指向这两个分支的 pull request 或手动 `workflow_dispatch` 时运行。

Linux 测试（bash 门禁）包括：

- `moon update`：刷新 MoonBit 包注册表并下载 `moonbitlang/async@0.22.7`；
- `moon run --target native tools/c_surface`：检查 C 文件/行数 ratchet 基线（MoonBit 单一实现，Windows 门禁复用同一工具）；
- `moon check --target native`：类型检查全部 native 包；
- `moon build --target native`：构建仓库内全部 native 包；
- `moon test --target native`：50 个 native 单元测试（Linux 平台）；
- `tests/linux/smoke.py`：57 项进程级检查，覆盖：
  - 真实 daemon 与 Unix-domain socket 启动、健康检查；
  - 单实例 `flock` 锁、第二个 daemon 拒绝、清理退出；
  - run 目录和 socket 权限不含 group/other；
  - MCP 初始化、9 个 `ctx_*` 工具列表、`ctx_index`/`ctx_search`；
  - PostToolUse 替换与 PreToolUse 大文件拒绝；
  - `ctx_execute` 的 shell/python、`NODE_OPTIONS` 清理、`CTX_FILE`、非零退出；
  - POSIX 超时杀整个进程组、background、较大输出的索引与检索；
  - `ctx_batch`；
  - 短命 worker 执行 `ctx_execute` 时 daemon 仍可响应其他请求；
  - CLI 自动拉起 daemon（`spawn_detached`）；
  - 强杀后清理 stale socket；
  - idle 退出。

## 本地运行

在 Linux/WSL 中，可直接运行 bash 门禁（输出 `MOONBIT_MIGRATION_OK`）：

```bash
bash tests/moonbit-migration.sh
```

或运行完整 Linux 测试入口（会先打印环境信息再调用同一门禁，输出 `LINUX_TEST_OK`）：

```bash
bash tests/linux/run.sh
```

使用 Docker：

```bash
docker build -f tests/linux/Dockerfile -t context-moon-linux-test .
bash tests/linux/run-docker.sh
```

Dockerfile 默认为 Ubuntu 24.04。镜像按 `apt-get update`、依赖组、MoonBit 下载、
MoonBit 安装和工具链验证拆成独立层，便于失败后复用缓存。若本地已有其他可用基础镜像，
可以只用 `--build-arg BASE_IMAGE=<镜像>` 覆盖基础镜像，不改测试逻辑。

Windows 上请使用 Git Bash 运行该脚本；如果 `bash` 指向没有 Docker 的 WSL，命令会报
`docker: command not found`。`tests/linux` 下的 shell、Python 与 Dockerfile 已在
`.gitattributes` 中固定为 LF，避免 Windows checkout 的 CRLF 破坏容器内脚本。

## Docker 与 Windows 代理

Docker 容器不会自动继承 Windows 的“系统代理”；镜像拉取由 Docker daemon 负责，
`RUN` 步骤则在容器或 builder 网络中执行。Windows 上常见的 `127.0.0.1:7890`
在容器里指向容器自身，不等于宿主代理。

- 镜像拉取需要给 Docker/Kiri 配置可用的 daemon 代理；
- 容器内构建步骤可以使用 `host.docker.internal:7890`（通过 host-gateway），
  或在本地使用 `--network host`；
- 本仓库的 CI 不依赖代理，使用 GitHub-hosted runner 的 Ubuntu 环境。

## 已知未覆盖

- macOS 未实测；没有 macOS 制品。
- 真实 Claude Code / Codex / DSH 宿主安装、hooks 触发和完整模型回合未在 Linux 上执行；
  Linux 只验证了 `setup --list --json` 和入口层协议。
- Linux 二进制归档和 `install.sh` 已实现；不需要 npm。
- 旧的 `spike/ipc_probe` 是 Windows M0 spike；POSIX 编译只提供占位实现，
  Linux 生产 IPC 走 `core/ipc`，由 `tests/linux` 覆盖。
- 跨用户 peer-credential 拒绝只实现并做了权限检查，未在第二个 Linux 用户下实测。
