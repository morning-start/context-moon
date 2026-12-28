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
fn args(text : String) -> Json raise @tools.ToolError {
  @json.parse(text) catch {
    _ => raise @tools.ToolError("bad test JSON")
  }
}

///|
async fn run(
  db_path : String,
  input_path : String,
) -> Unit raise @tools.ToolError {
  let store = @store.Store::open(db_path) catch {
    @store.StoreError(m) => raise @tools.ToolError(m)
  }
  let session = "probe-session"
  let worktree = "E:/probe"
  let r = @tools.call(
    store,
    session,
    worktree,
    "context-moon",
    "ctx_index",
    args(
      "{\"content\":\"alpha quillfeather line\\nbeta line\",\"source\":\"probe:index\"}",
    ),
  )
  check(r.text.contains("2 chunks"), "ctx_index_content")
  let r2 = @tools.call(
    store,
    session,
    worktree,
    "context-moon",
    "ctx_index",
    args("{\"path\":\"" + input_path + "\",\"source\":\"probe:path\"}"),
  )
  check(r2.text.contains("chunks"), "ctx_index_path")
  let s = @tools.call(
    store,
    session,
    worktree,
    "context-moon",
    "ctx_search",
    args("{\"queries\":[\"quillfeather\"],\"scope\":\"session\"}"),
  )
  check(
    s.text.contains("quillfeather") && s.text.contains("probe:index"),
    "ctx_search_session",
  )
  let other = @tools.call(
    store,
    "other-session",
    worktree,
    "context-moon",
    "ctx_search",
    args("{\"queries\":[\"quillfeather\"],\"scope\":\"session\"}"),
  )
  check(other.text.contains("No matches"), "ctx_search_session_isolation")
  let wt = @tools.call(
    store,
    "other-session",
    worktree,
    "context-moon",
    "ctx_search",
    args("{\"queries\":[\"quillfeather\"]}"),
  )
  check(wt.text.contains("quillfeather"), "ctx_search_default_worktree")
  store.exec(
    "INSERT INTO events(session_id, worktree, agent, kind, ok, body, turn, created_at, accessed_at) VALUES ('probe-session', 'E:/probe', 'context-moon', 'prompt', 1, 'resume body quillfeather', 0, 1, 1)",
  ) catch {
    @store.StoreError(m) => raise @tools.ToolError(m)
  }
  let seq = {
    let st = store.prepare("SELECT last_insert_rowid()") catch {
      @store.StoreError(m) => raise @tools.ToolError(m)
    }
    let _ = st.step() catch {
      @store.StoreError(m) => raise @tools.ToolError(m)
    }
    let v = st.column_int(0)
    st.finalize()
    v
  }
  let res = @tools.call(
    store,
    session,
    worktree,
    "context-moon",
    "ctx_resume",
    args("{\"seq\":" + seq.to_string() + "}"),
  )
  check(res.text == "resume body quillfeather", "ctx_resume_seq")
  let res2 = @tools.call(
    store,
    session,
    worktree,
    "context-moon",
    "ctx_resume",
    args("{}"),
  )
  check(
    res2.text.contains("Recent events") && res2.text.contains("resume body"),
    "ctx_resume_summary",
  )
  let bad1 = try {
    let _ = @tools.call(
      store,
      session,
      worktree,
      "context-moon",
      "ctx_search",
      args("{\"queries\":[\"x\"],\"bogus\":1}"),
    )
    false
  } catch {
    @tools.ToolError(_) => true
  }
  check(bad1, "unknown_argument_rejected")
  let bad2 = try {
    let _ = @tools.call(
      store,
      session,
      worktree,
      "context-moon",
      "no_such_tool",
      args("{}"),
    )
    false
  } catch {
    @tools.ToolError(_) => true
  }
  check(bad2, "unknown_tool_rejected")
  let integrity = store.integrity_check() catch {
    @store.StoreError(m) => raise @tools.ToolError(m)
  }
  check(integrity == "ok", "integrity_check_ok")
  store.close() catch {
    @store.StoreError(m) => raise @tools.ToolError(m)
  }
  println("TOOLS_OK")
}

///|
async fn main {
  let arg = @env.args()
  if arg.length() < 3 {
    fail("usage: tools_probe <db> <input_file>")
  }
  run(arg[1], arg[2]) catch {
    @tools.ToolError(m) => fail(m)
  }
}
