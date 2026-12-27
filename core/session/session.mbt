///|
pub(all) suberror SessionError {
  SessionError(String)
}

///|
pub let state_budget : Int32 = 2048

///|
fn fail(message : String) -> SessionError {
  SessionError(message)
}

///|
fn step(stmt : @store.Stmt) -> Bool raise SessionError {
  stmt.step() catch {
    @store.StoreError(m) => raise fail(m)
  }
}

///|
fn prepare(
  store : @store.Store,
  sql : String,
) -> @store.Stmt raise SessionError {
  store.prepare(sql) catch {
    @store.StoreError(m) => raise fail(m)
  }
}

///|
fn bind_text(
  stmt : @store.Stmt,
  index : Int32,
  value : String,
) -> Unit raise SessionError {
  stmt.bind_text(index, value) catch {
    @store.StoreError(m) => raise fail(m)
  }
}

///|
fn bind_int(
  stmt : @store.Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise SessionError {
  stmt.bind_int(index, value) catch {
    @store.StoreError(m) => raise fail(m)
  }
}

///|
fn exec(store : @store.Store, sql : String) -> Unit raise SessionError {
  store.exec(sql) catch {
    @store.StoreError(m) => raise fail(m)
  }
}

///|
/// Register a session hint in shared meta (same key shape as upstream's hint).
pub fn start(
  store : @store.Store,
  session_id : String,
) -> String raise SessionError {
  let key = "hint:" + session_id + ":resume-hint"
  let seen = prepare(store, "SELECT value FROM meta WHERE key = ?")
  bind_text(seen, 1, key)
  let already = step(seen)
  seen.finalize()
  if already {
    return ""
  }
  let stmt = prepare(
    store, "INSERT INTO meta(key, value) VALUES (?, '1') ON CONFLICT(key) DO UPDATE SET value='1'",
  )
  bind_text(stmt, 1, key)
  let _ = step(stmt)
  stmt.finalize()
  "This session may have run before. Call ctx_resume for a summary of what happened."
}

///|
pub fn prompt(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  text : String,
) -> Unit raise SessionError {
  if text == "" {
    return
  }
  exec(store, "BEGIN IMMEDIATE")
  let stmt = prepare(
    store, "INSERT INTO events(session_id, worktree, agent, kind, ok, body, turn, created_at, accessed_at) VALUES (?, ?, ?, 'prompt', 1, ?, 0, ?, ?)",
  )
  let now = @env.now().reinterpret_as_int64()
  bind_text(stmt, 1, session_id)
  bind_text(stmt, 2, worktree)
  bind_text(stmt, 3, agent)
  bind_text(stmt, 4, text)
  bind_int(stmt, 5, now)
  bind_int(stmt, 6, now)
  let _ = step(stmt)
  stmt.finalize()
  exec(store, "COMMIT")
}

///|
fn byte_len(s : String) -> Int32 {
  @utf8.encode(s).length()
}

///|
/// Deterministic, bounded state block built only from the session's journal.
/// Every event line is either whole or a pointer (`ctx_resume(seq=N)`); no
/// line is cut in the middle.
pub fn state_block(
  store : @store.Store,
  session_id : String,
) -> String raise SessionError {
  let stmt = prepare(
    store, "SELECT seq, kind, COALESCE(tool, ''), COALESCE(body, ''), COALESCE(bytes, 0) FROM events WHERE session_id = ? ORDER BY seq DESC LIMIT 40",
  )
  bind_text(stmt, 1, session_id)
  let lines : Array[String] = []
  while step(stmt) {
    let seq = stmt.column_int(0)
    let kind = stmt.column_text(1)
    let tool = stmt.column_text(2)
    let body = stmt.column_text(3)
    let bytes = stmt.column_int(4)
    let label = if tool != "" { kind + "[" + tool + "]" } else { kind }
    // Inline whole body only for short prompt rows; other kinds are pointers.
    if kind == "prompt" && bytes <= 160L && body != "" {
      lines.push(
        "#" +
        seq.to_string() +
        " " +
        label +
        ": " +
        body.replace_all(old="\n", new=" "),
      )
    } else if bytes > 0L {
      lines.push(
        "#" +
        seq.to_string() +
        " " +
        label +
        " (" +
        bytes.to_string() +
        " bytes) -> ctx_resume(seq=" +
        seq.to_string() +
        ")",
      )
    } else {
      lines.push("#" + seq.to_string() + " " + label)
    }
  }
  stmt.finalize()
  let header = "Context Mode state (session " + session_id + "):"
  let mut out = header
  for line in lines {
    let candidate = out + "\n" + line
    if byte_len(candidate) <= state_budget {
      out = candidate
    } else {
      break
    }
  }
  if out == header {
    out = header + "\n(no journal events yet)"
  }
  out
}
