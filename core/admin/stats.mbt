///|
fn stats_line(out : String, key : String, value : Int64) -> String {
  out + key + " = " + value.to_string() + "\n"
}

///|
fn session_stats_block(
  store : @store.Store,
  session_id : String,
) -> String raise AdminError {
  let binds : Array[String] = [session_id]
  let sources = query_int(
    store, "SELECT count(*) FROM sources WHERE session_id = ?", binds,
  )
  let chunks = query_int(
    store, "SELECT count(*) FROM chunks WHERE session_id = ?", binds,
  )
  let line_units = query_int(
    store, "SELECT count(*) FROM line_units WHERE session_id = ?", binds,
  )
  let events = query_int(
    store, "SELECT count(*) FROM events WHERE session_id = ?", binds,
  )
  // saved bytes: only count rows where sandbox_bytes >= returned_bytes.
  let sandbox = query_int(
    store, "SELECT COALESCE(SUM(sandbox_bytes), 0) FROM events WHERE session_id = ?",
    binds,
  )
  let returned = query_int(
    store, "SELECT COALESCE(SUM(returned_bytes), 0) FROM events WHERE session_id = ?",
    binds,
  )
  let saved = query_int(
    store, "SELECT COALESCE(SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END), 0) FROM events WHERE session_id = ?",
    binds,
  )
  let mut out = "[scope=session session_id=" + session_id + "]\n"
  out = stats_line(out, "sources", sources)
  out = stats_line(out, "chunks", chunks)
  out = stats_line(out, "line_units", line_units)
  out = stats_line(out, "events", events)
  out = stats_line(out, "sandbox_bytes", sandbox)
  out = stats_line(out, "returned_bytes", returned)
  out = stats_line(out, "saved_bytes", saved)
  out
}

///|
fn project_stats_block(store : @store.Store) -> String raise AdminError {
  let none : Array[String] = []
  let sessions = query_int(
    store, "SELECT count(*) FROM (SELECT session_id FROM sources UNION SELECT session_id FROM events)",
    none,
  )
  let sources = query_int(store, "SELECT count(*) FROM sources", none)
  let chunks = query_int(store, "SELECT count(*) FROM chunks", none)
  let chunks_tri = query_int(store, "SELECT count(*) FROM chunks_tri", none)
  let vocab_terms = query_int(store, "SELECT count(*) FROM chunks_vocab", none)
  let line_units = query_int(store, "SELECT count(*) FROM line_units", none)
  let events = query_int(store, "SELECT count(*) FROM events", none)
  let sandbox = query_int(
    store, "SELECT COALESCE(SUM(sandbox_bytes), 0) FROM events", none,
  )
  let returned = query_int(
    store, "SELECT COALESCE(SUM(returned_bytes), 0) FROM events", none,
  )
  let saved = query_int(
    store, "SELECT COALESCE(SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END), 0) FROM events",
    none,
  )
  let mut out = "[scope=project]\n"
  out = stats_line(out, "sessions", sessions)
  out = stats_line(out, "sources", sources)
  out = stats_line(out, "chunks", chunks)
  out = stats_line(out, "chunks_tri", chunks_tri)
  out = stats_line(out, "vocab_terms", vocab_terms)
  out = stats_line(out, "line_units", line_units)
  out = stats_line(out, "events", events)
  out = stats_line(out, "sandbox_bytes", sandbox)
  out = stats_line(out, "returned_bytes", returned)
  out = stats_line(out, "saved_bytes", saved)
  out
}

///|
/// Read-only aggregate stats computed by SQL over the shared database.
/// Reports the requested session block plus project totals.
pub fn stats(
  store : @store.Store,
  session_id : String,
) -> String raise AdminError {
  let mut out = "context-moon stats\n"
  out += session_stats_block(store, session_id)
  out += project_stats_block(store)
  out
}
