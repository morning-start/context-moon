# core/project

Project resolution shared by every entry point: git common dir / worktree detection,
non-git fallback, and the upstream-compatible `projectKey`.

## Public API

- `pub suberror ProjectError { ProjectError(String) }`
- `pub struct Project { root, worktree, project_key, common_dir : String }` (fields readable)
- `pub fn resolve(cwd : String) -> Project raise ProjectError`
- `pub fn sha256_hex(data : Bytes) -> String` (utility; 64 lowercase hex chars)

## Semantics (aligned with upstream Context Mode project resolution)

- Start from realpath(nearest existing ancestor) of `cwd`. Missing absolute paths fall back
  to the nearest existing ancestor. Relative paths are resolved against the process cwd
  and must exist (same failure mode as upstream).
- Walk upward looking for a valid `.git`:
  - `.git` directory containing `HEAD` -> git dir is that directory.
  - `.git` file whose first trimmed line starts with `gitdir: ` -> git dir is
    `path.resolve(dirname(dotGit), <rest>)`; it must contain `HEAD`.
  - Anything else is ignored and the search continues upward.
- If a git dir is found: `worktree = root =` the realpath directory where `.git` was found;
  `common_dir = realpath(gitDir)` or `realpath(path.resolve(gitDir, commondir first line))`;
  `project_key = sha256(UTF-8(common_dir)).hex().slice(0, 16)`.
- Otherwise (non-git, including nested directories with no ancestor `.git`):
  `root = worktree = common_dir = realpath(cwd)` and the same key rule.
- `realpath` on Windows follows Node `fs.realpathSync.native` (`GetFinalPathNameByHandleW`
  with `VOLUME_NAME_DOS`, `\\?\` prefix stripped, junctions/symlinks resolved, canonical
  casing, backslash separators). This is what upstream hashes. On POSIX it is `realpath(3)`.
  For this repository the hash input is `E:\Workplace\AI\context-moon\.git` and
  `resolve("E:\\Workplace\\AI\\context-moon")` yields key `5cda1540e92d2396`.
- No external `git` process is spawned and `GIT_DIR`/`GIT_WORK_TREE` environment variables
  are intentionally not consulted; only on-disk `.git` / `gitdir:` / `commondir` metadata
  is read.

## Files

- `project.mbt`: FFI bindings, `Project`, `ProjectError`, `resolve`.
- `path.mbt`: pure path helpers (`is_absolute`, `root_of`, `normalize_abs`, `parent_dir`,
  `concat_path`, `resolve_against`, `first_line`).
- `sha256.mbt`: self-contained SHA-256 (no new module dependencies).
- `shim.c`: native-stub C for realpath, stat/kind, small file reads, and the temp-dir /
  mkdir / write / recursive-remove helpers used by whitebox tests.
- `project_wbtest.mbt`: SHA-256 vectors, path-helper tests, and resolution tests against
  real temp dirs and fake git/worktree/submodule layouts.

## Verification

```
moon check core/project --target native
moon test core/project --target native
```

Whitebox tests use temp dirs under the system temp directory and remove them afterwards.
The test suite also contains a guarded check for this repository's project key.
