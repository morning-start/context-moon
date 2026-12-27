///|
#borrow(path)
extern "c" fn cm_sqlite_open_raw(path : Bytes) -> Int64 = "cm_sqlite_open"

///|
#borrow(path)
extern "c" fn cm_sqlite_open_readonly_raw(path : Bytes) -> Int64 = "cm_sqlite_open_readonly"

///|
extern "c" fn cm_sqlite_close_raw(db : Int64) -> Int32 = "cm_sqlite_close"

///|
#borrow(sql)
extern "c" fn cm_sqlite_exec_raw(db : Int64, sql : Bytes) -> Int32 = "cm_sqlite_exec"

///|
#borrow(sql)
extern "c" fn cm_sqlite_prepare_raw(db : Int64, sql : Bytes) -> Int64 = "cm_sqlite_prepare"

///|
extern "c" fn cm_sqlite_finalize_raw(st : Int64) -> Int32 = "cm_sqlite_finalize"

///|
extern "c" fn cm_sqlite_reset_raw(st : Int64) -> Int32 = "cm_sqlite_reset"

///|
extern "c" fn cm_sqlite_last_insert_rowid_raw(db : Int64) -> Int64 = "cm_sqlite_last_insert_rowid"

///|
#borrow(value)
extern "c" fn cm_sqlite_bind_text_raw(
  st : Int64,
  index : Int32,
  value : Bytes,
) -> Int32 = "cm_sqlite_bind_text"

///|
extern "c" fn cm_sqlite_bind_int64_raw(
  st : Int64,
  index : Int32,
  value : Int64,
) -> Int32 = "cm_sqlite_bind_int64"

///|
extern "c" fn cm_sqlite_step_raw(st : Int64) -> Int32 = "cm_sqlite_step"

///|
extern "c" fn cm_sqlite_column_count_raw(st : Int64) -> Int32 = "cm_sqlite_column_count"

///|
extern "c" fn cm_sqlite_column_int64_raw(st : Int64, index : Int32) -> Int64 = "cm_sqlite_column_int64"

///|
extern "c" fn cm_sqlite_column_bytes_raw(st : Int64, index : Int32) -> Bytes = "cm_sqlite_column_bytes"

///|
extern "c" fn cm_sqlite_errmsg_raw(db : Int64) -> Bytes = "cm_sqlite_errmsg"

///|
extern "c" fn cm_sqlite_changes_raw(db : Int64) -> Int32 = "cm_sqlite_changes"

///|
extern "c" fn cm_sqlite_busy_timeout_raw(db : Int64, ms : Int32) -> Int32 = "cm_sqlite_busy_timeout"

///|
pub suberror SqliteError {
  SqliteError(String)
}

///|
fn errmsg(db : Int64) -> String {
  @utf8.decode_lossy(cm_sqlite_errmsg_raw(db))
}

///|
pub struct Db {
  priv handle : Int64
}

///|
pub fn Db::open(path : String) -> Db raise SqliteError {
  let handle = cm_sqlite_open_raw(@utf8.encode(path))
  guard handle != 0 else {
    raise SqliteError("failed to open SQLite database: " + path)
  }
  { handle, }
}

///|
pub fn Db::open_readonly(path : String) -> Db raise SqliteError {
  let handle = cm_sqlite_open_readonly_raw(@utf8.encode(path))
  guard handle != 0 else {
    raise SqliteError("failed to open SQLite database read-only: " + path)
  }
  { handle, }
}

///|
pub fn Db::exec(self : Db, sql : String) -> Unit raise SqliteError {
  let rc = cm_sqlite_exec_raw(self.handle, @utf8.encode(sql))
  guard rc == 0 else { raise SqliteError(errmsg(self.handle)) }
}

///|
pub fn Db::prepare(self : Db, sql : String) -> Stmt raise SqliteError {
  let handle = cm_sqlite_prepare_raw(self.handle, @utf8.encode(sql))
  guard handle != 0 else { raise SqliteError(errmsg(self.handle)) }
  { db: self, handle, }
}

///|
pub fn Db::busy_timeout(self : Db, ms : Int32) -> Unit {
  ignore(cm_sqlite_busy_timeout_raw(self.handle, ms))
}

///|
pub fn Db::changes(self : Db) -> Int32 {
  cm_sqlite_changes_raw(self.handle)
}

///|
pub fn Db::close(self : Db) -> Unit raise SqliteError {
  let rc = cm_sqlite_close_raw(self.handle)
  guard rc == 0 else {
    raise SqliteError(
      "failed to close SQLite database (" + rc.to_string() + ")",
    )
  }
}

///|
pub struct Stmt {
  priv db : Db
  priv handle : Int64
}

///|
fn assert_ok(db : Db, rc : Int32) -> Unit raise SqliteError {
  guard rc == 0 else { raise SqliteError(errmsg(db.handle)) }
}

///|
pub fn Stmt::bind_text(
  self : Stmt,
  index : Int32,
  value : String,
) -> Unit raise SqliteError {
  let rc = cm_sqlite_bind_text_raw(self.handle, index, @utf8.encode(value))
  assert_ok(self.db, rc)
}

///|
pub fn Stmt::bind_int(
  self : Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise SqliteError {
  let rc = cm_sqlite_bind_int64_raw(self.handle, index, value)
  assert_ok(self.db, rc)
}

///|
pub fn Stmt::step(self : Stmt) -> Bool raise SqliteError {
  let rc = cm_sqlite_step_raw(self.handle)
  if rc == 100 {
    true
  } else if rc == 101 {
    false
  } else {
    raise SqliteError(errmsg(self.db.handle))
  }
}

///|
pub fn Stmt::column_count(self : Stmt) -> Int32 {
  cm_sqlite_column_count_raw(self.handle)
}

///|
pub fn Stmt::column_int(self : Stmt, index : Int32) -> Int64 {
  cm_sqlite_column_int64_raw(self.handle, index)
}

///|
pub fn Stmt::column_text(self : Stmt, index : Int32) -> String {
  @utf8.decode_lossy(cm_sqlite_column_bytes_raw(self.handle, index))
}

///|
pub fn Stmt::finalize(self : Stmt) -> Unit {
  ignore(cm_sqlite_finalize_raw(self.handle))
}

///|
pub fn Stmt::reset(self : Stmt) -> Unit raise SqliteError {
  let rc = cm_sqlite_reset_raw(self.handle)
  guard rc == 0 else { raise SqliteError(errmsg(self.db.handle)) }
}

///|
pub fn Db::last_insert_rowid(self : Db) -> Int64 {
  cm_sqlite_last_insert_rowid_raw(self.handle)
}
