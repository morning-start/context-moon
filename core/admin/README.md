# core/admin

Operator-facing maintenance for the shared `context.db` (schema v12): stats, purge, doctor.
All three functions take the process-wide `@store.Store`; the package only adds SQL on top of
`core/store` and introduces no new dependencies.

## Public API (native)

```moonbit
pub(all) suberror AdminError { AdminError(String) }
pub fn stats(store : @store.Store, session_id : String) -> String raise AdminError
pub fn purge(store : @store.Store, session_id : String?, source : String?, project : Bool) -> String raise AdminError
pub fn doctor(store : @store.Store) -> String raise AdminError
```

## stats

Read-only; every number comes from SQL, nothing is kept in process memory.
Returns readable `key = value` text in two sections:

```
context-moon stats
[scope=session session_id=<id>]
sources = ...
chunks = ...
line_units = ...
events = ...
sandbox_bytes = ...
returned_bytes = ...
saved_bytes = ...        # SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END)
[scope=project]
sessions = ...           # distinct session_id across sources + events
sources = ...
chunks = ...
chunks_tri = ...
vocab_terms = ...        # rows of chunks_vocab
line_units = ...
events = ...
sandbox_bytes = ...
returned_bytes = ...
saved_bytes = ...
```

## purge

Exactly one of `session_id`, `source`, `project=true` must be given; otherwise `AdminError`.
Empty/blank `session_id` or `source` values are rejected as `AdminError`.

All deletes run in a single `BEGIN IMMEDIATE` / `COMMIT` transaction; any failure (including a
failed FTS5 integrity check or a SQLite busy/corruption error) rolls back and surfaces as
`AdminError`.

- `session_id`: deletes `events`, `sources`, `chunks`, `chunks_tri`, `line_units` for that session only.
- `source`: deletes every `sources` row with that label and its `chunks`, `chunks_tri`,
  `line_units`. `events` are session-scoped and are not touched by a source purge.
- `project=true`: clears all rows of `events`, `sources`, `chunks`, `chunks_tri`, `line_units`.
  `meta` is never touched by any purge form.

FTS consistency:

- `chunks` and `line_units` are ordinary FTS5 content tables; their rows are removed with
  `DELETE`.
- `chunks_tri` is contentless (`content=''`), so DELETE is invalid. Session/source purges read the
  original `rowid, body, title` from `chunks` and issue
  `INSERT INTO chunks_tri(chunks_tri, rowid, body, title) VALUES('delete', ...)`.
  Project purge uses the FTS5 `delete-all` command.
- Before COMMIT, purge runs the FTS5 `integrity-check` command on `chunks`, `chunks_tri` and
  `line_units`; a failure rolls back.

Returns deletion counts: `events`, `sources`, `chunks`, `chunks_tri`, `line_units`.

## doctor

Read-only (SELECT + PRAGMA only). Never panics and never raises for database problems: each
problem is printed and listed under `issues`, ending with `result = OK` or `result = PROBLEMS`.
The `raise AdminError` in the signature is reserved for interface uniformity; doctor converts
every SQLite error into a diagnostic line.

Checks:

- `PRAGMA user_version` must equal 12.
- `PRAGMA integrity_check` must return a single `ok` row.
- FTS5 availability: `sqlite_compileoption_used('ENABLE_FTS5')` and a real   `SELECT count(*) FROM chunks_vocab`.
- Presence and row counts of `events`, `meta`, `sources`, `chunks`, `chunks_tri`,
  `chunks_vocab` (reported as `terms=N`), `line_units`.

Note: a structurally corrupt database file cannot reach `doctor` because `Store::open` already
rejects it with `StoreError` (tested by the probe for a garbage file and for malformed
`sqlite_master` SQL). Doctor's non-panicking problem reporting is exercised for missing tables,
wrong `user_version`, and integrity-check failures.

## Probe

`spike/admin_probe` (MoonBit subcommand driver) + `spike/admin_probe/verify.mjs` (independent
Node `node:sqlite` verification). See `spike/admin_probe/README.md`.