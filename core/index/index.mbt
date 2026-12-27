///|
pub(all) suberror IndexError {
  IndexError(String)
}

///|
pub const MAX_CHUNK_BYTES : Int32 = 4096

///|
pub struct IndexResult {
  source_id : Int64
  chunk_count : Int32
  unit_count : Int32
  bytes_total : Int64
}

///|
pub struct SearchHit {
  rowid : Int64
  source_id : Int64
  session_id : String
  worktree : String
  ord : Int64
  snippet : String
  label : String
}

///|
pub struct LineHit {
  ord : Int64
  body : String
}

///|
pub struct TimelineRow {
  ts : Int64
  kind : String
  seq : Int64
  label : String
  body : String
}

///|
fn exec(store : @store.Store, sql : String) -> Unit raise IndexError {
  store.exec(sql) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
}

///|
fn prepare(store : @store.Store, sql : String) -> @store.Stmt raise IndexError {
  store.prepare(sql) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
}

///|
fn st_bind_text(
  stmt : @store.Stmt,
  index : Int32,
  value : String,
) -> Unit raise IndexError {
  stmt.bind_text(index, value) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
}

///|
fn st_bind_int(
  stmt : @store.Stmt,
  index : Int32,
  value : Int64,
) -> Unit raise IndexError {
  stmt.bind_int(index, value) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
}

///|
fn st_step(stmt : @store.Stmt) -> Bool raise IndexError {
  stmt.step() catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
}

///|
fn run_stmt(stmt : @store.Stmt) -> Unit raise IndexError {
  let _ = st_step(stmt)
}

///|
fn pad(n : Int32, width : Int32) -> String {
  let s = n.to_string()
  let mut out = ""
  let mut i = 0
  while i < width - s.length() {
    out += "0"
    i += 1
  }
  out + s
}

///|
/// UTC ISO-8601 timestamp from Unix epoch milliseconds, e.g. 2026-12-26T05:04:39.610Z.
pub fn iso8601(ms : Int64) -> String {
  let sec = ms / 1000L
  let millis = (ms % 1000L).to_int()
  let days = (sec / 86400L).to_int()
  let sod = (sec % 86400L).to_int()
  let hour = sod / 3600
  let minute = sod % 3600 / 60
  let second = sod % 60
  // civil_from_days (Howard Hinnant), days since 1970-01-01
  let z = days + 719468
  let era = (if z >= 0 { z } else { z - 146096 }) / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let mut y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = mp + (if mp < 10 { 3 } else { -9 })
  if m <= 2 {
    y += 1
  }
  pad(y, 4) +
  "-" +
  pad(m, 2) +
  "-" +
  pad(d, 2) +
  "T" +
  pad(hour, 2) +
  ":" +
  pad(minute, 2) +
  ":" +
  pad(second, 2) +
  "." +
  pad(millis, 3) +
  "Z"
}

///|
fn byte_len(s : String) -> Int32 {
  @utf8.encode(s).length()
}

///|
/// Split text into UTF-8-safe pieces of at most MAX_CHUNK_BYTES bytes.
fn split_oversized(line : String) -> Array[String] {
  let out : Array[String] = []
  let bytes = @utf8.encode(line)
  let mut start = 0
  let total = bytes.length()
  while start < total {
    let mut end = if total - start > MAX_CHUNK_BYTES {
      start + MAX_CHUNK_BYTES
    } else {
      total
    }
    while end < total && end > start && (bytes[end].to_int() & 0xC0) == 0x80 {
      end -= 1
    }
    if end == start {
      end += 1
    }
    out.push(@utf8.decode_lossy(bytes.exact_view(start~, end~)))
    start = end
  }
  out
}

///|
/// Split content into non-empty, ordered chunks: one per line, oversized lines split at UTF-8 boundaries.
fn chunk_content(content : String) -> Array[String] {
  let chunks : Array[String] = []
  for raw in content.split("\n") {
    let line = raw.to_owned()
    let trimmed = if line.has_suffix("\r") {
      line.clamped_view(end=line.length() - 1).to_owned()
    } else {
      line
    }
    if trimmed.trim().length() == 0 {
      continue
    }
    for piece in split_oversized(trimmed) {
      chunks.push(piece)
    }
  }
  chunks
}

///|
fn insert_all(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  label : String,
  content : String,
) -> IndexResult raise IndexError {
  let chunks = chunk_content(content)
  if chunks.length() == 0 {
    raise IndexError("content is empty")
  }
  let now_u = @env.now()
  let now = now_u.reinterpret_as_int64()
  let iso = iso8601(now)
  let bytes_total = byte_len(content).to_int64()

  let src = prepare(
    store, "INSERT INTO sources(session_id, worktree, agent, kind, label, bytes_total, chunk_count, created_ts, created_at, accessed_ts) VALUES (?, ?, ?, 'content', ?, ?, ?, ?, ?, ?)",
  )
  st_bind_text(src, 1, session_id)
  st_bind_text(src, 2, worktree)
  st_bind_text(src, 3, agent)
  st_bind_text(src, 4, label)
  st_bind_int(src, 5, bytes_total)
  src.bind_int(6, chunks.length().to_int64()) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  st_bind_int(src, 7, now)
  st_bind_text(src, 8, iso)
  st_bind_int(src, 9, now)
  run_stmt(src)
  src.finalize()
  let source_id = store.last_insert_rowid()

  // Reuse one prepared statement per table instead of preparing per line.
  let chunk_stmt = prepare(
    store, "INSERT INTO chunks(source_id, session_id, worktree, agent, ord, body, title) VALUES (?, ?, ?, ?, ?, ?, '')",
  )
  let tri_stmt = prepare(
    store, "INSERT INTO chunks_tri(rowid, body, title) VALUES (?, ?, '')",
  )
  let unit_stmt = prepare(
    store, "INSERT INTO line_units(body, source_id, session_id, ord) VALUES (?, ?, ?, ?)",
  )
  let mut chunk_lo = 0L
  let mut chunk_hi = 0L
  let mut unit_lo = 0L
  let mut unit_hi = 0L
  let mut ord = 0
  for body in chunks {
    chunk_stmt.reset() catch {
      @store.StoreError(msg) => raise IndexError(msg)
    }
    st_bind_int(chunk_stmt, 1, source_id)
    st_bind_text(chunk_stmt, 2, session_id)
    st_bind_text(chunk_stmt, 3, worktree)
    st_bind_text(chunk_stmt, 4, agent)
    chunk_stmt.bind_int(5, ord.to_int64()) catch {
      @store.StoreError(msg) => raise IndexError(msg)
    }
    st_bind_text(chunk_stmt, 6, body)
    run_stmt(chunk_stmt)
    let rowid = store.last_insert_rowid()
    if ord == 0 {
      chunk_lo = rowid
    }
    chunk_hi = rowid
    tri_stmt.reset() catch {
      @store.StoreError(msg) => raise IndexError(msg)
    }
    st_bind_int(tri_stmt, 1, rowid)
    st_bind_text(tri_stmt, 2, body)
    run_stmt(tri_stmt)
    unit_stmt.reset() catch {
      @store.StoreError(msg) => raise IndexError(msg)
    }
    st_bind_text(unit_stmt, 1, body)
    st_bind_int(unit_stmt, 2, source_id)
    st_bind_text(unit_stmt, 3, session_id)
    unit_stmt.bind_int(4, ord.to_int64()) catch {
      @store.StoreError(msg) => raise IndexError(msg)
    }
    run_stmt(unit_stmt)
    let unit_id = store.last_insert_rowid()
    if ord == 0 {
      unit_lo = unit_id
    }
    unit_hi = unit_id
    ord += 1
  }
  chunk_stmt.finalize()
  tri_stmt.finalize()
  unit_stmt.finalize()
  let update = prepare(
    store, "UPDATE sources SET unit_lo = ?, unit_hi = ?, chunk_lo = ?, chunk_hi = ? WHERE id = ?",
  )
  st_bind_int(update, 1, unit_lo)
  st_bind_int(update, 2, unit_hi)
  st_bind_int(update, 3, chunk_lo)
  st_bind_int(update, 4, chunk_hi)
  st_bind_int(update, 5, source_id)
  run_stmt(update)
  update.finalize()
  {
    source_id,
    chunk_count: chunks.length(),
    unit_count: chunks.length(),
    bytes_total,
  }
}

///|
pub fn index_text(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  label : String,
  content : String,
) -> IndexResult raise IndexError {
  exec(store, "BEGIN IMMEDIATE")
  try {
    let result = insert_all(store, session_id, worktree, agent, label, content)
    exec(store, "COMMIT")
    result
  } catch {
    IndexError(msg) => {
      store.exec("ROLLBACK") catch {
        @store.StoreError(_) => ()
      }
      raise IndexError(msg)
    }
  }
}

///|
fn sanitize_query(query : String) -> String {
  let parts : Array[String] = []
  for raw in query.split(" ") {
    let term = raw.to_owned()
    if term.trim().length() > 0 {
      let escaped = term.replace_all(old="\"", new="\"\"")
      parts.push("\"" + escaped + "\"")
    }
  }
  parts.join(" ")
}

///|
/// Any-word FTS query used for the bounded replacement preview.
fn sanitize_any_query(query : String) -> String {
  let parts : Array[String] = []
  for raw in query.split(" ") {
    let term = raw.to_owned().trim().to_owned()
    if term.length() > 0 {
      let escaped = term.replace_all(old="\"", new="\"\"")
      parts.push("\"" + escaped + "\"")
    }
  }
  parts.join(" OR ")
}

///|
/// Select whole line units for a bounded replacement preview, best BM25 hits first.
pub fn select_lines(
  store : @store.Store,
  session_id : String,
  source_id : Int64,
  query : String,
  limit : Int32,
) -> Array[LineHit] raise IndexError {
  let fts = sanitize_any_query(query)
  let out : Array[LineHit] = []
  if fts == "" {
    return out
  }
  let stmt = prepare(
    store, "SELECT ord, body FROM line_units WHERE line_units MATCH ? AND session_id = ? AND source_id = ? ORDER BY rank LIMIT ?",
  )
  st_bind_text(stmt, 1, fts)
  st_bind_text(stmt, 2, session_id)
  st_bind_int(stmt, 3, source_id)
  stmt.bind_int(4, limit.to_int64()) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  while st_step(stmt) {
    out.push({ ord: stmt.column_int(0), body: stmt.column_text(1), })
  }
  stmt.finalize()
  out
}

///|
pub fn search(
  store : @store.Store,
  query : String,
  session_id : String,
  worktree : String,
  scope : String,
  limit : Int32,
  offset : Int64,
) -> Array[SearchHit] raise IndexError {
  let fts = sanitize_query(query)
  let out : Array[SearchHit] = []
  if fts == "" {
    return out
  }
  let mut sql = "SELECT chunks.rowid, chunks.source_id, chunks.session_id, chunks.worktree, chunks.ord, snippet(chunks, 5, '[', ']', '...', 16), COALESCE(sources.label, '') FROM chunks LEFT JOIN sources ON sources.id = chunks.source_id WHERE chunks MATCH ?"
  if scope == "session" {
    sql += " AND chunks.session_id = ?"
  } else if scope == "worktree" {
    sql += " AND chunks.worktree = ?"
  }
  sql += " ORDER BY rank LIMIT ? OFFSET ?"
  let stmt = prepare(store, sql)
  let mut idx = 1
  st_bind_text(stmt, idx, fts)
  idx += 1
  if scope == "session" {
    st_bind_text(stmt, idx, session_id)
    idx += 1
  } else if scope == "worktree" {
    st_bind_text(stmt, idx, worktree)
    idx += 1
  }
  stmt.bind_int(idx, limit.to_int64()) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  idx += 1
  stmt.bind_int(idx, offset) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  while st_step(stmt) {
    out.push({
      rowid: stmt.column_int(0),
      source_id: stmt.column_int(1),
      session_id: stmt.column_text(2),
      worktree: stmt.column_text(3),
      ord: stmt.column_int(4),
      snippet: stmt.column_text(5),
      label: stmt.column_text(6),
    })
  }
  stmt.finalize()
  out
}

///|
/// Search content that belongs to a single source label (for example the
/// output of one ctx_execute or ctx_batch call), in the requested scope.
pub fn search_source(
  store : @store.Store,
  query : String,
  session_id : String,
  worktree : String,
  scope : String,
  source : String,
  limit : Int32,
  offset : Int64,
) -> Array[SearchHit] raise IndexError {
  let fts = sanitize_query(query)
  let out : Array[SearchHit] = []
  if fts == "" || source == "" {
    return out
  }
  let mut sql = "SELECT chunks.rowid, chunks.source_id, chunks.session_id, chunks.worktree, chunks.ord, snippet(chunks, 5, '[', ']', '...', 16), COALESCE(sources.label, '') FROM chunks JOIN sources ON sources.id = chunks.source_id WHERE chunks MATCH ? AND sources.label = ?"
  if scope == "session" {
    sql += " AND chunks.session_id = ?"
  } else if scope == "worktree" {
    sql += " AND chunks.worktree = ?"
  }
  sql += " ORDER BY rank LIMIT ? OFFSET ?"
  let stmt = prepare(store, sql)
  let mut idx = 1
  st_bind_text(stmt, idx, fts)
  idx += 1
  st_bind_text(stmt, idx, source)
  idx += 1
  if scope == "session" {
    st_bind_text(stmt, idx, session_id)
    idx += 1
  } else if scope == "worktree" {
    st_bind_text(stmt, idx, worktree)
    idx += 1
  }
  stmt.bind_int(idx, limit.to_int64()) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  idx += 1
  stmt.bind_int(idx, offset) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  while st_step(stmt) {
    out.push({
      rowid: stmt.column_int(0),
      source_id: stmt.column_int(1),
      session_id: stmt.column_text(2),
      worktree: stmt.column_text(3),
      ord: stmt.column_int(4),
      snippet: stmt.column_text(5),
      label: stmt.column_text(6),
    })
  }
  stmt.finalize()
  out
}

///|
/// Return the last line units of one source label, oldest first. Used when a
/// caller follows a ctx_execute/ctx_batch pointer with an empty query plus a
/// source label.
pub fn source_lines(
  store : @store.Store,
  session_id : String,
  worktree : String,
  scope : String,
  source : String,
  limit : Int32,
  offset : Int64,
) -> Array[LineHit] raise IndexError {
  let out : Array[LineHit] = []
  if source == "" {
    return out
  }
  let mut sql = "SELECT ord, body FROM (SELECT lu.ord AS ord, lu.body AS body FROM line_units lu JOIN sources s ON s.id = lu.source_id WHERE s.label = ?"
  if scope == "session" {
    sql += " AND s.session_id = ?"
  } else if scope == "worktree" {
    sql += " AND s.worktree = ?"
  }
  sql += " ORDER BY lu.ord DESC LIMIT ? OFFSET ?) ORDER BY ord"
  let stmt = prepare(store, sql)
  let mut idx = 1
  st_bind_text(stmt, idx, source)
  idx += 1
  if scope == "session" {
    st_bind_text(stmt, idx, session_id)
    idx += 1
  } else if scope == "worktree" {
    st_bind_text(stmt, idx, worktree)
    idx += 1
  }
  stmt.bind_int(idx, limit.to_int64()) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  idx += 1
  stmt.bind_int(idx, offset) catch {
    @store.StoreError(msg) => raise IndexError(msg)
  }
  while st_step(stmt) {
    out.push({ ord: stmt.column_int(0), body: stmt.column_text(1), })
  }
  stmt.finalize()
  out
}

///|
/// Return a chronological view of sources and journal events in one scope.
/// `after` is a millisecond timestamp cursor; 0 starts at the beginning.
pub fn timeline(
  store : @store.Store,
  session_id : String,
  worktree : String,
  scope : String,
  after : Int64,
  limit : Int32,
) -> Array[TimelineRow] raise IndexError {
  let out : Array[TimelineRow] = []
  let mut scope_sql = ""
  if scope == "session" {
    scope_sql = " AND session_id = ?"
  } else if scope == "worktree" {
    scope_sql = " AND worktree = ?"
  }
  let has_after = after > 0L
  let mut sql = "SELECT ts, kind, seq, label, body FROM (SELECT created_ts AS ts, 'source' AS kind, id AS seq, COALESCE(label, '') AS label, '' AS body FROM sources WHERE 1 = 1" +
    scope_sql
  if has_after {
    sql += " AND created_ts > ?"
  }
  sql += " UNION ALL SELECT created_at AS ts, kind AS kind, seq AS seq, COALESCE(tool, '') AS label, COALESCE(body, '') AS body FROM events WHERE 1 = 1" +
    scope_sql
  if has_after {
    sql += " AND created_at > ?"
  }
  sql += " ) ORDER BY ts ASC, CASE kind WHEN 'source' THEN 0 ELSE 1 END, seq ASC LIMIT ?"
  let stmt = prepare(store, sql)
  let mut idx = 1
  if scope == "session" {
    st_bind_text(stmt, idx, session_id)
    idx += 1
  } else if scope == "worktree" {
    st_bind_text(stmt, idx, worktree)
    idx += 1
  }
  if has_after {
    st_bind_int(stmt, idx, after)
    idx += 1
  }
  if scope == "session" {
    st_bind_text(stmt, idx, session_id)
    idx += 1
  } else if scope == "worktree" {
    st_bind_text(stmt, idx, worktree)
    idx += 1
  }
  if has_after {
    st_bind_int(stmt, idx, after)
    idx += 1
  }
  st_bind_int(stmt, idx, limit.to_int64())
  while st_step(stmt) {
    out.push({
      ts: stmt.column_int(0),
      kind: stmt.column_text(1),
      seq: stmt.column_int(2),
      label: stmt.column_text(3),
      body: stmt.column_text(4),
    })
  }
  stmt.finalize()
  out
}
