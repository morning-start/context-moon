///|
/// Errors from the admin operations (stats / purge / doctor).
pub(all) suberror AdminError {
  AdminError(String)
}

///|
fn stmt_prepare(
  store : @store.Store,
  sql : String,
) -> @store.Stmt raise AdminError {
  store.prepare(sql) catch {
    @store.StoreError(msg) => raise AdminError(msg)
  }
}

///|
fn stmt_bind_text(
  stmt : @store.Stmt,
  index : Int32,
  value : String,
) -> Unit raise AdminError {
  stmt.bind_text(index, value) catch {
    @store.StoreError(msg) => raise AdminError(msg)
  }
}

///|
fn stmt_bind_int(
  stmt : @store.Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise AdminError {
  stmt.bind_int(index, value) catch {
    @store.StoreError(msg) => raise AdminError(msg)
  }
}

///|
fn stmt_step(stmt : @store.Stmt) -> Bool raise AdminError {
  stmt.step() catch {
    @store.StoreError(msg) => raise AdminError(msg)
  }
}

///|
/// Run one statement with a closure, always finalizing the statement.
fn with_stmt(
  store : @store.Store,
  sql : String,
  body : (@store.Stmt) -> Unit raise AdminError,
) -> Unit raise AdminError {
  let stmt = stmt_prepare(store, sql)
  body(stmt) catch {
    AdminError(msg) => {
      stmt.finalize()
      raise AdminError(msg)
    }
  }
  stmt.finalize()
}

///|
fn exec_sql(store : @store.Store, sql : String) -> Unit raise AdminError {
  store.exec(sql) catch {
    @store.StoreError(msg) => raise AdminError(msg)
  }
}

///|
/// Run a statement whose only result is reached by step() once (INSERT/UPDATE/DELETE).
fn run_bound(
  store : @store.Store,
  sql : String,
  text_binds : Array[String],
  int_binds : Array[Int64]?,
) -> Unit raise AdminError {
  with_stmt(store, sql, fn(stmt) raise AdminError {
    let mut i = 1
    for value in text_binds {
      stmt_bind_text(stmt, i, value)
      i += 1
    }
    match int_binds {
      Some(values) =>
        for value in values {
          stmt_bind_int(stmt, i, value)
          i += 1
        }
      None => ()
    }
    ignore(stmt_step(stmt))
  })
}

///|
/// First column (integer) of the first row of a query with optional text binds.
fn query_int(
  store : @store.Store,
  sql : String,
  binds : Array[String],
) -> Int64 raise AdminError {
  let stmt = stmt_prepare(store, sql)
  let value = try {
    let mut i = 1
    for value in binds {
      stmt_bind_text(stmt, i, value)
      i += 1
    }
    if stmt_step(stmt) {
      stmt.column_int(0)
    } else {
      0L
    }
  } catch {
    AdminError(msg) => {
      stmt.finalize()
      raise AdminError(msg)
    }
  }
  stmt.finalize()
  value
}
