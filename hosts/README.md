# Host packages

Thin native host entries for `context-moon`:

- `claude-code/` — Claude Code plugin manifest + hooks + MCP config
- `codex/` — Codex plugin manifest + hooks + MCP config

Both call the native `context-moon` binary on `PATH` (`hook --agent ...` and `mcp --agent ...`);
the engine remains a single MoonBit native executable with no Node runtime dependency.

Pi (host extension events, not JSON hooks) and DSH (`dsh-context-enhance`) are separate host entries;
they are not covered by these two packages.
