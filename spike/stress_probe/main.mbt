// Stress probe for M2 concurrency acceptance:
//   init   <db>                         create/verify the schema in a fresh db
//   index  <db> <session> <lines>       build ~100KB+ of line content and index it
//   verify <db> <session>...            check sources/chunks/line_units, unique-token FTS, integrity
// Exit code 0 on success, 1 on any failure.

///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
fn fail(message : String) -> Unit {
  println("STRESS_FAIL: " + message)
  exit(1)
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
// Keep only ASCII alphanumerics so FTS tokenization never splits the token.
fn token_session(session : String) -> String {
  let sb = StringBuilder()
  for ch in session {
    let code = ch.to_int()
    let keep = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122)
    if keep {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn unique_token(session : String, i : Int32) -> String {
  "stk" + token_session(session) + "n" + pad(i, 6)
}

///|
// Each line carries one unique token plus shared filler; 1200 lines is ~155KB.
fn build_content(session : String, lines : Int32) -> String {
  let filler = "shared stress context filler alpha beta gamma delta epsilon zeta eta theta iota kappa"
  let out : Array[String] = []
  for i in 0..<lines {
    out.push(
      "stress line " +
      pad(i, 5) +
      " token " +
      unique_token(session, i) +
      " " +
      filler,
    )
  }
  out.join("\n")
}

///|
fn run_index(
  db : String,
  session : String,
  lines : Int32,
) -> Unit raise @index.IndexError {
  if lines <= 0 {
    raise @index.IndexError("lines must be > 0")
  }
  let store = @store.Store::open(db) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let content = build_content(session, lines)
  let expected_bytes = @utf8.encode(content).length().to_int64()
  let started = @env.now().reinterpret_as_int64()
  let result = @index.index_text(
    store,
    session,
    "E:/stress",
    "context-moon",
    "stress:" + session,
    content,
  )
  let finished = @env.now().reinterpret_as_int64()
  if result.bytes_total != expected_bytes {
    raise @index.IndexError(
      "bytes_total=" +
      result.bytes_total.to_string() +
      " expected=" +
      expected_bytes.to_string(),
    )
  }
  if result.bytes_total < 100000L {
    raise @index.IndexError(
      "content below 100KB: " + result.bytes_total.to_string(),
    )
  }
  if result.chunk_count.to_int64() != lines.to_int64() {
    raise @index.IndexError(
      "chunk_count=" +
      result.chunk_count.to_string() +
      " expected=" +
      lines.to_string(),
    )
  }
  store.close() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  println(
    "STRESS_INDEX_OK session=" +
    session +
    " bytes=" +
    result.bytes_total.to_string() +
    " chunks=" +
    result.chunk_count.to_string() +
    " started_at=" +
    started.to_string() +
    " finished_at=" +
    finished.to_string(),
  )
}

///|
fn count_rows(
  store : @store.Store,
  sql : String,
  session : String,
) -> Int64 raise @index.IndexError {
  let stmt = store.prepare(sql) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  stmt.bind_text(1, session) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let ok = stmt.step() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn run_verify(
  db : String,
  sessions : Array[String],
) -> Unit raise @index.IndexError {
  if sessions.length() == 0 {
    raise @index.IndexError("verify requires at least one session")
  }
  let store = @store.Store::open_readonly(db) catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  let version = store.user_version() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  if version != 12L {
    raise @index.IndexError(
      "user_version=" + version.to_string() + " expected 12",
    )
  }
  for session in sessions {
    let src = store.prepare(
      "SELECT chunk_count, bytes_total, label FROM sources WHERE session_id = ? ORDER BY id",
    ) catch {
      @store.StoreError(msg) => raise @index.IndexError(msg)
    }
    src.bind_text(1, session) catch {
      @store.StoreError(msg) => raise @index.IndexError(msg)
    }
    let mut rows = 0
    let mut chunk_count = 0L
    let mut bytes_total = 0L
    let mut label = ""
    let mut more = src.step() catch {
      @store.StoreError(msg) => raise @index.IndexError(msg)
    }
    while more {
      rows += 1
      chunk_count = src.column_int(0)
      bytes_total = src.column_int(1)
      label = src.column_text(2)
      more = src.step() catch {
        @store.StoreError(msg) => raise @index.IndexError(msg)
      }
    }
    src.finalize()
    if rows != 1 {
      raise @index.IndexError(
        "session " + session + ": expected 1 source, got " + rows.to_string(),
      )
    }
    if label != "stress:" + session {
      raise @index.IndexError(
        "session " + session + ": unexpected label " + label,
      )
    }
    if bytes_total < 100000L {
      raise @index.IndexError(
        "session " +
        session +
        ": bytes_total=" +
        bytes_total.to_string() +
        " below 100000",
      )
    }
    if chunk_count < 1L {
      raise @index.IndexError("session " + session + ": chunk_count=0")
    }
    let chunk_rows = count_rows(
      store, "SELECT count(*) FROM chunks WHERE session_id = ?", session,
    )
    let unit_rows = count_rows(
      store, "SELECT count(*) FROM line_units WHERE session_id = ?", session,
    )
    if chunk_rows != chunk_count {
      raise @index.IndexError(
        "session " +
        session +
        ": chunks=" +
        chunk_rows.to_string() +
        " source.chunk_count=" +
        chunk_count.to_string(),
      )
    }
    if unit_rows != chunk_count {
      raise @index.IndexError(
        "session " +
        session +
        ": line_units=" +
        unit_rows.to_string() +
        " source.chunk_count=" +
        chunk_count.to_string(),
      )
    }
    let n = chunk_count.to_int()
    let probes : Array[Int32] = [0, n / 2, n - 1]
    for idx in probes {
      let token = unique_token(session, idx)
      let hits = @index.search(store, token, session, "", "session", 5, 0L)
      if hits.length() < 1 {
        raise @index.IndexError(
          "session " + session + ": no FTS hit for " + token,
        )
      }
      let mut own = 0
      for hit in hits {
        if hit.session_id == session {
          own += 1
        }
      }
      if own < 1 {
        raise @index.IndexError(
          "session " +
          session +
          ": FTS hit for " +
          token +
          " not owned by session",
        )
      }
      println(
        "PASS token=" +
        token +
        " session=" +
        session +
        " hits=" +
        hits.length().to_string(),
      )
    }
    println(
      "PASS session=" +
      session +
      " sources=1 chunks=" +
      chunk_rows.to_string() +
      " units=" +
      unit_rows.to_string() +
      " bytes=" +
      bytes_total.to_string(),
    )
  }
  let integrity = store.integrity_check() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  if integrity != "ok" {
    raise @index.IndexError("integrity_check=" + integrity)
  }
  store.close() catch {
    @store.StoreError(msg) => raise @index.IndexError(msg)
  }
  println("PASS user_version=12 integrity_check=ok")
  println("STRESS_VERIFY_OK sessions=" + sessions.length().to_string())
}

///|
fn main {
  let args = @env.args()
  if args.length() < 3 {
    fail(
      "usage: stress_probe init <db> | index <db> <session> <lines> | verify <db> <session>...",
    )
  }
  let mode = args[1]
  let db = args[2]
  try {
    match mode {
      "init" => {
        let store = @store.Store::open(db)
        store.close()
        println("STRESS_INIT_OK db=" + db)
      }
      "index" => {
        if args.length() < 5 {
          fail("index <db> <session> <lines>")
        }
        let lines : Int32 = @string.parse_int(args[4]) catch { _ => -1 }
        if lines <= 0 {
          fail("bad lines: " + args[4])
        }
        run_index(db, args[3], lines)
      }
      "verify" => {
        let sessions : Array[String] = []
        let mut i = 3
        while i < args.length() {
          sessions.push(args[i])
          i += 1
        }
        run_verify(db, sessions)
      }
      _ => fail("unknown mode " + mode)
    }
  } catch {
    @index.IndexError(message) => fail(message)
    @store.StoreError(message) => fail(message)
    _ => fail("unexpected error")
  }
}
