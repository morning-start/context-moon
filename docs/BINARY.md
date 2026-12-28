# 二进制安装与使用

这是推荐的用户安装方式，不需要 npm，也不需要 Node.js 来安装或运行 `context-moon` 本身。

## 支持平台

- Windows x64
- Linux x64（glibc 2.34+；在 Ubuntu 22.04 上构建）
- macOS 尚未实测，暂不提供发布制品

## 从哪里下载

从 [GitHub Releases](https://github.com/morning-start/context-moon/releases) 下载对应平台的压缩包：

- `context-moon-v<version>-windows-x64.zip`
- `context-moon-v<version>-linux-x64.tar.gz`
- `SHA256SUMS`（发布时生成，用于校验下载文件）

压缩包里不是只有单个可执行文件，还包含：

- `context-moon` / `context-mode` 两个命令入口
- `.claude-plugin/marketplace.json`
- `hosts/claude-code/`、`hosts/codex/`、`hosts/dsh/`
- `README.md`、`LICENSE`
- 对应平台的 `install.ps1` 或 `install.sh`

宿主安装需要这些资源文件，因此不要只把 exe 单独复制出去使用。

## Windows x64

解压后，在压缩包解出的目录中运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

默认安装到：

```text
%LOCALAPPDATA%\Programs\context-moon
```

安装脚本会把 `bin` 目录加入当前用户的 `PATH`（不需要管理员权限），然后运行：

```powershell
context-moon --version
context-moon setup --list
```

按宿主接入：

```powershell
context-moon setup --repair --agents claude-code --yes
context-moon setup --repair --agents codex --yes
context-moon setup --repair --agents dsh --profile <profile> --yes
```

可选参数：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -InstallDir D:\tools\context-moon
powershell -ExecutionPolicy Bypass -File .\install.ps1 -NoPath
```

## Linux x64

解压后，在压缩包解出的目录中运行：

```bash
bash install.sh
```

默认安装到：

```text
${XDG_DATA_HOME:-$HOME/.local/share}/context-moon
```

安装脚本会把 `bin` 目录加入 `~/.bashrc`、`~/.zshrc` 或 `~/.profile`。重新打开 shell 或执行 `source` 后运行：

```bash
context-moon --version
context-moon setup --list
```

按宿主接入：

```bash
context-moon setup --repair --agents claude-code --yes
context-moon setup --repair --agents codex --yes
context-moon setup --repair --agents dsh --profile <profile> --yes
```

可选环境变量：

```bash
CONTEXT_MOON_INSTALL_DIR="$HOME/tools/context-moon" bash install.sh
CONTEXT_MOON_NO_PATH=1 bash install.sh
```

## 便携使用

如果不想运行安装脚本，也可以把解压后的目录整体加入 `PATH`，然后从任意目录运行。压缩包内的目录本身已经包含二进制和宿主资源：

```powershell
$env:Path = "C:\tools\context-moon-v0.1.0-windows-x64;$env:Path"
context-moon setup --list
```

```bash
export PATH="$HOME/tools/context-moon-v0.1.0-linux-x64:$PATH"
context-moon setup --list
```

便携方式仍然必须把该目录加入宿主进程可见的 `PATH`，因为宿主 hooks 使用 `context-moon` 命令名。不要只复制 `context-moon.exe` 到其他目录：`setup` 需要同级的 `.claude-plugin/` 和 `hosts/`。

## 使用

安装后运行：

```bash
context-moon setup --list
```

查看检测到的宿主；接入某个宿主后，重启 Claude Code、Codex 或 DSH。之后正常使用宿主即可，hooks 和 MCP 会由宿主加载，不需要每次手动运行 `context-moon`。

数据仍位于：

```text
~/.context-mode/projects/<projectKey>/context.db
```

如果之前安装过官方 `context-mode`：

```bash
context-moon migrate --agents claude-code --dry-run
context-moon migrate --agents claude-code --yes
```

## 为什么不是单个 exe

`context-moon` 的 `setup`、`migrate`、`upgrade` 需要读取宿主插件资源。当前发布包把二进制和这些资源一起分发；程序会从安装目录或可执行文件所在目录查找 `.claude-plugin/marketplace.json`，所以安装后可以从任意目录运行 `context-moon setup`。

## 卸载

先移除宿主接入：

```bash
context-moon setup --remove --agents claude-code --yes
context-moon setup --remove --agents codex --yes
context-moon setup --remove --agents dsh --profile <profile> --yes
```

然后删除安装目录，并移除 `PATH` 中对应的 `bin` 路径。

## 与 npm 的关系

二进制发布是推荐渠道。npm 包只作为历史/兼容渠道保留；二进制安装不依赖 npm，也不需要联网下载 Node 依赖。DSH 宿主本身需要 Node.js，这不是 `context-moon` 的额外要求。
