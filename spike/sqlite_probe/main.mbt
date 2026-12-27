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
fn cell_text(
  stmt : @sqlite.Stmt,
  index : Int32,
) -> String raise @sqlite.SqliteError {
  let _ = stmt.step()
  stmt.column_text(index)
}

///|
fn cell_int(
  stmt : @sqlite.Stmt,
  index : Int32,
) -> Int64 raise @sqlite.SqliteError {
  let _ = stmt.step()
  stmt.column_int(index)
}

///|
fn run(path : String) -> Unit raise @sqlite.SqliteError {
  let db = @sqlite.Db::open(path)
  db.busy_timeout(5000)
  let v = db.prepare("SELECT sqlite_version()")
  println("sqlite_version=" + cell_text(v, 0))
  v.finalize()

  // FTS5: porter + unicode61
  db.exec(
    "CREATE VIRTUAL TABLE docs USING fts5(title, body, tokenize='porter unicode61')",
  )
  let ins = db.prepare("INSERT INTO docs(title, body) VALUES (?, ?)")
  ins.bind_text(1, "t1")
  ins.bind_text(2, "hello running runners")
  let _ = ins.step()
  ins.finalize()
  let q = db.prepare("SELECT title FROM docs WHERE docs MATCH ?")
  q.bind_text(1, "run")
  check(q.step() && q.column_text(0) == "t1", "fts5_porter_unicode61")
  q.finalize()

  // FTS5: trigram
  db.exec("CREATE VIRTUAL TABLE tri USING fts5(body, tokenize='trigram')")
  db.exec("INSERT INTO tri(body) VALUES ('abcdefghi')")
  let tq = db.prepare("SELECT body FROM tri WHERE tri MATCH ?")
  tq.bind_text(1, "cde")
  check(tq.step(), "fts5_trigram")
  tq.finalize()

  // FTS5 vocab
  db.exec("CREATE VIRTUAL TABLE docs_vocab USING fts5vocab(docs, 'row')")
  let vq = db.prepare("SELECT count(*) FROM docs_vocab")
  check(cell_int(vq, 0) > 0, "fts5vocab")
  vq.finalize()

  // WAL + user_version
  let j = db.prepare("PRAGMA journal_mode=WAL")
  let mode = cell_text(j, 0)
  j.finalize()
  println("journal_mode=" + mode)
  check(mode == "wal", "wal")
  let bt = db.prepare("PRAGMA busy_timeout")
  check(cell_int(bt, 0) == 5000L, "busy_timeout")
  bt.finalize()
  db.exec("PRAGMA user_version=12")
  let uv = db.prepare("PRAGMA user_version")
  check(cell_int(uv, 0) == 12L, "user_version")
  uv.finalize()

  // transactions: rollback and commit
  db.exec("CREATE TABLE tx (id INTEGER PRIMARY KEY, n TEXT)")
  db.exec("BEGIN IMMEDIATE")
  let i1 = db.prepare("INSERT INTO tx(n) VALUES (?)")
  i1.bind_text(1, "rollback-me")
  let _ = i1.step()
  i1.finalize()
  db.exec("ROLLBACK")
  let c1 = db.prepare("SELECT count(*) FROM tx")
  check(cell_int(c1, 0) == 0L, "tx_rollback")
  c1.finalize()
  db.exec("BEGIN IMMEDIATE")
  let i2 = db.prepare("INSERT INTO tx(n) VALUES (?)")
  i2.bind_text(1, "commit-me")
  let _ = i2.step()
  i2.finalize()
  db.exec("COMMIT")
  let c2 = db.prepare("SELECT count(*) FROM tx")
  check(cell_int(c2, 0) == 1L, "tx_commit")
  c2.finalize()

  // parameter binding
  let bq = db.prepare("SELECT n FROM tx WHERE id = ?")
  bq.bind_int(1, 1L)
  let _ = bq.step()
  check(bq.column_text(0) == "commit-me", "param_binding")
  bq.finalize()

  db.close()
  println("SPIKE_OK")
}

///|
fn main {
  let args = @env.args()
  let path = if args.length() > 1 { args[1] } else { ":memory:" }
  run(path) catch {
    @sqlite.SqliteError(message) => fail(message)
  }
}
