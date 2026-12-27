# Host packages

Thin native host entries for `context-moon`:

- `claude-code/` — Claude Code plugin manifest + hooks + MCP config
- `codex/` — Codex plugin manifest + hooks + MCP config
- `dsh/` — DSH companion bundle (native DSH tools + `tools/pre-execute`/`tools/post-execute` hooks)

All three call the native `context-moon` binary on `PATH`/`CONTEXT_MOON_BIN`; the engine remains a
single MoonBit native executable with no Node runtime dependency. DSH's host entry is host-side JS
loaded by its host and is only a thin bridge. `hosts/dsh/` is independent of
`dsh-context-enhance`.
