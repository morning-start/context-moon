# Context Mode — DSH companion plugin

This is the context-moon-owned DSH bundle (`@morning-start/dsh-context-moon`, row id `context-moon`).
It is a companion plugin for this repository and is independent of `dsh-context-enhance`: it does not
register an enhance provider, does not read enhance configuration, and does not share enhance pipelines.

The package is published to npm as [`@morning-start/dsh-context-moon`](https://www.npmjs.com/package/@morning-start/dsh-context-moon).
The same contents ship in the binary release archive under `hosts/dsh/`, and `context-moon setup/upgrade`
can install it from that local directory. The bundle is deliberately **host-scoped**: its single `insert`
row mounts in every DSH preset so the `ctx_*` tools and tool hooks are available in every session.

## DSH package standard

- `package.json` declares the recognised `dsh.bundle.patch` shape only; it carries no private manifest
  version field. Compatibility is declared through `engines.dsh` (`^0.3.0-rc.5`).
- `cordis.patch.yml` inserts the one host row `context-moon`.
- `locale/en.json` and `locale/zh.json` provide the Plugin Manager title and description, and
  `icon.svg` provides the icon. `files` lists every runtime file packaged for the bundle.
- `checks.json` holds the project checks (standard 2). Run them with `dsh_project_check` or
  `dsh-plugin-creator`'s `scripts/check-project.mjs`; the structural bundle check is `dsh_plugin_check`.
- Releases are published from `hosts/dsh/` by the repository-level
  `.github/workflows/dsh-plugin-release.yml` workflow on `dsh-v*` tags (npm Trusted Publishing/OIDC).
  There is no `market.json` yet; this package is distributed through npm and the binary release archive.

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
- `context-moon` (or `context-mode`) native binary on the **DSH host process's** `PATH`, or
  `CONTEXT_MOON_BIN` set in that host process. For example:

  ```powershell
  $env:CONTEXT_MOON_BIN = 'C:\path\to\context-moon.exe'
  ```

  The plugin calls `context-moon hook --agent dsh` and `context-moon tool --agent dsh`.
- DSH's `tools` service; `workingDirectory` is resolved at call time (the standard Host profile
  provides it). The plugin only requires `tools` to activate, so a missing working-directory service
  makes tools fail clearly and hooks fail open instead of preventing activation.

## Install

Install from npm into a DSH profile:

```powershell
dsh plugin --profile <profile> add @morning-start/dsh-context-moon
```

You can also install it from **Plugins → Add plugin**. From a context-moon release archive, run
`context-moon setup --repair --agents dsh --profile <profile> --yes` (or the equivalent `upgrade`).
For local evaluation, register this directory as a local DSH bundle, or with the bundle installer for a
disposable profile. The `context-moon` binary is still a separate requirement (see above).

## Sandbox test

`tests/m3-dsh-sandbox.ps1` creates a fresh isolated `DSH_HOME` under `_build`, clones the shipped
`headless` profile, installs this bundle plus a probe bundle with `dsh plugin add`, and starts DSH.
It sets `CONTEXT_MOON_BIN` to the locally built binary and a private `CONTEXT_MODE_DATA_DIR`.
The gate checks activation, all 9 registered `ctx_*` tools, the pre/post hooks, and real calls through
DSH's tool pipeline for `ctx_execute`, `ctx_batch`, `ctx_index`, `ctx_search`, `ctx_resume`, `ctx_stats`,
`ctx_doctor`, and `ctx_purge`. It never modifies the user's DSH profile and needs no model credentials.
`ctx_upgrade` is only checked for visibility here; its real call is covered by `tests/m5-upgrade.ps1`.

`tests/m3-dsh.ps1` runs the lighter mock-context harness (`tests/fixtures/dsh_plugin_harness.mjs`) and
checks the DB/FTS side effects. Run the structural checks separately with `dsh_plugin_check` and
`dsh_project_check` against this directory.

## Behavior and limits

- Hook and post-hook calls fail open: if the binary/daemon is unavailable, times out, or the working
  directory cannot be resolved, DSH continues with the original tool call/result.
- Tool calls fail with a clear error when the binary is missing, the DSH Agent/session or working
  directory is unavailable, or the engine returns `isError`.
- The plugin spawns the native binary per hook/tool call; it does not include the engine or a Node
  database implementation. A missing executable is reported with an actionable install hint.
- `ctx_execute` and `ctx_batch` run programs inside the context-moon engine, with the DSH host process's
  privileges. They are **outside DSH's filesystem/permission sandbox**; use the DSH approval and
  permission settings with that in mind.
- If another bundle already registered a `ctx_*` tool name, that registration is left in place and only
  the missing names are added; hooks still load. This avoids one conflicting name preventing activation.
- Only tool hooks are implemented in this first version; user-prompt/session lifecycle integration is
  deliberately left out until needed. Tool results reported on a non-local DSH execution host are not
  covered by this version's cwd/session assumptions.
