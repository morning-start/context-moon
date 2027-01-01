// Whitebox tests for core/ipc. Endpoint round-trips are covered by the
// process-level probes (spike/ipc_core_probe/gate.ps1 on Windows and the
// Linux smoke test in tests/linux).

///|
test "names derive from the current user SID and sanitized key" {
  let sid = user_id()
  let n = names(key="gate")
  assert_eq(n.key, "gate")
  if is_windows() {
    assert_true(sid.has_prefix("S-1-"))
    assert_eq(n.pipe, "\\\\.\\pipe\\context-moon-" + sid + "-gate")
    assert_eq(n.mutex, "Local\\context-moon-" + sid + "-gate-singleton")
  } else {
    assert_true(sid.length() > 0)
    assert_true(n.pipe.has_suffix("/context-moon-" + sid + "-gate.sock"))
    assert_true(n.mutex.has_suffix("/context-moon-" + sid + "-gate.lock"))
  }
}

///|
test "names sanitize and cap the key" {
  let n = names(key="a b/c?")
  assert_eq(n.key, "a_b_c_")
  if is_windows() {
    assert_true(n.pipe.has_suffix("-a_b_c_"))
  } else {
    assert_true(n.pipe.has_suffix("-a_b_c_.sock"))
  }
  let long = names(
    key="kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk",
  )
  assert_eq(long.key.length(), 64)
}

///|
test "names default empty keys and sanitize UTF-8 bytes" {
  assert_eq(names(key="").key, "default")
  assert_eq(names(key="中文").key, "______")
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
async test "ensure_dir creates nested directories idempotently" {
  let base = match @env.get_env_var("TMPDIR") {
    Some(v) if v != "" => v
    _ =>
      match @env.get_env_var("TEMP") {
        Some(v) if v != "" => v
        _ => "/tmp"
      }
  }
  let path = base +
    "/context-moon-ipc-test-" +
    process_id().to_string() +
    "/a/b/c"
  ensure_dir(path)
  ensure_dir(path)
}

///|
async test "ensure_dir rejects an empty path" {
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
  if is_windows() {
    assert_eq(quote_arg("abc"), "abc")
    assert_eq(quote_arg(""), "\"\"")
    assert_eq(quote_arg("a b"), "\"a b\"")
    assert_eq(quote_arg("a	b"), "\"a	b\"")
    assert_eq(quote_arg("a\"b"), "\"a\\\"b\"")
    assert_eq(quote_arg("a\\b c"), "\"a\\b c\"")
    assert_eq(quote_arg("a b\\"), "\"a b\\\\\"")
    assert_eq(quote_arg("a\\\\b"), "a\\\\b")
    assert_eq(quote_arg("C:\\some path\\"), "\"C:\\some path\\\\\"")
  } else {
    assert_eq(quote_arg("abc"), "abc")
    assert_eq(quote_arg(""), "''")
    assert_eq(quote_arg("a b"), "'a b'")
    assert_eq(quote_arg("a	b"), "'a	b'")
    assert_eq(quote_arg("a'b"), "'a'\\''b'")
    assert_eq(quote_arg("a\"b"), "'a\"b'")
    assert_eq(quote_arg("a\\b c"), "'a\\b c'")
    assert_eq(quote_arg("C:\\some path\\"), "'C:\\some path\\'")
  }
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

///|
test "parse_command_line_suffix follows POSIX word rules" {
  assert_eq(parse_command_line_suffix(""), [])
  assert_eq(parse_command_line_suffix("  \t\n "), [])
  assert_eq(parse_command_line_suffix("--flag value"), ["--flag", "value"])
  assert_eq(parse_command_line_suffix("'a b' c"), ["a b", "c"])
  assert_eq(parse_command_line_suffix("a\\ b c"), ["a b", "c"])
  assert_eq(parse_command_line_suffix("\"a \\\"b\\\" c\""), ["a \"b\" c"])
  assert_eq(parse_command_line_suffix("''"), [""])
  assert_eq(parse_command_line_suffix("a'b c'd"), ["ab cd"])
  let msg = try {
    ignore(parse_command_line_suffix("'abc"))
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg.contains("unterminated"))
  let msg2 = try {
    ignore(parse_command_line_suffix("\"abc"))
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg2.contains("unterminated"))
}

///|
test "parse_command_line_suffix round-trips quote_arg on POSIX" {
  if is_windows() {
    return
  }
  let args = ["", "a b", "a'b", "plain", "C:\\some path\\", "x\"y", "tab\there"]
  let suffix = args.map(quote_arg).join(" ")
  assert_eq(parse_command_line_suffix(suffix), args)
}

///|
test "encode_args_blob keeps empty arguments distinct" {
  let blob = encode_args_blob(["a", "", "b"])
  assert_eq(blob.length(), 5)
  assert_eq(blob.at(0).to_int(), 97)
  assert_eq(blob.at(1).to_int(), 0)
  assert_eq(blob.at(2).to_int(), 0)
  assert_eq(blob.at(3).to_int(), 98)
  assert_eq(blob.at(4).to_int(), 0)
}

///|
fn framing_pair(tag : String) -> (Listener, Conn, Conn) raise IpcError {
  let n = names(key="unit-line-" + tag + "-" + process_id().to_string())
  let listener = listen(n.pipe)
  let client = connect(n.pipe, timeout_ms=1000) catch {
    IpcError(m) => {
      close_listener(listener)
      raise IpcError(m)
    }
  }
  let server = accept(listener) catch {
    IpcError(m) => {
      close(client)
      close_listener(listener)
      raise IpcError(m)
    }
  }
  (listener, client, server)
}

///|
test "read_line and write_line round-trip" {
  let (listener, client, server) = framing_pair("rt") catch {
    IpcError(m) => return fail(m)
  }
  defer close_listener(listener)
  defer close(client)
  defer close(server)
  write_line(client, "hello 中文 😀") catch {
    IpcError(m) => return fail(m)
  }
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("hello 中文 😀"),
  )
  write_line(client, "") catch {
    IpcError(m) => return fail(m)
  }
  assert_eq(read_line(server) catch { IpcError(m) => return fail(m) }, Some(""))
  write_line(client, "cr\r") catch {
    IpcError(m) => return fail(m)
  }
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("cr"),
  )
  write_line(client, "keep\r\r") catch {
    IpcError(m) => return fail(m)
  }
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("keep\r"),
  )
}

///|
test "read_line splits multiple frames and tolerates CRLF" {
  let (listener, client, server) = framing_pair("frames") catch {
    IpcError(m) => return fail(m)
  }
  defer close_listener(listener)
  defer close(server)
  let rc = cm_ipc_write_all_raw(
    client.handle,
    @utf8.encode("one\ntwo\r\nthree\n\nfour"),
  )
  assert_eq(rc, 0)
  close(client)
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("one"),
  )
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("two"),
  )
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("three"),
  )
  assert_eq(read_line(server) catch { IpcError(m) => return fail(m) }, Some(""))
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("four"),
  )
  assert_eq(read_line(server) catch { IpcError(m) => return fail(m) }, None)
  assert_eq(read_line(server) catch { IpcError(m) => return fail(m) }, None)
}

///|
test "write_line rejects embedded newline without writing" {
  let (listener, client, server) = framing_pair("reject") catch {
    IpcError(m) => return fail(m)
  }
  defer close_listener(listener)
  defer close(client)
  defer close(server)
  let msg = try {
    write_line(client, "a\nb")
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(msg.contains("newline"))
  write_line(client, "ok") catch {
    IpcError(m) => return fail(m)
  }
  assert_eq(
    read_line(server) catch {
      IpcError(m) => return fail(m)
    },
    Some("ok"),
  )
  close(server)
  let read_msg = try {
    ignore(read_line(server))
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(read_msg.contains("closed"))
  let write_msg = try {
    write_line(server, "x")
    ""
  } catch {
    IpcError(m) => m
  }
  assert_true(write_msg.contains("closed"))
}
