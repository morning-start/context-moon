///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
fn fail(message : String) -> Unit {
  println("FAIL: " + message)
  exit(1)
}

///|
fn check(condition : Bool, name : String) -> Unit {
  if condition {
    println("PASS " + name)
  } else {
    fail(name)
  }
}

///|
fn open_store(path : String) -> @store.Store raise @admin.AdminError {
  @store.Store::open(path) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn close_store(store : @store.Store) -> Unit raise @admin.AdminError {
  store.close() catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn exec(store : @store.Store, sql : String) -> Unit raise @admin.AdminError {
  store.exec(sql) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn count(store : @store.Store, sql : String) -> Int64 raise @admin.AdminError {
  let stmt = store.prepare(sql) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
  let ok = stmt.step() catch {
    @store.StoreError(msg) => {
      stmt.finalize()
      raise @admin.AdminError(msg)
    }
  }
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn b_text(
  stmt : @store.Stmt,
  index : Int32,
  value : String,
) -> Unit raise @admin.AdminError {
  stmt.bind_text(index, value) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn b_int(
  stmt : @store.Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise @admin.AdminError {
  stmt.bind_int(index, value) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn s_step(stmt : @store.Stmt) -> Bool raise @admin.AdminError {
  stmt.step() catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn insert_event(
  store : @store.Store,
  session_id : String,
  worktree : String,
  kind : String,
  body : String,
  turn : Int64,
  sandbox_bytes : Int64,
  returned_bytes : Int64,
) -> Unit raise @admin.AdminError {
  let stmt = store.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, body, turn, sandbox_bytes, returned_bytes, created_at, accessed_at) VALUES (?, ?, 'context-moon', ?, ?, ?, ?, ?, 1798261800000, 1798261800000)",
  ) catch {
    @store.StoreError(msg) => raise @admin.AdminError(msg)
  }
  b_text(stmt, 1, session_id)
  b_text(stmt, 2, worktree)
  b_text(stmt, 3, kind)
  b_text(stmt, 4, body)
  b_int(stmt, 5, turn)
  b_int(stmt, 6, sandbox_bytes)
  b_int(stmt, 7, returned_bytes)
  let _ = s_step(stmt)
  stmt.finalize()
}

///|
fn index_doc(
  store : @store.Store,
  session_id : String,
  worktree : String,
  label : String,
  content : String,
) -> Unit raise @admin.AdminError {
  let _ = @index.index_text(
    store, session_id, worktree, "context-moon", label, content,
  ) catch {
    @index.IndexError(msg) => raise @admin.AdminError(msg)
  }
}

///|
fn section_pairs(text : String, header : String) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let mut inside = false
  for raw in text.split("\n") {
    let line = raw.to_owned().trim()
    if line.length() == 0 {
      continue
    }
    if line.has_prefix("[") {
      inside = line == header
    } else if inside && line.contains(" = ") {
      let parts : Array[String] = []
      for part in line.split(" = ") {
        parts.push(part.to_owned())
      }
      if parts.length() == 2 {
        out.push((parts[0], parts[1]))
      }
    }
  }
  out
}

///|
fn field(pairs : Array[(String, String)], key : String) -> String {
  for pair in pairs {
    if pair.0 == key {
      return pair.1
    }
  }
  "<<missing " + key + ">>"
}

///|
fn run_setup(store : @store.Store) -> Unit raise @admin.AdminError {
  index_doc(
    store, "admin-sess-a", "E:/probe-a", "probe:a:one", "alphaone quillfeather\nsharedtoken alpha line",
  )
  index_doc(
    store, "admin-sess-a", "E:/probe-a", "probe:a:two", "alphatwo betaone",
  )
  index_doc(
    store, "admin-sess-b", "E:/probe-b", "probe:b:keep", "betatwo uniqueb\nsharedtoken beta line",
  )
  index_doc(
    store, "admin-sess-b", "E:/probe-b", "probe:b:drop", "dropme specialdrop",
  )
  index_doc(
    store, "admin-sess-c", "E:/probe-c", "probe:c:one", "gammaone gammaline",
  )
  insert_event(
    store, "admin-sess-a", "E:/probe-a", "cmd", "event a one", 0L, 1000L, 250L,
  )
  insert_event(
    store, "admin-sess-a", "E:/probe-a", "toolerr", "event a two", 1L, 500L, 750L,
  )
  insert_event(
    store, "admin-sess-b", "E:/probe-b", "prompt", "event b one", 0L, 400L, 100L,
  )
  insert_event(
    store, "admin-sess-c", "E:/probe-c", "index", "event c one", 0L, 300L, 50L,
  )
  let sources = count(store, "SELECT count(*) FROM sources")
  let chunks = count(store, "SELECT count(*) FROM chunks")
  let events = count(store, "SELECT count(*) FROM events")
  check(sources == 5L, "setup_sources_5")
  check(chunks == 7L, "setup_chunks_7")
  check(events == 4L, "setup_events_4")
  println(
    "SETUP_OK sources=" +
    sources.to_string() +
    " chunks=" +
    chunks.to_string() +
    " events=" +
    events.to_string(),
  )
}

///|
fn run_selftest(store : @store.Store) -> Unit raise @admin.AdminError {
  let sid = "admin-sess-a"
  let out = @admin.stats(store, sid)
  println(out)
  let s = section_pairs(out, "[scope=session session_id=" + sid + "]")
  let p = section_pairs(out, "[scope=project]")
  let cond = " WHERE session_id = 'admin-sess-a'"
  check(
    field(s, "sources") ==
    count(store, "SELECT count(*) FROM sources" + cond).to_string(),
    "stats_session_sources_equals_sql",
  )
  check(
    field(s, "chunks") ==
    count(store, "SELECT count(*) FROM chunks" + cond).to_string(),
    "stats_session_chunks_equals_sql",
  )
  check(
    field(s, "line_units") ==
    count(store, "SELECT count(*) FROM line_units" + cond).to_string(),
    "stats_session_line_units_equals_sql",
  )
  check(
    field(s, "events") ==
    count(store, "SELECT count(*) FROM events" + cond).to_string(),
    "stats_session_events_equals_sql",
  )
  check(
    field(s, "sandbox_bytes") ==
    count(store, "SELECT COALESCE(SUM(sandbox_bytes), 0) FROM events" + cond).to_string(),
    "stats_session_sandbox_bytes_equals_sql",
  )
  check(
    field(s, "returned_bytes") ==
    count(store, "SELECT COALESCE(SUM(returned_bytes), 0) FROM events" + cond).to_string(),
    "stats_session_returned_bytes_equals_sql",
  )
  check(
    field(s, "saved_bytes") ==
    count(
      store,
      "SELECT COALESCE(SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END), 0) FROM events" +
      cond,
    ).to_string(),
    "stats_session_saved_bytes_equals_sql",
  )
  // Known fixture values: the negative diff row (500 sandbox / 750 returned) contributes 0.
  check(field(s, "sources") == "2", "stats_session_sources_2")
  check(field(s, "chunks") == "3", "stats_session_chunks_3")
  check(field(s, "line_units") == "3", "stats_session_line_units_3")
  check(field(s, "events") == "2", "stats_session_events_2")
  check(field(s, "sandbox_bytes") == "1500", "stats_session_sandbox_1500")
  check(field(s, "returned_bytes") == "1000", "stats_session_returned_1000")
  check(field(s, "saved_bytes") == "750", "stats_session_saved_750")
  // Project totals, independently recomputed with SQL.
  check(
    field(p, "sessions") ==
    count(
      store, "SELECT count(*) FROM (SELECT session_id FROM sources UNION SELECT session_id FROM events)",
    ).to_string(),
    "stats_project_sessions_equals_sql",
  )
  check(
    field(p, "sources") ==
    count(store, "SELECT count(*) FROM sources").to_string(),
    "stats_project_sources_equals_sql",
  )
  check(
    field(p, "chunks") ==
    count(store, "SELECT count(*) FROM chunks").to_string(),
    "stats_project_chunks_equals_sql",
  )
  check(
    field(p, "line_units") ==
    count(store, "SELECT count(*) FROM line_units").to_string(),
    "stats_project_line_units_equals_sql",
  )
  check(
    field(p, "events") ==
    count(store, "SELECT count(*) FROM events").to_string(),
    "stats_project_events_equals_sql",
  )
  check(
    field(p, "chunks_tri") ==
    count(store, "SELECT count(*) FROM chunks_tri").to_string(),
    "stats_project_chunks_tri_equals_sql",
  )
  check(
    field(p, "vocab_terms") ==
    count(store, "SELECT count(*) FROM chunks_vocab").to_string(),
    "stats_project_vocab_terms_equals_sql",
  )
  check(
    field(p, "sandbox_bytes") ==
    count(store, "SELECT COALESCE(SUM(sandbox_bytes), 0) FROM events").to_string(),
    "stats_project_sandbox_bytes_equals_sql",
  )
  check(
    field(p, "returned_bytes") ==
    count(store, "SELECT COALESCE(SUM(returned_bytes), 0) FROM events").to_string(),
    "stats_project_returned_bytes_equals_sql",
  )
  check(
    field(p, "saved_bytes") ==
    count(
      store, "SELECT COALESCE(SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END), 0) FROM events",
    ).to_string(),
    "stats_project_saved_bytes_equals_sql",
  )
  check(field(p, "sessions") == "3", "stats_project_sessions_3")
  check(field(p, "sources") == "5", "stats_project_sources_5")
  check(field(p, "chunks") == "7", "stats_project_chunks_7")
  check(field(p, "chunks_tri") == "7", "stats_project_chunks_tri_7")
  check(field(p, "line_units") == "7", "stats_project_line_units_7")
  check(field(p, "events") == "4", "stats_project_events_4")
  check(field(p, "sandbox_bytes") == "2200", "stats_project_sandbox_2200")
  check(field(p, "returned_bytes") == "1150", "stats_project_returned_1150")
  check(field(p, "saved_bytes") == "1300", "stats_project_saved_1300")
  // doctor on the healthy database
  let d = @admin.doctor(store)
  check(
    d.contains("user_version = 12 (expected 12)"),
    "doctor_healthy_user_version",
  )
  check(d.contains("integrity_check = ok"), "doctor_healthy_integrity_ok")
  check(d.contains("fts5 = ok"), "doctor_healthy_fts5_ok")
  check(d.contains("result = OK"), "doctor_healthy_result_ok")
  check(d.contains("issues = none"), "doctor_healthy_issues_none")
}

///|
fn expect_admin_error(
  name : String,
  f : () -> Unit raise @admin.AdminError,
) -> Unit {
  let mut got = false
  f() catch {
    @admin.AdminError(_) => got = true
  }
  check(got, name)
}

///|
fn run_bad_args(store : @store.Store) -> Unit raise @admin.AdminError {
  let before_events = count(store, "SELECT count(*) FROM events")
  let before_sources = count(store, "SELECT count(*) FROM sources")
  let before_chunks = count(store, "SELECT count(*) FROM chunks")
  expect_admin_error("purge_no_selector_rejected", fn() raise @admin.AdminError {
    ignore(@admin.purge(store, None, None, false))
  })
  expect_admin_error("purge_session_and_source_rejected", fn() raise @admin.AdminError {
    ignore(
      @admin.purge(store, Some("admin-sess-a"), Some("probe:a:one"), false),
    )
  })
  expect_admin_error("purge_session_and_project_rejected", fn() raise @admin.AdminError {
    ignore(@admin.purge(store, Some("admin-sess-a"), None, true))
  })
  expect_admin_error("purge_source_and_project_rejected", fn() raise @admin.AdminError {
    ignore(@admin.purge(store, None, Some("probe:a:one"), true))
  })
  expect_admin_error("purge_empty_session_rejected", fn() raise @admin.AdminError {
    ignore(@admin.purge(store, Some("   "), None, false))
  })
  expect_admin_error("purge_blank_source_rejected", fn() raise @admin.AdminError {
    ignore(@admin.purge(store, None, Some("  "), false))
  })
  check(
    count(store, "SELECT count(*) FROM events") == before_events,
    "bad_args_events_unchanged",
  )
  check(
    count(store, "SELECT count(*) FROM sources") == before_sources,
    "bad_args_sources_unchanged",
  )
  check(
    count(store, "SELECT count(*) FROM chunks") == before_chunks,
    "bad_args_chunks_unchanged",
  )
}

///|
fn run_doctor_missing(store : @store.Store) -> Unit raise @admin.AdminError {
  exec(store, "DROP TABLE events")
  println(@admin.doctor(store))
}

///|
fn run_doctor_bad_version(store : @store.Store) -> Unit raise @admin.AdminError {
  exec(store, "PRAGMA user_version = 13")
  println(@admin.doctor(store))
}

///|
fn run_open_expect_error(path : String) -> Unit {
  let mut opened = false
  try {
    let store = @store.Store::open(path)
    opened = true
    store.close() catch {
      @store.StoreError(_) => ()
    }
  } catch {
    @store.StoreError(msg) => println("OPEN_ERROR_OK: " + msg)
  }
  if opened {
    fail("Store::open unexpectedly succeeded on a corrupt database")
  }
}

///|
fn run(args : Array[String]) -> Unit raise @admin.AdminError {
  if args.length() < 3 {
    fail(
      "usage: admin_probe <setup|selftest|stats|purge-session|purge-source|purge-project|bad-args|doctor|doctor-missing|doctor-bad-version|open-expect-error> <db path> [arg]",
    )
    return
  }
  let cmd = args[1]
  let path = args[2]
  if cmd == "open-expect-error" {
    run_open_expect_error(path)
    return
  }
  let store = open_store(path)
  try {
    if cmd == "setup" {
      run_setup(store)
      println("ADMIN_PROBE_OK")
    } else if cmd == "selftest" {
      run_selftest(store)
      println("SELFTEST_OK")
    } else if cmd == "stats" {
      let sid = if args.length() >= 4 { args[3] } else { "admin-sess-a" }
      println(@admin.stats(store, sid))
    } else if cmd == "purge-session" {
      let sid = if args.length() >= 4 { args[3] } else { "admin-sess-a" }
      println(@admin.purge(store, Some(sid), None, false))
    } else if cmd == "purge-source" {
      let label = if args.length() >= 4 { args[3] } else { "probe:b:drop" }
      println(@admin.purge(store, None, Some(label), false))
    } else if cmd == "purge-project" {
      println(@admin.purge(store, None, None, true))
    } else if cmd == "bad-args" {
      run_bad_args(store)
    } else if cmd == "doctor" {
      println(@admin.doctor(store))
    } else if cmd == "doctor-missing" {
      run_doctor_missing(store)
    } else if cmd == "doctor-bad-version" {
      run_doctor_bad_version(store)
    } else {
      fail("unknown subcommand: " + cmd)
    }
  } catch {
    @admin.AdminError(msg) => {
      store.close() catch {
        @store.StoreError(_) => ()
      }
      raise @admin.AdminError(msg)
    }
  }
  close_store(store)
}

///|
fn main {
  let args = @env.args()
  run(args) catch {
    @admin.AdminError(msg) => fail(msg)
  }
}
