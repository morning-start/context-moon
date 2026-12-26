// Whitebox tests for core/ipc. Pipe round-trips are covered by the
// process-level gate in spike/ipc_core_probe/gate.ps1.

///|
test "names derive from the current user SID and sanitized key" {
  let sid = user_id()
  assert_true(sid.has_prefix("S-1-"))
  let n = names(key="gate")
  assert_eq(n.key, "gate")
  assert_eq(n.pipe, "\\\\.\\pipe\\context-moon-" + sid + "-gate")
  assert_eq(n.mutex, "Local\\context-moon-" + sid + "-gate-singleton")
}

///|
test "names sanitize and cap the key" {
  let n = names(key="a b/c?")
  assert_eq(n.key, "a_b_c_")
  assert_true(n.pipe.has_suffix("-a_b_c_"))
  let long = names(
    key="kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk",
  )
  assert_eq(long.key.length(), 64)
}

///|
test "lock_acquire is process-wide single instance" {
  let n = names(key="unit-lock-" + process_id().to_string())
  assert_eq(lock_acquire(n.mutex), 0)
  assert_eq(lock_acquire(n.mutex), 1)
  lock_release()
  assert_eq(lock_acquire(n.mutex), 0)
  lock_release()
}

///|
test "ensure_dir creates nested directories idempotently" {
  let base = match @env.get_env_var("TEMP") {
    Some(v) => v
    None => "."
  }
  let path = base +
    "/context-moon-ipc-test-" +
    process_id().to_string() +
    "/a/b/c"
  ensure_dir(path)
  ensure_dir(path)
}

///|
test "ensure_dir rejects an empty path" {
  let msg = try {
    ensure_dir("")
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg.contains("ensure_dir"))
}

///|
test "quote_arg follows MSVCRT quoting rules" {
  assert_eq(quote_arg("abc"), "abc")
  assert_eq(quote_arg(""), "\"\"")
  assert_eq(quote_arg("a b"), "\"a b\"")
  assert_eq(quote_arg("a	b"), "\"a	b\"")
  assert_eq(quote_arg("a\"b"), "\"a\\\"b\"")
  assert_eq(quote_arg("a\\b c"), "\"a\\b c\"")
  assert_eq(quote_arg("a b\\"), "\"a b\\\\\"")
  assert_eq(quote_arg("a\\\\b"), "a\\\\b")
  assert_eq(quote_arg("C:\\some path\\"), "\"C:\\some path\\\\\"")
}

///|
test "connect fails on a missing endpoint" {
  let n = names(key="unit-missing-" + process_id().to_string())
  let msg = try {
    let c = connect(n.pipe, timeout_ms=0)
    close(c)
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg.contains("ipc connect"))
}

///|
test "spawn_detached reports a missing executable" {
  let exe = "Z:/context-moon-no-such-exe-" + process_id().to_string() + ".exe"
  let msg = try {
    ignore(spawn_detached(exe, ""))
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg.contains("spawn_detached"))
}
