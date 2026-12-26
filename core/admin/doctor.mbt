///|
/// Run an integer query and return (ok, value, error message). Never raises:
/// doctor reports database problems as text.
fn attempt_int(store : @store.Store, sql : String) -> (Bool, Int64, String) {
  (true, query_int(store, sql, []), "") catch {
    AdminError(msg) => (false, 0L, msg)
  }
}

///|
/// Run a text query and collect every row of the first column.
fn attempt_text_rows(
  store : @store.Store,
  sql : String,
) -> (Bool, Array[String], String) {
  let rows : Array[String] = []
  let error = try {
    with_stmt(store, sql, fn(stmt) raise AdminError {
      while stmt_step(stmt) {
        rows.push(stmt.column_text(0))
      }
    })
    ""
  } catch {
    AdminError(msg) => msg
  }
  (error == "", rows, error)
}

///|
fn table_exists(store : @store.Store, name : String) -> Bool {
  let (ok, value, _) = attempt_int(
    store,
    "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = '" +
    name +
    "'",
  )
  ok && value > 0L
}

///|
/// Read-only health check. Never writes to the database and never panics:
/// every problem is reported in the returned text and listed under "issues".
///
/// Checks: PRAGMA user_version (must be 12), PRAGMA integrity_check, FTS5
/// availability, and the presence/row counts of the core tables.
/// The signature keeps AdminError so callers share one error type; problems do
/// not raise.
pub fn doctor(store : @store.Store) -> String raise AdminError {
  let expected = @store.SCHEMA_VERSION.to_int64()
  let issues : Array[String] = []
  let mut out = "context-moon doctor\n"

  // 1. schema version
  let (uv_ok, uv, uv_err) = attempt_int(store, "PRAGMA user_version")
  if !uv_ok {
    out += "user_version = ERROR: " + uv_err + "\n"
    issues.push("user_version query failed: " + uv_err)
  } else if uv == expected {
    out += "user_version = " +
      uv.to_string() +
      " (expected " +
      expected.to_string() +
      ")\n"
  } else {
    out += "user_version = " +
      uv.to_string() +
      " (expected " +
      expected.to_string() +
      ") FAIL\n"
    issues.push(
      "user_version is " + uv.to_string() + ", expected " + expected.to_string(),
    )
  }

  // 2. structural integrity
  let (ic_ok, ic_rows, ic_err) = attempt_text_rows(
    store, "PRAGMA integrity_check",
  )
  if !ic_ok {
    out += "integrity_check = ERROR: " + ic_err + "\n"
    issues.push("integrity_check failed: " + ic_err)
  } else if ic_rows.length() == 1 && ic_rows[0] == "ok" {
    out += "integrity_check = ok\n"
  } else {
    let joined = ic_rows.join(" | ")
    out += "integrity_check = PROBLEMS: " + joined + "\n"
    issues.push("integrity_check reported problems: " + joined)
  }

  // 3. FTS5 availability: compile option + a real FTS5 virtual table read
  let (opt_ok, opt_value, opt_err) = attempt_int(
    store, "SELECT sqlite_compileoption_used('ENABLE_FTS5')",
  )
  let (vocab_ok, vocab_terms, vocab_err) = attempt_int(
    store, "SELECT count(*) FROM chunks_vocab",
  )
  let fts5_ok = opt_ok && opt_value == 1L && vocab_ok
  if fts5_ok {
    out += "fts5 = ok (ENABLE_FTS5, chunks_vocab readable, terms=" +
      vocab_terms.to_string() +
      ")\n"
  } else {
    let mut detail = ""
    if !opt_ok {
      detail += "compile_option query failed: " + opt_err + "; "
    } else if opt_value != 1L {
      detail += "ENABLE_FTS5 not compiled in; "
    }
    if !vocab_ok {
      detail += "chunks_vocab unreadable: " + vocab_err + "; "
    }
    out += "fts5 = PROBLEMS: " + detail + "\n"
    issues.push("fts5 unavailable: " + detail)
  }

  // 4. core tables
  let tables : Array[String] = [
    "events", "meta", "sources", "chunks", "chunks_tri", "chunks_vocab", "line_units",
  ]
  for name in tables {
    if !table_exists(store, name) {
      out += "table." + name + " = MISSING\n"
      issues.push("required table is missing: " + name)
    } else if name == "chunks_vocab" {
      let (ok, terms, err) = attempt_int(
        store, "SELECT count(*) FROM chunks_vocab",
      )
      if ok {
        out += "table.chunks_vocab = present terms=" + terms.to_string() + "\n"
      } else {
        out += "table.chunks_vocab = present terms=ERROR: " + err + "\n"
        issues.push("cannot read table chunks_vocab: " + err)
      }
    } else {
      let (ok, rows, err) = attempt_int(store, "SELECT count(*) FROM " + name)
      if ok {
        out += "table." + name + " = present rows=" + rows.to_string() + "\n"
      } else {
        out += "table." + name + " = present rows=ERROR: " + err + "\n"
        issues.push("cannot read table " + name + ": " + err)
      }
    }
  }

  if issues.length() == 0 {
    out += "issues = none\n"
    out += "result = OK\n"
  } else {
    out += "issues = " + issues.length().to_string() + "\n"
    for issue in issues {
      out += "  - " + issue + "\n"
    }
    out += "result = PROBLEMS\n"
  }
  out
}
