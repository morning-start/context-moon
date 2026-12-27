///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
fn fail(m : String) -> Unit {
  println("FAIL: " + m)
  exit(1)
}

///|
fn check(c : Bool, n : String) -> Unit {
  if c {
    println("PASS " + n)
  } else {
    fail(n)
  }
}

///|
fn run(db : String) -> Unit raise @session.SessionError {
  let store = @store.Store::open(db) catch {
    @store.StoreError(m) => raise @session.SessionError(m)
  }
  let s = "session-probe"
  let notice = @session.start(store, s)
  check(notice.contains("ctx_resume"), "start_notice")
  @session.prompt(
    store, s, "E:/probe", "claude-code", "first task: inspect shared index",
  )
  @session.prompt(
    store, s, "E:/probe", "claude-code", "second task: verify journal state block",
  )
  store.exec(
    "INSERT INTO events(session_id, worktree, agent, kind, tool, ok, bytes, body, turn, created_at, accessed_at) VALUES ('session-probe', 'E:/probe', 'claude-code', 'cmd', 'Bash', 1, 9000, 'HUGEBODYSTART', 0, 1, 1)",
  ) catch {
    @store.StoreError(m) => raise @session.SessionError(m)
  }
  let b1 = @session.state_block(store, s)
  let b2 = @session.state_block(store, s)
  println(
    "state bytes=" +
    b1.to_bytes().length().to_string() +
    " lines=" +
    b1.split("\n").length().to_string(),
  )
  check(b1 == b2, "state_deterministic")
  check(b1.to_bytes().length() <= 2048, "state_bounded")
  check(
    b1.contains("second task: verify journal state block"),
    "state_has_prompt",
  )
  check(b1.contains("ctx_resume(seq="), "state_has_pointer")
  check(!b1.contains("HUGEBODYSTART"), "state_does_not_truncate_big_event")
  let other = @session.state_block(store, "other-session")
  check(
    other.contains("no journal events yet") && !other.contains("second task"),
    "state_session_isolation",
  )
  store.close() catch {
    @store.StoreError(m) => raise @session.SessionError(m)
  }
  println("SESSION_OK")
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    fail("usage: session_probe <db>")
  }
  run(args[1]) catch {
    @session.SessionError(m) => fail(m)
  }
}
