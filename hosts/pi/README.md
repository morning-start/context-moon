# Context Mode — Pi host extension

A native Pi extension (ESM, no build step) that connects Pi's tool/session events to the shared
`context-moon` native engine over the hook/tool CLI bridge.

## Install

Point Pi at this directory (or install it as a local Pi package). The package identity is
`context-mode`, with `pi.extensions = ["./index.js"]`.

`context-moon` must be on `PATH`, or set `CONTEXT_MODE_BIN` to its absolute path.

## Events

| Pi event | Canonical bridge call | Pi response |
|---|---|---|
| `before_agent_start` | `SessionStart` (first run; after compact `source=compact`) | injects `additionalContext` into the system prompt via `systemPromptOptions.sections.context_mode` or an appended `systemPrompt` |
| `input` | `UserPromptSubmit` | records the prompt; no response |
| `tool_call` | `PreToolUse` | `{ block: true, reason }` when the daemon denies an unbounded large-file read |
| `tool_result` | `PostToolUse` | `{ content: [{ type: "text", text }] }` when `hook.post` returns `replace`; preserves `structuredContent` |
| `session_compact` | marks the next start as compact | next `before_agent_start` fetches the bounded state block |
| `session_shutdown` | `SessionEnd` | closes the session |

`ctx_*` tools are registered from `context-moon tools --agent pi`; each `execute` calls
`context-moon tool --agent pi --name ...` and returns Pi's `{ content, details }` shape.
`ctx_*` calls are excluded from the pre/post hook path to avoid indexing their own output.

## Limits

- All calls spawn the native binary; there is no in-process engine or Node runtime dependency in the core.
- Hooks are fail-open: if the binary/daemon is unavailable, the extension returns no patch and lets Pi continue.
- Pi versions differ in extension API details; run the fixture harness (`tests/m3-pi.ps1`) and then verify in a real Pi install.

