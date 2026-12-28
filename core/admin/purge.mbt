///|
fn purge_tri_and_chunks(
  store : @store.Store,
  where_clause : String,
  binds : Array[String],
) -> Unit raise AdminError {
  // chunks_tri is a contentless FTS5 table: DELETE is not allowed. Use the
  // FTS5 'delete' command with the original rowid/body/title from chunks. Use
  // set-based SQL so purge does not pay one prepared-statement round trip per
  // chunk.
  run_bound(
    store,
    "INSERT INTO chunks_tri(chunks_tri, rowid, body, title) SELECT 'delete', rowid, body, title FROM chunks WHERE " +
    where_clause,
    binds,
    None,
  )
  run_bound(store, "DELETE FROM chunks WHERE " + where_clause, binds, None)
}

///|
/// Validate the FTS5 indexes involved in purge. Raises AdminError (and rolls the
/// transaction back) when an index is inconsistent.
/// Intentionally kept on every purge (upstream does not do this): chunks_tri is
/// contentless and deletion depends on explicit 'delete' commands, so checking
/// before COMMIT prevents a purge from committing a damaged FTS index.
fn check_fts_indexes(store : @store.Store) -> Unit raise AdminError {
  exec_sql(store, "INSERT INTO chunks(chunks) VALUES('integrity-check')")
  exec_sql(
    store, "INSERT INTO chunks_tri(chunks_tri) VALUES('integrity-check')",
  )
  exec_sql(
    store, "INSERT INTO line_units(line_units) VALUES('integrity-check')",
  )
}

///|
fn rollback_quietly(store : @store.Store) -> Unit {
  store.exec("ROLLBACK") catch {
    @store.StoreError(_) => ()
  }
}

///|
fn purge_line(out : String, key : String, value : Int64) -> String {
  out + "  " + key + " = " + value.to_string() + "\n"
}

///|
fn purge_session(
  store : @store.Store,
  session_id : String,
) -> String raise AdminError {
  let binds : Array[String] = [session_id]
  exec_sql(store, "BEGIN IMMEDIATE")
  let summary = try {
    let events = query_int(
      store, "SELECT count(*) FROM events WHERE session_id = ?", binds,
    )
    let sources = query_int(
      store, "SELECT count(*) FROM sources WHERE session_id = ?", binds,
    )
    let units = query_int(
      store, "SELECT count(*) FROM line_units WHERE session_id = ?", binds,
    )
    let chunks = query_int(
      store, "SELECT count(*) FROM chunks WHERE session_id = ?", binds,
    )
    purge_tri_and_chunks(store, "session_id = ?", binds)
    run_bound(
      store,
      "DELETE FROM line_units WHERE session_id = ?",
      [session_id],
      None,
    )
    run_bound(
      store,
      "DELETE FROM sources WHERE session_id = ?",
      [session_id],
      None,
    )
    run_bound(
      store,
      "DELETE FROM events WHERE session_id = ?",
      [session_id],
      None,
    )
    check_fts_indexes(store)
    exec_sql(store, "COMMIT")
    let mut out = "purged [session_id=" + session_id + "]\n"
    out = purge_line(out, "events", events)
    out = purge_line(out, "sources", sources)
    out = purge_line(out, "chunks", chunks)
    out = purge_line(out, "chunks_tri", chunks)
    out = purge_line(out, "line_units", units)
    out
  } catch {
    AdminError(msg) => {
      rollback_quietly(store)
      raise AdminError(msg)
    }
  }
  summary
}

///|
fn purge_source(
  store : @store.Store,
  label : String,
) -> String raise AdminError {
  let binds : Array[String] = [label]
  exec_sql(store, "BEGIN IMMEDIATE")
  let summary = try {
    let sources = query_int(
      store, "SELECT count(*) FROM sources WHERE label = ?", binds,
    )
    let units = query_int(
      store, "SELECT count(*) FROM line_units WHERE source_id IN (SELECT id FROM sources WHERE label = ?)",
      binds,
    )
    let chunks = query_int(
      store, "SELECT count(*) FROM chunks WHERE source_id IN (SELECT id FROM sources WHERE label = ?)",
      binds,
    )
    purge_tri_and_chunks(
      store, "source_id IN (SELECT id FROM sources WHERE label = ?)", binds,
    )
    run_bound(
      store,
      "DELETE FROM line_units WHERE source_id IN (SELECT id FROM sources WHERE label = ?)",
      [label],
      None,
    )
    run_bound(store, "DELETE FROM sources WHERE label = ?", [label], None)
    check_fts_indexes(store)
    exec_sql(store, "COMMIT")
    let mut out = "purged [source=" + label + "]\n"
    out = purge_line(out, "events", 0L)
    out = purge_line(out, "sources", sources)
    out = purge_line(out, "chunks", chunks)
    out = purge_line(out, "chunks_tri", chunks)
    out = purge_line(out, "line_units", units)
    out
  } catch {
    AdminError(msg) => {
      rollback_quietly(store)
      raise AdminError(msg)
    }
  }
  summary
}

///|
fn purge_project(store : @store.Store) -> String raise AdminError {
  let none : Array[String] = []
  exec_sql(store, "BEGIN IMMEDIATE")
  let summary = try {
    let events = query_int(store, "SELECT count(*) FROM events", none)
    let sources = query_int(store, "SELECT count(*) FROM sources", none)
    let units = query_int(store, "SELECT count(*) FROM line_units", none)
    let chunks = query_int(store, "SELECT count(*) FROM chunks", none)
    let tri = query_int(store, "SELECT count(*) FROM chunks_tri", none)
    // delete-all is the FTS5 command for clearing a contentless table.
    exec_sql(store, "INSERT INTO chunks_tri(chunks_tri) VALUES('delete-all')")
    exec_sql(store, "DELETE FROM chunks")
    exec_sql(store, "DELETE FROM line_units")
    exec_sql(store, "DELETE FROM sources")
    exec_sql(store, "DELETE FROM events")
    check_fts_indexes(store)
    exec_sql(store, "COMMIT")
    let mut out = "purged [project=true]\n"
    out = purge_line(out, "events", events)
    out = purge_line(out, "sources", sources)
    out = purge_line(out, "chunks", chunks)
    out = purge_line(out, "chunks_tri", tri)
    out = purge_line(out, "line_units", units)
    out
  } catch {
    AdminError(msg) => {
      rollback_quietly(store)
      raise AdminError(msg)
    }
  }
  summary
}

///|
/// Delete indexed data in one transaction.
///
/// Exactly one selector must be supplied:
/// - session_id: removes that session's events, sources, chunks, chunks_tri and line_units.
/// - source: removes every source with that label plus its chunks, chunks_tri and
///   line_units rows (events are session-scoped and are left untouched).
/// - project=true: removes all rows from events, sources, chunks, chunks_tri and line_units.
///
/// meta is never touched, and no other session/worktree is removed by the
/// session_id or source forms.
pub fn purge(
  store : @store.Store,
  session_id : String?,
  source : String?,
  project : Bool,
) -> String raise AdminError {
  match (session_id, source, project) {
    (Some(sid), None, false) => {
      if sid.trim() == "" {
        raise AdminError("purge: session_id must not be empty")
      }
      purge_session(store, sid)
    }
    (None, Some(label), false) => {
      if label.trim() == "" {
        raise AdminError("purge: source must not be empty")
      }
      purge_source(store, label)
    }
    (None, None, true) => purge_project(store)
    _ =>
      raise AdminError(
        "purge: exactly one of session_id, source, or project=true is required",
      )
  }
}
