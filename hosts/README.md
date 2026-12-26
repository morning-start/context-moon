# Host packages

Thin native host entries for `context-moon`:

- `claude-code/` — Claude Code plugin manifest + hooks + MCP config
- `codex/` — Codex plugin manifest + hooks + MCP config
- `pi/` — Pi extension (events + `registerTool` for `ctx_*`)

All three call the native `context-moon` binary on `PATH`/`CONTEXT_MODE_BIN`; the engine remains a
single MoonBit native executable with no Node runtime dependency. Pi's extension is host-side JS
loaded by Pi and is only a thin bridge. DSH (`dsh-context-enhance`) is a separate host entry.
