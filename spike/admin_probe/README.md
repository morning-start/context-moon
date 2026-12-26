# spike/admin_probe

Gate for `core/admin` (stats / purge / doctor).

- `main.mbt`: MoonBit probe executable with subcommands
  `setup | selftest | stats | purge-session | purge-source | purge-project | bad-args | doctor | doctor-missing | doctor-bad-version | open-expect-error`.
  `setup` creates the fixture on a fresh DB (5 sources / 7 chunks / 7 line_units / 4 events across
  three sessions). `selftest` parses `stats` output, recomputes every number with SQL and checks
  the fixture constants plus doctor on the healthy DB. The other subcommands print the admin
  function output (or report `PASS` lines for bad arguments).
- `verify.mjs`: independent gate using `node:sqlite` (node >= 22.5, tested on v26.13.1). It
  orchestrates the probe phases in order on a temp DB and after every phase re-reads the database
  with Node, asserting row counts, cross-session isolation, FTS5 queries (`chunks`, `chunks_tri`,
  `line_units`, `chunks_vocab`), `PRAGMA integrity_check`, and doctor output.

## Run

From the repo root:

```powershell
node spike/admin_probe/verify.mjs
```

`verify.mjs` prints one `PASS <name>` line per assertion and ends with `ALL PASS (N checks)`
(exit 0), or `RESULT: FAIL` (exit 1). The temp DB is removed on success; set `KEEP_TMP=1` to keep it.

Manual single phase:

```powershell
moon run --target native spike/admin_probe -- setup <new db path>
moon run --target native spike/admin_probe -- selftest <db path>
moon run --target native spike/admin_probe -- purge-session <db path> admin-sess-a
```

## Fixture

Sessions `admin-sess-a` (sources `probe:a:one`, `probe:a:two`, 2 events), `admin-sess-b`
(`probe:b:keep`, `probe:b:drop`, 1 event) and `admin-sess-c` (`probe:c:one`, 1 event).
Events for sess-a are (sandbox 1000, returned 250) and (sandbox 500, returned 750) so the
negative-difference row contributes 0 to `saved_bytes` (750 for sess-a, 1300 project-wide).

## Known limit

There is no way to hand `doctor` a `Store` for a database whose file is structurally corrupt:
`Store::open` already rejects it (StoreError, tested via `open-expect-error` for a garbage file and
for a database with malformed `sqlite_master` SQL). Doctor's non-panicking problem reporting is
exercised through missing-table and wrong-`user_version` copies.
