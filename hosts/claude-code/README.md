# Context Mode — Claude Code host package

This directory is a native Claude Code plugin (`context-mode`) backed by the shared `context-moon` binary.

- `.claude-plugin/plugin.json` registers the hooks file, the MCP server key `context-mode`, and the command
  `context-moon mcp --agent claude-code`.
- `hooks/hooks.json` maps Claude Code `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
  and `PostToolUseFailure` to `context-moon hook --agent claude-code` (timeout 5s).
- The binary must be on `PATH` (the host package does not bundle a binary yet).
- Hook outputs: Claude's `hookSpecificOutput` shape for `SessionStart` context, `PreToolUse` deny,
  and `PostToolUse` replacement (`updatedToolOutput`). `UserPromptSubmit` and `PostToolUseFailure`
  record data but emit no replacement.
- `PreToolUse` only denies an unbounded read of a file larger than 16KB; ranged reads pass. If the
  daemon is unavailable the hook fails open.

## Install

From the repository root, with `context-moon` on `PATH`:

```powershell
claude plugin marketplace add <repo-root>
claude plugin install context-mode@context-mode
```

Or from the repository root, with `context-moon` on `PATH`:

```powershell
context-moon setup --repair --agents claude-code --yes
```

The binary is not bundled into the host package yet. No npm/Node runtime dependency is added: the
hooks call the native `context-moon` executable. For an isolated test, set `CLAUDE_CONFIG_DIR` to a
temporary directory before running the commands; see `tests/m3-claude-sandbox.ps1` and
`tests/m5-claude-install-sandbox.ps1`.
