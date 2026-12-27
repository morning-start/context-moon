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
fn count(store : @store.Store, sql : String) -> Int64 raise @store.StoreError {
  let stmt = store.prepare(sql)
  let ok = stmt.step()
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn run(path : String) -> Unit raise @store.StoreError {
  let store = @store.Store::open(path)
  check(store.user_version() == 12L, "fresh_user_version_12")
  for
    name in [
      "events", "meta", "sources", "chunks", "chunks_tri", "chunks_vocab", "line_units",
    ] {
    check(
      count(
        store,
        "SELECT count(*) FROM sqlite_master WHERE name = '" + name + "'",
      ) ==
      1L,
      "table_" + name,
    )
  }
  check(store.integrity_check() == "ok", "integrity_check_ok")

  // Write one event/source/chunk and read it back through FTS5.
  store.exec("BEGIN IMMEDIATE")
  store.exec(
    "INSERT INTO events(session_id, worktree, agent, kind, ok, body, turn, created_at, accessed_at) VALUES ('probe-session', 'E:/probe', 'context-moon', 'prompt', 1, 'fresh store probe quillfeather', 0, 1, 1)",
  )
  store.exec(
    "INSERT INTO sources(session_id, worktree, agent, kind, label, bytes_total, chunk_count, created_ts, created_at, accessed_ts) VALUES ('probe-session', 'E:/probe', 'context-moon', 'content', 'context-moon:fresh-probe', 32, 1, 1, '2026-12-26T05:20:00.000Z', 1)",
  )
  let source_id = count(store, "SELECT last_insert_rowid()")
  let chunk = store.prepare(
    "INSERT INTO chunks(source_id, session_id, worktree, agent, ord, body, title) VALUES (?, 'probe-session', 'E:/probe', 'context-moon', 0, 'fresh store probe quillfeather', '')",
  )
  chunk.bind_int(1, source_id)
  let _ = chunk.step()
  chunk.finalize()
  let chunk_id = count(store, "SELECT last_insert_rowid()")
  let tri = store.prepare(
    "INSERT INTO chunks_tri(rowid, body, title) VALUES (?, 'fresh store probe quillfeather', '')",
  )
  tri.bind_int(1, chunk_id)
  let _ = tri.step()
  tri.finalize()
  store.exec("COMMIT")

  check(
    count(
      store, "SELECT count(*) FROM events WHERE session_id = 'probe-session'",
    ) ==
    1L,
    "event_written",
  )
  check(
    count(
      store, "SELECT count(*) FROM sources WHERE label = 'context-moon:fresh-probe'",
    ) ==
    1L,
    "source_written",
  )
  let q = store.prepare("SELECT body FROM chunks WHERE chunks MATCH ?")
  q.bind_text(1, "quillfeather")
  let found = q.step()
  let body = if found { q.column_text(0) } else { "" }
  q.finalize()
  check(body == "fresh store probe quillfeather", "chunk_fts_readback")
  check(store.integrity_check() == "ok", "integrity_check_after_write")
  store.close()
  println("STORE_OK")
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    fail("usage: store_probe <new db path>")
  }
  run(args[1]) catch {
    @store.StoreError(message) => fail(message)
  }
}
