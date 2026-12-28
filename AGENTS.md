# Project Agents.md Guide

This is a [MoonBit](https://docs.moonbitlang.com) project.

## Project instructions (read first)

本仓库的 M0–M2 已完成，M3 主链路已实现并通过本地 gate，M4 的执行工具已实现基础版，M5 尚未完成（`setup`/`migrate`/`upgrade`、`ctx_upgrade` 与 Claude Code/Codex/DSH 的宿主安装已落地；Pi 支持已移除；DSH 外部 provider 迁移未实现）。用户安装使用二进制发布（Windows x64 / Linux x64，见 `docs/BINARY.md`），不需要 npm；npm `context-moon@0.1.0` 只作为历史/兼容渠道保留。Linux 原生 IPC/daemon/执行路径已通过 `tests/linux` 与 GitHub Actions `Linux test` 验证；macOS 未实测。
动手前先读 [`docs/README.md`](docs/README.md)，并按 [`docs/IMPLEMENTATION.md`](docs/IMPLEMENTATION.md)
的里程碑推进：

- 定位是 Context Mode 的完整替代：用 `context-moon` 和 `context-mode` 两个名字调用均可，
  外部数据、工具和 CLI 约定沿用上游；兼容面见 `docs/COMPATIBILITY.md`。
- 目标/边界见 `docs/GOALS.md`；共享数据与上游 schema 兼容见 `docs/STORAGE.md`。
- 数据根目录固定为 `~/.context-mode`，与上游共用 `projects/<projectKey>/context.db`；
  不要另建私有数据库或私有表（兼容上游 `CONTEXT_MODE_DATA_DIR`，测试也用它隔离）。
- 引擎用 MoonBit 原生目标实现（`moon.mod` 的 `preferred_target = "native"`）；
  不引入 Node 运行时依赖。宿主侧只做薄入口。
- 参考上游 `mksglu/context-mode` 只用于核对行为/数据契约；上游是 ELv2，本仓库是 Apache-2.0，
  **不得复制或改写其代码/文档文本**。
- 文档与实现冲突时先修文档；契约、阈值、工具名和 schema 基线必须单一来源。
- 本仓库的 DSH 伴生插件在 `hosts/dsh/`，不依赖 `dsh-context-enhance`；也不写 forge 的会话历史/记忆数据。

You can browse and install extra skills here:
<https://github.com/moonbitlang/skills>

## Project Structure

- MoonBit packages are organized per directory; each directory contains a
  `moon.pkg` file listing its dependencies. Each package has its files and
  blackbox test files (ending in `_test.mbt`) and whitebox test files (ending in
  `_wbtest.mbt`).

- In the toplevel directory, there is a `moon.mod` file listing module
  metadata.

## Coding convention

- MoonBit code is organized in block style, each block is separated by `///|`,
  the order of each block is irrelevant. In some refactorings, you can process
  block by block independently.

- Try to keep deprecated blocks in file called `deprecated.mbt` in each
  directory.

## Tooling

- `moon fmt` is used to format your code properly.

- `moon ide` provides project navigation helpers like `peek-def`, `outline`, and
  `find-references`. See $moonbit-agent-guide for details.

- `moon info` is used to update the generated interface of the package, each
  package has a generated interface file `.mbti`, it is a brief formal
  description of the package. If nothing in `.mbti` changes, this means your
  change does not bring the visible changes to the external package users, it is
  typically a safe refactoring.

- In the last step, run `moon info && moon fmt` to update the interface and
  format the code. Check the diffs of `.mbti` file to see if the changes are
  expected.

- Run `moon test` to check tests pass. MoonBit supports snapshot testing; when
  changes affect outputs, run `moon test --update` to refresh snapshots.

- Prefer `assert_eq` or `assert_true(pattern is Pattern(...))` for results that
  are stable or very unlikely to change. For snapshot tests that record
  structured debugging output, derive `Debug` and use `debug_inspect`, rather
  than deriving `Show` for debugging. For solid, well-defined results (e.g.
  scientific computations), prefer assertion tests. You can use
  `moon coverage analyze > uncovered.log` to see which parts of your code are
  not covered by tests.
