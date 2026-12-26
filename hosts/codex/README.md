# Context Mode — Codex host package

This directory is a native Codex plugin (`context-mode`) backed by the shared `context-moon` binary.

- `.codex-plugin/plugin.json` registers `hooks.json` and `mcp.json`; the MCP server key is `context-mode`.
- `hooks.json` maps `PreToolUse`, `PostToolUse`, `SessionStart`, `UserPromptSubmit` to
  `context-moon hook --agent codex` (timeout 5s).
- Codex 0.156.1 uses the Claude hook shape at the CLI adapter: `hookSpecificOutput` with
  `additionalContext` for session context, and `hookSpecificOutput` with
  `permissionDecision`/`permissionDecisionReason` for `PreToolUse` deny. Codex 2.2.25 declares no
  replace capability, so `PostToolUse` indexes large output but emits no replacement patch.
- The exact hook payload field names and feature flags vary by Codex version; verify against the
  installed Codex version before enabling in production. Payload fixtures live in `tests/fixtures/`.
- The binary must be on `PATH` (the host package does not bundle a binary yet).
- Some Codex versions require explicitly enabling hooks; this package does not modify the host config.
