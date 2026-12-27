# Context Mode — DSH companion plugin

This is the context-moon-owned DSH bundle (`@context-moon/dsh-plugin`, row id `context-moon`).
It is a companion plugin for this repository and is independent of `dsh-context-enhance`: it does not
register an enhance provider, does not read enhance configuration, and does not share enhance pipelines.

## What it does

- Registers the available `ctx_*` tools directly on DSH's tool registry: `ctx_execute`, `ctx_batch`,
  `ctx_index`, `ctx_search`, `ctx_resume`, `ctx_stats`, `ctx_doctor`, `ctx_upgrade`, `ctx_purge`.
- Hooks `tools/pre-execute`: an unbounded read of a file larger than 16 KB is denied before dispatch.
  The read classification and 16 KB threshold live in the shared context-moon engine, not in this plugin.
- Hooks `tools/post-execute`: large text tool results are indexed by `context-moon hook` and replaced
  with a bounded pointer when the engine returns a replacement. Results containing non-text blocks are
  indexed but never replaced by this plugin.
- Uses the DSH Agent id as the session identity and `ctx.workingDirectory.ensure(agent, signal)` as cwd.
  It never guesses a session id or falls back to a process cwd.

## Requirements

- DSH 0.3.0-rc.5 or compatible `^0.3.0-rc.5`.
- `context-moon` (or `context-mode`) native binary on `PATH`, or `CONTEXT_MOON_BIN` pointing to it.
  The plugins call `context-moon hook --agent dsh` and `context-moon tool --agent dsh`.
- DSH's `tools` service; `workingDirectory` is resolved at call time for tools and hooks (standard Host profile
  provides it). The plugin itself only requires `tools` to activate.

## Install

Install this directory as a local DSH bundle from **Plugins → Add plugin**, or with the bundle
installer for the current profile. The bundle patch inserts only one row: `context-moon`.

## Sandbox test

`tests/m3-dsh-sandbox.ps1` starts an isolated DSH home + shipped `headless` profile (under `_build`),
installs this bundle and a probe, and verifies activation, the 9 `ctx_*` tools, the pre/post hooks,
and `ctx_search`. It never modifies the user's DSH profile and uses no model credentials.

## Behavior and limits

- Hook and post-hook calls fail open: if the binary/daemon is unavailable or the working directory
  cannot be resolved, DSH continues with the original result.
- Tool calls fail with a clear error when the DSH Agent/session or working directory is unavailable.
- The plugin spawns the native binary per hook/tool call; it does not include the engine or a Node
  database implementation.
- `ctx_execute`, `ctx_batch`, and `ctx_upgrade` bridge to the same native tool registry as the other
  hosts; the DSH sandbox gate currently exercises six of the nine tools directly.
- Only tool hooks are implemented in this first version; user-prompt/session lifecycle integration is
  deliberately left out until needed.
