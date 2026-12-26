# Vendored SQLite

- `sqlite3.c` / `sqlite3.h`: SQLite 3.49.1 amalgamation (public domain), copied from the
  `moonbit-community/sqlite3@0.2.5` package's vendored copy for a reproducible local build.
- `amalgamation.c` compiles it with `SQLITE_ENABLE_FTS5` so the FTS5 virtual table,
  `fts5vocab` and the porter/trigram/tokenizer support are available.
- `shim.c` is the minimal MoonBit native FFI layer used by `sqlite.mbt`.

This package is a thin low-level binding; project-specific schema and transactions live
in `core/store` (not here).
