// Repeatable gate probe for core/ipc. Every mode returns 0 on success and
// prints a machine-checkable line; `exit` is called only for non-zero codes.

///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
extern "C" fn probe_flush() -> Unit = "cm_probe_flush"

///|
fn say(msg : String) -> Unit {
  println(msg)
  probe_flush()
}

///|
fn names_run() -> Int32 {
  let n = @ipc.names()
  println("KEY=" + n.key)
  println("PIPE=" + n.pipe)
  println("MUTEX=" + n.mutex)
  println("SID=" + @ipc.user_id())
  println("PID=" + @ipc.process_id().to_string())
  0
}

///|
fn serve_run(max_conns : Int32) -> Int32 {
  let names = @ipc.names()
  let rc = @ipc.lock_acquire(names.mutex)
  if rc == 1 {
    say("SERVER_REFUSED reason=already-running")
    return 2
  }
  if rc != 0 {
    say("SERVER_ERROR stage=mutex code=" + rc.to_string())
    return 3
  }
  let listener = @ipc.listen(names.pipe) catch {
    @ipc.IpcError(msg) => {
      say("SERVER_ERROR stage=listen msg=" + msg)
      @ipc.lock_release()
      return 4
    }
  }
  say("LISTENING pipe=" + names.pipe)
  for i in 1..<(max_conns + 1) {
    say("ACCEPTING conn=" + i.to_string())
    let conn = @ipc.accept(listener) catch {
      @ipc.IpcError(msg) => {
        say("SERVER_ERROR stage=accept conn=" + i.to_string() + " msg=" + msg)
        @ipc.close_listener(listener)
        @ipc.lock_release()
        return 5
      }
    }
    say("ACCEPTED conn=" + i.to_string())
    let mut lines = 0
    let mut closed = false
    while !closed {
      let line = @ipc.read_line(conn) catch {
        @ipc.IpcError(msg) => {
          say("SERVER_ERROR stage=read conn=" + i.to_string() + " msg=" + msg)
          @ipc.close(conn)
          @ipc.close_listener(listener)
          @ipc.lock_release()
          return 6
        }
      }
      match line {
        None => closed = true
        Some(text) => {
          @ipc.write_line(conn, text) catch {
            @ipc.IpcError(msg) => {
              say(
                "SERVER_ERROR stage=write conn=" + i.to_string() + " msg=" + msg,
              )
              @ipc.close(conn)
              @ipc.close_listener(listener)
              @ipc.lock_release()
              return 7
            }
          }
          lines += 1
          say(
            "ECHO conn=" +
            i.to_string() +
            " line=" +
            lines.to_string() +
            " bytes=" +
            @utf8.encode(text).length().to_string(),
          )
        }
      }
    }
    @ipc.disconnect(conn)
    say("EOF conn=" + i.to_string() + " lines=" + lines.to_string())
  }
  @ipc.close_listener(listener)
  @ipc.lock_release()
  say("SERVER_DONE")
  0
}

///|
fn refuse_run() -> Int32 {
  let names = @ipc.names()
  let rc = @ipc.lock_acquire(names.mutex)
  if rc == 1 {
    println("SERVER_REFUSED reason=already-running")
    2
  } else if rc != 0 {
    println("LOCK_ERROR code=" + rc.to_string())
    3
  } else {
    @ipc.lock_release()
    println("LOCK_UNEXPECTEDLY_ACQUIRED")
    4
  }
}

///|
fn listen_raw_run() -> Int32 {
  let names = @ipc.names()
  let refused = try {
    let l = @ipc.listen(names.pipe)
    @ipc.close_listener(l)
    false
  } catch {
    @ipc.IpcError(msg) => {
      println("LISTEN_RAW_REFUSED msg=" + msg)
      true
    }
  }
  if refused {
    0
  } else {
    println("LISTEN_RAW_UNEXPECTED")
    1
  }
}

///|
fn client_roundtrip(
  conn : @ipc.Conn,
  tag : String,
  label : String,
  line : String,
) -> Int32 {
  @ipc.write_line(conn, line) catch {
    @ipc.IpcError(msg) => {
      println(
        "CLIENT_FAIL tag=" + tag + " stage=write-" + label + " msg=" + msg,
      )
      return 2
    }
  }
  let resp = @ipc.read_line(conn) catch {
    @ipc.IpcError(msg) => {
      println("CLIENT_FAIL tag=" + tag + " stage=read-" + label + " msg=" + msg)
      return 3
    }
  }
  match resp {
    None => {
      println("CLIENT_FAIL tag=" + tag + " stage=eof-" + label)
      4
    }
    Some(text) =>
      if text == line {
        0
      } else {
        println(
          "CLIENT_FAIL tag=" +
          tag +
          " stage=compare-" +
          label +
          " expected_bytes=" +
          @utf8.encode(line).length().to_string() +
          " got_bytes=" +
          @utf8.encode(text).length().to_string(),
        )
        5
      }
  }
}

///|
fn client_run(tag : String) -> Int32 {
  let names = @ipc.names()
  let conn = @ipc.connect(names.pipe, timeout_ms=5000) catch {
    @ipc.IpcError(msg) => {
      println("CLIENT_FAIL tag=" + tag + " stage=connect msg=" + msg)
      return 1
    }
  }
  let small = "hello-" + tag + " 中文-π-🚀"
  let mut rc = client_roundtrip(conn, tag, "small", small)
  let unit = "long-" + tag + "-0123456789"
  let sb = StringBuilder()
  for _i in 0..<8000 {
    sb.write_string(unit)
  }
  sb.write_string("中文结尾-" + tag)
  let long = sb.to_string()
  if rc == 0 {
    rc = client_roundtrip(conn, tag, "long", long)
  }
  if rc == 0 {
    rc = client_roundtrip(conn, tag, "empty", "")
  }
  @ipc.close(conn)
  if rc != 0 {
    return rc
  }
  println(
    "CLIENT_OK tag=" +
    tag +
    " lines=3 small_bytes=" +
    @utf8.encode(small).length().to_string() +
    " long_bytes=" +
    @utf8.encode(long).length().to_string(),
  )
  0
}

///|
fn connect_fail_run() -> Int32 {
  let names = @ipc.names()
  let refused = try {
    let c = @ipc.connect(names.pipe, timeout_ms=100)
    @ipc.close(c)
    false
  } catch {
    @ipc.IpcError(msg) => {
      println("CONNECT_REFUSED_OK msg=" + msg)
      true
    }
  }
  if refused {
    0
  } else {
    println("CONNECT_UNEXPECTED")
    1
  }
}

///|
async fn mkdir_run(path : String) -> Int32 {
  @ipc.ensure_dir(path) catch {
    @ipc.IpcError(msg) => {
      println("MKDIR_FAIL msg=" + msg)
      return 1
    }
  }
  println("MKDIR_OK path=" + path)
  0
}

///|
async fn marker_run(path : String) -> Int32 {
  @ipc.ensure_dir(path) catch {
    @ipc.IpcError(_) => return 1
  }
  0
}

///|
fn spawn_run(exe : String, marker_dir : String) -> Int32 {
  let suffix = "marker " + @ipc.quote_arg(marker_dir)
  let rc = @ipc.spawn_detached(exe, suffix) catch {
    @ipc.IpcError(msg) => {
      println("SPAWN_FAIL msg=" + msg)
      return 1
    }
  }
  println("SPAWN_OK rc=" + rc.to_string())
  0
}

///|
async fn main {
  let args = @env.args()
  let mode = if args.length() > 1 { args[1] } else { "" }
  let code = if mode == "serve" {
    let n = if args.length() > 2 {
      @string.parse_int(args[2]) catch {
        _ => 2
      }
    } else {
      2
    }
    serve_run(n)
  } else if mode == "refuse" {
    refuse_run()
  } else if mode == "listen-raw" {
    listen_raw_run()
  } else if mode == "client" {
    if args.length() > 2 {
      client_run(args[2])
    } else {
      64
    }
  } else if mode == "connect-fail" {
    connect_fail_run()
  } else if mode == "mkdir" {
    if args.length() > 2 {
      mkdir_run(args[2])
    } else {
      64
    }
  } else if mode == "marker" {
    if args.length() > 2 {
      marker_run(args[2])
    } else {
      64
    }
  } else if mode == "spawn" {
    if args.length() > 3 {
      spawn_run(args[2], args[3])
    } else {
      64
    }
  } else if mode == "names" {
    names_run()
  } else {
    println(
      "usage: ipc_core_probe <names|serve <n>|refuse|listen-raw|client <tag>|connect-fail|mkdir <path>|marker <dir>|spawn <exe> <dir>>",
    )
    64
  }
  if code != 0 {
    exit(code)
  }
}
