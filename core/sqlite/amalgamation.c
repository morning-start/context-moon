/*
 * Build the vendored SQLite amalgamation with FTS5 enabled.
 * The amalgamation itself is public-domain SQLite (see README.md).
 */
#define SQLITE_ENABLE_FTS5 1
#include "sqlite3.c"
