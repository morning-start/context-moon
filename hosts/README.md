# Host packages

Thin native host entries for `context-moon`:

- `claude-code/` — Claude Code plugin manifest + hooks + MCP config
- `codex/` — Codex plugin manifest + hooks + MCP config
- `pi/` — Pi extension (events + `registerTool` for `ctx_*`)
- `dsh/` — DSH companion bundle (native DSH tools + `tools/pre-execute`/`tools/post-execute` hooks)

All four call the native `context-moon` binary on `PATH`/`CONTEXT_MOON_BIN`; the engine remains a
single MoonBit native executable with no Node runtime dependency. Pi's and DSH's host entries are
host-side JS loaded by their host and are only thin bridges. `hosts/dsh/` is independent of
`dsh-context-enhance`.
