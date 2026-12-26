#include "sqlite3.h"
#include <moonbit.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static char *cm_copy_cstr(moonbit_bytes_t b) {
  int32_t n = Moonbit_array_length(b);
  char *s = (char *)malloc((size_t)n + 1);
  if (s == NULL) return NULL;
  if (n > 0) memcpy(s, b, (size_t)n);
  s[n] = '\0';
  return s;
}

MOONBIT_FFI_EXPORT
int64_t cm_sqlite_open(moonbit_bytes_t path) {
  char *p = cm_copy_cstr(path);
  if (p == NULL) return 0;
  sqlite3 *db = NULL;
  int rc = sqlite3_open_v2(p, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL);
  free(p);
  if (rc != SQLITE_OK) { if (db) sqlite3_close(db); return 0; }
  return (int64_t)(intptr_t)db;
}

MOONBIT_FFI_EXPORT
int64_t cm_sqlite_open_readonly(moonbit_bytes_t path) {
  char *p = cm_copy_cstr(path);
  if (p == NULL) return 0;
  sqlite3 *db = NULL;
  int rc = sqlite3_open_v2(p, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, NULL);
  free(p);
  if (rc != SQLITE_OK) { if (db) sqlite3_close(db); return 0; }
  return (int64_t)(intptr_t)db;
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_close(int64_t db) {
  return sqlite3_close((sqlite3 *)(intptr_t)db);
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_exec(int64_t db, moonbit_bytes_t sql) {
  char *s = cm_copy_cstr(sql);
  if (s == NULL) return SQLITE_NOMEM;
  int rc = sqlite3_exec((sqlite3 *)(intptr_t)db, s, NULL, NULL, NULL);
  free(s);
  return rc;
}

MOONBIT_FFI_EXPORT
int64_t cm_sqlite_prepare(int64_t db, moonbit_bytes_t sql) {
  char *s = cm_copy_cstr(sql);
  if (s == NULL) return 0;
  sqlite3_stmt *st = NULL;
  int rc = sqlite3_prepare_v2((sqlite3 *)(intptr_t)db, s, -1, &st, NULL);
  free(s);
  if (rc != SQLITE_OK) return 0;
  return (int64_t)(intptr_t)st;
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_finalize(int64_t st) {
  return sqlite3_finalize((sqlite3_stmt *)(intptr_t)st);
}
MOONBIT_FFI_EXPORT
int32_t cm_sqlite_reset(int64_t st) {
  return sqlite3_reset((sqlite3_stmt *)(intptr_t)st);
}

MOONBIT_FFI_EXPORT
int64_t cm_sqlite_last_insert_rowid(int64_t db) {
  return sqlite3_last_insert_rowid((sqlite3 *)(intptr_t)db);
}


MOONBIT_FFI_EXPORT
int32_t cm_sqlite_bind_text(int64_t st, int32_t index, moonbit_bytes_t value) {
  return sqlite3_bind_text((sqlite3_stmt *)(intptr_t)st, index, (const char *)value,
    Moonbit_array_length(value), SQLITE_TRANSIENT);
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_bind_int64(int64_t st, int32_t index, int64_t value) {
  return sqlite3_bind_int64((sqlite3_stmt *)(intptr_t)st, index, value);
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_step(int64_t st) {
  return sqlite3_step((sqlite3_stmt *)(intptr_t)st);
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_column_count(int64_t st) {
  return sqlite3_column_count((sqlite3_stmt *)(intptr_t)st);
}

MOONBIT_FFI_EXPORT
int64_t cm_sqlite_column_int64(int64_t st, int32_t index) {
  return sqlite3_column_int64((sqlite3_stmt *)(intptr_t)st, index);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_sqlite_column_bytes(int64_t st, int32_t index) {
  const unsigned char *p = sqlite3_column_text((sqlite3_stmt *)(intptr_t)st, index);
  int n = p == NULL ? 0 : sqlite3_column_bytes((sqlite3_stmt *)(intptr_t)st, index);
  moonbit_bytes_t out = moonbit_make_bytes(n, 0);
  if (n > 0) memcpy(out, p, (size_t)n);
  return out;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_sqlite_errmsg(int64_t db) {
  const char *p = sqlite3_errmsg((sqlite3 *)(intptr_t)db);
  int n = p == NULL ? 0 : (int)strlen(p);
  moonbit_bytes_t out = moonbit_make_bytes(n, 0);
  if (n > 0) memcpy(out, p, (size_t)n);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_changes(int64_t db) {
  return (int32_t)sqlite3_changes((sqlite3 *)(intptr_t)db);
}

MOONBIT_FFI_EXPORT
int32_t cm_sqlite_busy_timeout(int64_t db, int32_t ms) {
  return sqlite3_busy_timeout((sqlite3 *)(intptr_t)db, ms);
}