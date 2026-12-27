///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
fn fail(message : String) -> Unit {
  println("FAIL: " + message)
  exit(1)
}

///|
fn insert_event(
  store : @store.Store,
  session : String,
  i : Int32,
) -> Unit raise @store.StoreError {
  store.exec("BEGIN IMMEDIATE")
  let stmt = store.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, ok, body, turn, created_at, accessed_at) VALUES (?, 'E:/probe', 'context-moon', 'prompt', 1, ?, 0, 1, 1)",
  )
  stmt.bind_text(1, session)
  stmt.bind_text(2, "concurrent probe " + session + " " + i.to_string())
  let _ = stmt.step()
  stmt.finalize()
  store.exec("COMMIT")
}

///|
fn worker(
  db_path : String,
  session : String,
  count : Int32,
) -> Unit raise @store.StoreError {
  let store = @store.Store::open(db_path)
  for i in 0..<count {
    insert_event(store, session, i)
  }
  store.close()
  println("WORKER_OK session=" + session + " count=" + count.to_string())
}

///|
fn count_events(store : @store.Store) -> Int64 raise @store.StoreError {
  let stmt = store.prepare("SELECT count(*) FROM events")
  let ok = stmt.step()
  let value = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  value
}

///|
fn reader(db_path : String, iterations : Int32) -> Unit raise @store.StoreError {
  let store = @store.Store::open(db_path)
  let mut last = 0L
  let mut done = 0
  for _ in 0..<iterations {
    let n = count_events(store)
    if n < last {
      fail(
        "reader saw count go backwards: " +
        last.to_string() +
        " -> " +
        n.to_string(),
      )
    }
    last = n
    done += 1
  }
  store.close()
  println(
    "READER_OK reads=" + done.to_string() + " last_count=" + last.to_string(),
  )
}

///|
fn verify(
  db_path : String,
  a : String,
  b : String,
  expected_each : Int32,
) -> Unit raise @store.StoreError {
  let store = @store.Store::open(db_path)
  let stmt = store.prepare(
    "SELECT count(*) FROM events WHERE session_id = ? OR session_id = ?",
  )
  stmt.bind_text(1, a)
  stmt.bind_text(2, b)
  let ok = stmt.step()
  let total = if ok { stmt.column_int(0) } else { -1L }
  stmt.finalize()
  let expected = (expected_each * 2).to_int64()
  if total != expected {
    fail("total=" + total.to_string() + " expected=" + expected.to_string())
  }
  println("PASS total_rows=" + total.to_string())
  if store.integrity_check() != "ok" {
    fail("integrity_check")
  }
  println("PASS integrity_check_ok")
  store.close()
  println("VERIFY_OK")
}

///|
fn main {
  let args = @env.args()
  if args.length() < 3 {
    fail("usage: concurrent_probe init|worker|reader|verify ...")
  }
  let mode = args[1]
  let db_path = args[2]
  try {
    match mode {
      "init" => {
        let store = @store.Store::open(db_path)
        store.close()
        println("INIT_OK")
      }
      "worker" => {
        if args.length() < 5 {
          fail("worker <db> <session> <count>")
        }
        let n : Int32 = @string.parse_int(args[4]) catch { _ => -1 }
        if n < 0 {
          fail("bad count")
        }
        worker(db_path, args[3], n)
      }
      "reader" => {
        let n : Int32 = @string.parse_int(args[3]) catch { _ => -1 }
        if n < 0 {
          fail("bad iterations")
        }
        reader(db_path, n)
      }
      "verify" => {
        if args.length() < 6 {
          fail("verify <db> <sessionA> <sessionB> <expectedEach>")
        }
        let n : Int32 = @string.parse_int(args[5]) catch { _ => -1 }
        if n < 0 {
          fail("bad expected")
        }
        verify(db_path, args[3], args[4], n)
      }
      _ => fail("unknown mode " + mode)
    }
  } catch {
    @store.StoreError(message) => fail(message)
  }
}
