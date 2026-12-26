///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
#borrow(key)
extern "c" fn cm_ipc_pipe_name(key : Bytes) -> Bytes = "cm_ipc_pipe_name"

///|
#borrow(key)
extern "c" fn cm_ipc_mutex_name(key : Bytes) -> Bytes = "cm_ipc_mutex_name"

///|
#borrow(name)
extern "c" fn cm_ipc_lock_acquire(name : Bytes) -> Int32 = "cm_ipc_lock_acquire"

///|
extern "c" fn cm_ipc_lock_release() -> Unit = "cm_ipc_lock_release"

///|
#borrow(pipe_name)
extern "c" fn cm_ipc_server_run(pipe_name : Bytes) -> Int32 = "cm_ipc_server_run"

///|
#borrow(pipe_name)
extern "c" fn cm_ipc_connect(pipe_name : Bytes) -> Int64 = "cm_ipc_connect"

///|
#borrow(data)
extern "c" fn cm_ipc_write_line(handle : Int64, data : Bytes) -> Int32 = "cm_ipc_write_line"

///|
extern "c" fn cm_ipc_read_line(handle : Int64) -> Bytes = "cm_ipc_read_line"

///|
extern "c" fn cm_ipc_close(handle : Int64) -> Unit = "cm_ipc_close"

///|
extern "c" fn cm_ipc_last_error() -> Int32 = "cm_ipc_last_error"

///|
extern "c" fn cm_ipc_sleep_ms(ms : Int32) -> Unit = "cm_ipc_sleep_ms"

///|
struct Names {
  key : String
  pipe : String
  mutex : String
}

///|
fn derive_names() -> Names {
  let key = match @env.get_env_var("CONTEXT_MOON_IPC_KEY") {
    Some(k) => if k == "" { "default" } else { k }
    None => "default"
  }
  let kb = @utf8.encode(key)
  let pipe = @utf8.decode_lossy(cm_ipc_pipe_name(kb))
  let mutex = @utf8.decode_lossy(cm_ipc_mutex_name(kb))
  { key, pipe, mutex, }
}

///|
fn roundtrip(handle : Int64, request : String) -> String {
  let rc = cm_ipc_write_line(handle, @utf8.encode(request))
  if rc != 0 {
    return ""
  }
  @utf8.decode_lossy(cm_ipc_read_line(handle))
}

///|
fn run_server() -> Unit {
  let names = derive_names()
  println("SERVER_STARTING pipe=" + names.pipe + " mutex=" + names.mutex)
  let rc = cm_ipc_lock_acquire(@utf8.encode(names.mutex))
  if rc == 1 {
    println("SERVER_REFUSED reason=already-running mutex=" + names.mutex)
    exit(2)
  }
  if rc != 0 {
    println("SERVER_ERROR stage=mutex code=" + rc.to_string())
    exit(3)
  }
  let srv = cm_ipc_server_run(@utf8.encode(names.pipe))
  cm_ipc_lock_release()
  if srv == 0 {
    println("SERVER_STOPPED")
    exit(0)
  }
  println("SERVER_ERROR stage=pipe code=" + srv.to_string())
  exit(4)
}

///|
fn run_client(nonce : String, hold_ms : Int32) -> Unit {
  let names = derive_names()
  let handle = cm_ipc_connect(@utf8.encode(names.pipe))
  if handle == 0L {
    println(
      "CLIENT_FAIL nonce=" +
      nonce +
      " stage=connect code=" +
      cm_ipc_last_error().to_string(),
    )
    exit(1)
  }
  let expect1 = "pong " + nonce + "-1"
  let r1 = roundtrip(handle, "ping " + nonce + "-1")
  if r1 != expect1 {
    println(
      "CLIENT_FAIL nonce=" +
      nonce +
      " stage=ping1 resp=[" +
      r1 +
      "] code=" +
      cm_ipc_last_error().to_string(),
    )
    cm_ipc_close(handle)
    exit(1)
  }
  if hold_ms > 0 {
    cm_ipc_sleep_ms(hold_ms)
  }
  let expect2 = "pong " + nonce + "-2"
  let r2 = roundtrip(handle, "ping " + nonce + "-2")
  cm_ipc_close(handle)
  if r2 != expect2 {
    println(
      "CLIENT_FAIL nonce=" +
      nonce +
      " stage=ping2 resp=[" +
      r2 +
      "] code=" +
      cm_ipc_last_error().to_string(),
    )
    exit(1)
  }
  println("CLIENT_OK nonce=" + nonce + " r1=[" + r1 + "] r2=[" + r2 + "]")
}

///|
fn run_shutdown() -> Unit {
  let names = derive_names()
  let handle = cm_ipc_connect(@utf8.encode(names.pipe))
  if handle == 0L {
    println(
      "SHUTDOWN_FAIL stage=connect code=" + cm_ipc_last_error().to_string(),
    )
    exit(1)
  }
  let resp = roundtrip(handle, "shutdown")
  cm_ipc_close(handle)
  if resp != "bye" {
    println(
      "SHUTDOWN_FAIL resp=[" +
      resp +
      "] code=" +
      cm_ipc_last_error().to_string(),
    )
    exit(1)
  }
  println("SHUTDOWN_OK resp=[" + resp + "]")
}

///|
fn print_usage() -> Unit {
  println("usage: ipc_probe <server|client <nonce> [hold_ms]|shutdown|names>")
}

///|
fn main {
  let args = @env.args()
  let mode = if args.length() > 1 { args[1] } else { "" }
  if mode == "server" {
    run_server()
  } else if mode == "client" {
    if args.length() < 3 {
      print_usage()
      exit(64)
    } else {
      let hold_ms = if args.length() > 3 {
        @string.parse_int(args[3]) catch {
          _ => 0
        }
      } else {
        0
      }
      run_client(args[2], hold_ms)
    }
  } else if mode == "shutdown" {
    run_shutdown()
  } else if mode == "names" {
    let names = derive_names()
    println("key=" + names.key)
    println("pipe=" + names.pipe)
    println("mutex=" + names.mutex)
  } else {
    print_usage()
    exit(64)
  }
}
