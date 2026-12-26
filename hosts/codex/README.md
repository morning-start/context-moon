# Context Mode — Codex host package

This directory is a native Codex plugin (`context-mode`) backed by the shared `context-moon` binary.

- `.codex-plugin/plugin.json` registers `hooks.json` and `mcp.json`; the MCP server key is `context-mode`.
- `hooks.json` maps `PreToolUse`, `PostToolUse`, `SessionStart`, `UserPromptSubmit` to
  `context-moon hook --agent codex` (timeout 5s).
- Codex hook output shapes implemented at the CLI adapter: top-level `additionalContext` for session
  context, top-level `permissionDecision`/`permissionDecisionReason` for `PreToolUse` deny, and
  `modifiedResult: { resultType: "success", textResultForLlm: ... }` for `PostToolUse` replacement.
- The exact hook payload field names and feature flags vary by Codex version; verify against the
  installed Codex version before enabling in production. Payload fixtures live in `tests/fixtures/`.
- The binary must be on `PATH` (the host package does not bundle a binary yet).
- Some Codex versions require explicitly enabling hooks; this package does not modify the host config.
