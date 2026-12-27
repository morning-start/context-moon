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
fn run(path : String) -> Unit raise @index.IndexError {
  let store = @store.Store::open(path) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let content = "alpha line quillfeather\nbeta line shared context\n" +
    "longline " +
    "z".repeat(5000) +
    " tailtoken\n中文 line unicode"
  let result = @index.index_text(
    store, "probe-session", "E:/probe", "context-moon", "probe:index", content,
  )
  println(
    "chunks=" +
    result.chunk_count.to_string() +
    " units=" +
    result.unit_count.to_string() +
    " bytes=" +
    result.bytes_total.to_string(),
  )
  check(result.chunk_count >= 5, "oversized_line_split_into_chunks")
  check(result.unit_count == result.chunk_count, "units_match_chunks")
  check(
    result.bytes_total == @utf8.encode(content).length().to_int64(),
    "bytes_total_matches_utf8",
  )

  let src = store.prepare(
    "SELECT chunk_count, chunk_lo, chunk_hi, unit_lo, unit_hi FROM sources WHERE id = ?",
  ) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  src.bind_int(1, result.source_id) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let _ = src.step() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  check(
    src.column_int(0) == result.chunk_count.to_int64(),
    "source_chunk_count",
  )
  check(
    src.column_int(1) == src.column_int(3),
    "source_chunk_lo_equals_unit_lo",
  )
  check(
    src.column_int(2) == src.column_int(4),
    "source_chunk_hi_equals_unit_hi",
  )
  src.finalize()

  let hits = @index.search(
    store, "quillfeather", "probe-session", "E:/probe", "session", 5, 0L,
  )
  check(hits.length() == 1, "fts_hit")
  check(
    hits.length() > 0 && hits[0].snippet.contains("quillfeather"),
    "snippet_has_term",
  )
  check(hits.length() > 0 && hits[0].label == "probe:index", "hit_label")
  let empty = @index.search(
    store, "quillfeather", "other-session", "E:/probe", "session", 5, 0L,
  )
  check(empty.length() == 0, "session_isolation")
  let other = @index.search(
    store, "tailtoken", "other-session", "E:/probe", "worktree", 5, 0L,
  )
  check(other.length() == 1, "worktree_scope_finds_other_session")
  let integrity = store.integrity_check() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  check(integrity == "ok", "integrity_check_ok")
  store.close() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  println("INDEX_OK")
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    fail("usage: index_probe <new db path>")
  }
  run(args[1]) catch {
    @index.IndexError(message) => fail(message)
  }
}
