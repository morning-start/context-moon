# cmd/context-moon — 双名入口最小验证（M0 任务 7）

本目录是 `context-moon` CLI 的最小起点，也是 M0 的 gate：**同一份实现、同一个二进制**，
以 `context-moon` 和 `context-mode` 两个名字启动时行为一致。

只覆盖 M0 的入口验证，不是完整 CLI；完整兼容面见 [docs/COMPATIBILITY.md](../../docs/COMPATIBILITY.md)
与 [docs/CONTRACTS.md](../../docs/CONTRACTS.md)。

## 文件

| 文件 | 作用 |
| --- | --- |
| `moon.pkg` | `pkgtype(kind: "executable")`、`supported_targets = "native"`；只依赖 `moonbitlang/core/env` |
| `cli.mbt` | 纯 CLI 逻辑：参数解析、help/version 文本、退出码、`argv[0]` 取名；`evaluate(argv)` 返回 `Outcome{code, stdout, stderr}` |
| `main.mbt` | 极薄入口：调用 `evaluate(@env.args())`，输出到 stdout/stderr，非零时 `exit(code)` |
| `cli_wbtest.mbt` | 8 个白盒测试：各参数形态、未知参数、`argv[0]` 无关性、名字提取 |
| `gate.ps1` | 可重复 gate：构建、复制出第二个名字、运行两个 exe 并断言输出/退出码一致 |
| `pkg.generated.mbti` | `moon info` 生成 |

## 当前支持的调用

| 调用 | 行为 | 退出码 |
| --- | --- | --- |
| `<exe>`（无参数） | 打印 help 到 stdout | 0 |
| `<exe> -h` / `--help` / `help` | 打印 help 到 stdout | 0 |
| `<exe> -v` / `--version` / `version` | 打印稳定版本串 `context-moon 0.1.0` | 0 |
| `<exe> --invoked-name` | 诊断：打印 `argv[0]` 原文和不带 `.exe` 的文件名 | 0 |
| 未知参数、或已知参数后跟多余参数 | 向 stderr 打印 `error: unknown argument '<arg>'` + help | 2 |

退出码按 `docs/CONTRACTS.md` 的约定：`0` 成功、`2` 用法错误。help/version 只写 stdout，
用法错误只写 stderr（stdout 为空）。当前一次只接受一个参数，`help <command>` 尚未实现。

## M0 的双名分发方式：同一二进制的副本

Windows 下构建产物是：

```text
_build\native\debug\build\cmd\context-moon\context-moon.exe
```

把 `context-moon.exe` 复制为同目录下的 `context-mode.exe`，就得到两个可执行名：

```powershell
Copy-Item -Force `
  _build\native\debug\build\cmd\context-moon\context-moon.exe `
  _build\native\debug\build\cmd\context-moon\context-mode.exe
```

- 没有第二套实现、没有第二份 MoonBit 源码、没有按名字分叉的代码路径；两个文件名指向
  字节完全相同的 exe（gate 用 SHA-256 断言）。
- 两个名字的 `--version`、`--help`、无参数、未知参数输出与退出码逐字节相同。
  为了这一点，help/version 文本固定使用规范名 `context-moon`，**不**把实际调用名写进 help。
- 这是 M0 的验证方式，不是最终安装方案。M5 再做安装别名/硬链接/小包装、PATH 安装、
  与已有 `context-mode` 命令的冲突检测和替换、npm launcher/shim 等；本目录不安装任何东西，
  不改宿主配置，也不接管 PATH。

### `argv[0]` 实测（可选项目）

`@env.args()[0]` 在 Windows native 目标下稳定可用，拿到的是实际调用路径，例如：

```text
context-moon.exe --invoked-name → invoked-name: context-moon
context-mode.exe --invoked-name → invoked-name: context-mode
```

`executable_name()` 会拆分 `\` 和 `/`、去掉末尾 `.exe`（大小写不敏感），所以诊断输出只显示
`context-moon` / `context-mode`。之所以只放在 `--invoked-name` 诊断开关、不放进 `--help`：
两个名字的 help 必须保持一致（drop-in 替代要求输出一致），放进 help 会让 gate 的输出一致性断言失效。
后续 CLI 若需要按 `argv[0]` 分派，可以直接复用这个取名函数；目前两条名字的行为完全一致，无需分派。

## 构建、测试与 gate

```powershell
# 只构建这个包（gate 使用同一条命令）
moon build --target native cmd/context-moon

# 单元测试：8 passed
moon test cmd/context-moon --target native

# 可重复 gate（构建 + 复制第二个名字 + 双名断言）；加 -SkipBuild 跳过构建
powershell -NoProfile -ExecutionPolicy Bypass -File cmd\context-moon\gate.ps1
```

gate 依次验证：

1. 构建 `cmd/context-moon`，产物存在。
2. 复制 `context-moon.exe` → `context-mode.exe`，断言两者 SHA-256 相同。
3. 两个名字分别运行 `--version`、`-v`、`version`：退出码 0、stdout 相同、stderr 为空、
   版本串精确为 `context-moon 0.1.0`。
4. 两个名字分别运行 `--help`、`-h`、`help` 和无参数：退出码 0、stdout 相同且等于 help 文本。
5. 两个名字分别运行未知参数 `--no-such-option`、以及 `--version extra`：退出码 2、
   stdout 为空、stderr 相同并包含错误行和 usage。
6. 两个名字分别运行 `--invoked-name`：退出码 0，分别报告 `context-moon` / `context-mode`。

成功时最后一行输出：

```text
GATE_OK dual-name version=context-moon 0.1.0 sha256=<两个 exe 相同的 SHA-256>
```

失败时最后一行是 `GATE_FAILED failures=N` 并以 1 退出。gate 的输出会打印两个名字每次调用的
实际 stdout/stderr 和退出码，便于直接核对。

## 未做 / 未验证 / 已知限制

- 只验证了 Windows + `native` 目标；没有验证 Unix 上的符号链接/硬链接，也没有验证 `.cmd`/`.bat` 包装器。
- 双名验证用的是**普通文件副本**，不是硬链接或符号链接：重新构建 `context-moon.exe` 后必须重新复制
  `context-mode.exe`（gate 每次都会重新复制并校验哈希）。
- 当前只是 M0 CLI 子集：没有 `server`/`mcp`/`hook`/`doctor`/`daemon`，没有“stdin 非 TTY 启动 MCP”语义；
  无参数总是打印 help。完整入口分派在 M1 实现。
- `help <command>`（按 docs/CONTRACTS.md 的 `help [command]`）尚未实现，多余参数一律按用法错误处理；
  不支持 `--` 结束符、组合短参数、多个参数。
- `VERSION` 目前是本包常量，与 `moon.mod` 的 `version = "0.1.0"` 手工保持一致；M0 不允许改
  `moon.mod`/新增依赖，等 M1 的共享版本源再统一。
- `@env.args()[0]` 只实测了直接运行 exe（PowerShell 传入绝对路径）；经 PATH 查找、快捷方式、
  包装器或符号链接启动时 `argv[0]` 由启动方决定，未验证。
- `gate.ps1` 用 `ProcessStartInfo.Arguments` 以空格拼接参数，只用于本 gate 的无空格参数；
  它不是通用启动器。
