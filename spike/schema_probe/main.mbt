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
fn one_text(
  db : @sqlite.Db,
  sql : String,
  param : String,
) -> String raise @sqlite.SqliteError {
  let stmt = db.prepare(sql)
  stmt.bind_text(1, param)
  let ok = stmt.step()
  let value = if ok { stmt.column_text(0) } else { "" }
  stmt.finalize()
  value
}

///|
fn one_int(
  db : @sqlite.Db,
  sql : String,
  param : String,
) -> Int64 raise @sqlite.SqliteError {
  let stmt = db.prepare(sql)
  stmt.bind_text(1, param)
  let ok = stmt.step()
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn run(path : String) -> Unit raise @sqlite.SqliteError {
  let db = @sqlite.Db::open(path)
  db.busy_timeout(5000)

  // 1. Read what upstream wrote (schema v12 fixture).
  check(scalar_int(db, "PRAGMA user_version") == 12L, "user_version_12")
  check(
    scalar_int(
      db, "SELECT count(*) FROM events WHERE session_id = 'fixture-session'",
    ) ==
    2L,
    "read_upstream_events",
  )
  check(
    scalar_text(
      db, "SELECT body FROM events WHERE session_id = 'fixture-session' AND kind = 'prompt'",
    ).contains("shared SQLite context index"),
    "read_upstream_prompt",
  )
  check(
    scalar_int(
      db, "SELECT count(*) FROM sources WHERE session_id = 'fixture-session'",
    ) ==
    1L,
    "read_upstream_sources",
  )
  check(
    scalar_int(
      db, "SELECT count(*) FROM chunks WHERE session_id = 'fixture-session'",
    ) ==
    120L,
    "read_upstream_chunks",
  )
  check(
    one_text(db, "SELECT body FROM chunks WHERE chunks MATCH ?", "porter").contains(
      "sqlite fts5",
    ),
    "fts_query_upstream_chunks",
  )
  check(
    one_int(
      db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH ?", "tokenizer",
    ) >
    0L,
    "fts_trigram_upstream_chunks",
  )

  // 2. Write rows in the same tables in one transaction (full content committed).
  let worktree = scalar_text(
    db, "SELECT worktree FROM events WHERE session_id = 'fixture-session' LIMIT 1",
  )
  db.exec("BEGIN IMMEDIATE")
  let ev = db.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, ok, body, turn, created_at, accessed_at) VALUES (?, ?, ?, 'prompt', 1, ?, 0, ?, ?)",
  )
  ev.bind_text(1, "moon-write-session")
  ev.bind_text(2, worktree)
  ev.bind_text(3, "context-moon")
  ev.bind_text(4, "context-moon write probe quillfeather")
  ev.bind_int(5, 1798261800000L)
  ev.bind_int(6, 1798261800000L)
  let _ = ev.step()
  ev.finalize()

  let body = "context moon write probe quillfeather"
  let src = db.prepare(
    "INSERT INTO sources(session_id, worktree, agent, kind, label, bytes_total, chunk_count, created_ts, created_at, accessed_ts, unit_lo, unit_hi, chunk_lo, chunk_hi) VALUES (?, ?, ?, 'content', ?, ?, 1, ?, ?, ?, ?, ?, 1, 1)",
  )
  src.bind_text(1, "moon-write-session")
  src.bind_text(2, worktree)
  src.bind_text(3, "context-moon")
  src.bind_text(4, "context-moon:write-probe")
  src.bind_int(5, body.length().to_int64())
  src.bind_int(6, 1798261800000L)
  src.bind_text(7, "2026-12-26T05:10:00.000Z")
  src.bind_int(8, 1798261800000L)
  src.bind_int(9, 1L)
  src.bind_int(10, 1L)
  let _ = src.step()
  src.finalize()
  let source_id = scalar_int(db, "SELECT last_insert_rowid()")

  let chunk = db.prepare(
    "INSERT INTO chunks(source_id, session_id, worktree, agent, ord, body, title) VALUES (?, ?, ?, ?, 0, ?, '')",
  )
  chunk.bind_int(1, source_id)
  chunk.bind_text(2, "moon-write-session")
  chunk.bind_text(3, worktree)
  chunk.bind_text(4, "context-moon")
  chunk.bind_text(5, body)
  let _ = chunk.step()
  chunk.finalize()
  let chunk_id = scalar_int(db, "SELECT last_insert_rowid()")

  let tri = db.prepare(
    "INSERT INTO chunks_tri(rowid, body, title) VALUES (?, ?, '')",
  )
  tri.bind_int(1, chunk_id)
  tri.bind_text(2, body)
  let _ = tri.step()
  tri.finalize()

  let unit = db.prepare(
    "INSERT INTO line_units(body, source_id, session_id, ord) VALUES (?, ?, ?, 0)",
  )
  unit.bind_text(1, body)
  unit.bind_int(2, source_id)
  unit.bind_text(3, "moon-write-session")
  let _ = unit.step()
  unit.finalize()
  db.exec("COMMIT")

  // 3. Read our own rows back and check integrity.
  check(
    scalar_int(
      db, "SELECT count(*) FROM events WHERE session_id = 'moon-write-session'",
    ) ==
    1L,
    "own_event_written",
  )
  check(
    scalar_int(
      db, "SELECT count(*) FROM sources WHERE label = 'context-moon:write-probe'",
    ) ==
    1L,
    "own_source_written",
  )
  check(
    one_text(db, "SELECT body FROM chunks WHERE chunks MATCH ?", "quillfeather") ==
    body,
    "own_chunk_fts_written",
  )
  check(scalar_text(db, "PRAGMA integrity_check") == "ok", "integrity_check_ok")
  db.close()
  println("SCHEMA_OK")
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    fail("usage: schema_probe <db path>")
  }
  run(args[1]) catch {
    @sqlite.SqliteError(message) => fail(message)
  }
}
