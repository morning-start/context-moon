///|
pub(all) suberror StoreError {
  StoreError(String)
}

///|
pub const SCHEMA_VERSION : Int32 = 12

///|
pub struct Store {
  priv db : @sqlite.Db
}

///|
fn scalar_int(db : @sqlite.Db, sql : String) -> Int64 raise @sqlite.SqliteError {
  let stmt = db.prepare(sql)
  let ok = stmt.step()
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn scalar_text(
  db : @sqlite.Db,
  sql : String,
) -> String raise @sqlite.SqliteError {
  let stmt = db.prepare(sql)
  let ok = stmt.step()
  let value = if ok { stmt.column_text(0) } else { "" }
  stmt.finalize()
  value
}

///|
/// Open the shared database at `path`. A fresh database (user_version = 0) is
/// initialized to upstream schema v12; any other version is rejected.
pub fn Store::open(path : String) -> Store raise StoreError {
  let db = @sqlite.Db::open(path) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
  db.busy_timeout(5000)
  let version = scalar_int(db, "PRAGMA user_version") catch {
    @sqlite.SqliteError(msg) => {
      db.close() catch {
        _ => ()
      }
      raise StoreError(msg)
    }
  }
  if version == 0L {
    // Another process may be initializing the same fresh DB; serialize schema creation
    // and re-check under the write lock before executing the non-idempotent DDL.
    db.exec("BEGIN IMMEDIATE") catch {
      @sqlite.SqliteError(msg) => {
        db.close() catch {
          _ => ()
        }
        raise StoreError(msg)
      }
    }
    let locked_version = scalar_int(db, "PRAGMA user_version") catch {
      @sqlite.SqliteError(msg) => {
        db.exec("ROLLBACK") catch {
          _ => ()
        }
        db.close() catch {
          _ => ()
        }
        raise StoreError(msg)
      }
    }
    if locked_version == 0L {
      db.exec(schema_v12) catch {
        @sqlite.SqliteError(msg) => {
          db.exec("ROLLBACK") catch {
            _ => ()
          }
          db.close() catch {
            _ => ()
          }
          raise StoreError("schema init failed: " + msg)
        }
      }
      db.exec("COMMIT") catch {
        @sqlite.SqliteError(msg) => {
          db.exec("ROLLBACK") catch {
            _ => ()
          }
          db.close() catch {
            _ => ()
          }
          raise StoreError("schema init commit failed: " + msg)
        }
      }
    } else {
      db.exec("COMMIT") catch {
        @sqlite.SqliteError(msg) => {
          db.close() catch {
            _ => ()
          }
          raise StoreError(msg)
        }
      }
    }
    let after = scalar_int(db, "PRAGMA user_version") catch {
      @sqlite.SqliteError(msg) => {
        db.close() catch {
          _ => ()
        }
        raise StoreError(msg)
      }
    }
    if after != SCHEMA_VERSION.to_int64() {
      db.close() catch {
        _ => ()
      }
      raise StoreError("schema init ended at user_version " + after.to_string())
    }
  } else if version != SCHEMA_VERSION.to_int64() {
    db.close() catch {
      _ => ()
    }
    raise StoreError(
      "unsupported schema user_version " + version.to_string() + "; expected 12",
    )
  }
  // WAL is a shared-data requirement; journal_mode returns a row, exec ignores it.
  db.exec("PRAGMA journal_mode=WAL") catch {
    @sqlite.SqliteError(msg) => {
      db.close() catch {
        _ => ()
      }
      raise StoreError(msg)
    }
  }
  { db, }
}

///|
/// Open an existing v12 database read-only; never creates schema, never changes journal mode.
pub fn Store::open_readonly(path : String) -> Store raise StoreError {
  let db = @sqlite.Db::open_readonly(path) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
  db.busy_timeout(5000)
  let version = scalar_int(db, "PRAGMA user_version") catch {
    @sqlite.SqliteError(msg) => {
      db.close() catch {
        _ => ()
      }
      raise StoreError(msg)
    }
  }
  if version != SCHEMA_VERSION.to_int64() {
    db.close() catch {
      _ => ()
    }
    raise StoreError(
      "unsupported schema user_version " + version.to_string() + "; expected 12",
    )
  }
  { db, }
}

///|
pub fn Store::user_version(self : Store) -> Int64 raise StoreError {
  scalar_int(self.db, "PRAGMA user_version") catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Store::integrity_check(self : Store) -> String raise StoreError {
  scalar_text(self.db, "PRAGMA integrity_check") catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Store::exec(self : Store, sql : String) -> Unit raise StoreError {
  self.db.exec(sql) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub struct Stmt {
  priv inner : @sqlite.Stmt
}

///|
pub fn Store::prepare(self : Store, sql : String) -> Stmt raise StoreError {
  let inner = self.db.prepare(sql) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
  { inner, }
}

///|
pub fn Stmt::bind_text(
  self : Stmt,
  index : Int32,
  value : String,
) -> Unit raise StoreError {
  self.inner.bind_text(index, value) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Stmt::bind_int(
  self : Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise StoreError {
  self.inner.bind_int(index, value) catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Stmt::step(self : Stmt) -> Bool raise StoreError {
  self.inner.step() catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Stmt::column_text(self : Stmt, index : Int32) -> String {
  self.inner.column_text(index)
}

///|
pub fn Stmt::column_int(self : Stmt, index : Int32) -> Int64 {
  self.inner.column_int(index)
}

///|
pub fn Stmt::finalize(self : Stmt) -> Unit {
  self.inner.finalize()
}

///|
pub fn Stmt::reset(self : Stmt) -> Unit raise StoreError {
  self.inner.reset() catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}

///|
pub fn Store::last_insert_rowid(self : Store) -> Int64 {
  self.db.last_insert_rowid()
}

///|
pub fn Store::close(self : Store) -> Unit raise StoreError {
  self.db.close() catch {
    @sqlite.SqliteError(msg) => raise StoreError(msg)
  }
}
