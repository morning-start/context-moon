///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
#borrow(path)
extern "c" fn cm_probe_read_file_raw(path : Bytes) -> Bytes = "cm_probe_read_file"

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    println("usage: rpc_probe health|shutdown|raw <json>")
    exit(2)
  }
  let mode = args[1]
  let request = if mode == "rawfile" && args.length() > 2 {
    @utf8.decode_lossy(cm_probe_read_file_raw(@utf8.encode(args[2])))
  } else if mode == "raw" && args.length() > 2 {
    args[2]
  } else if mode == "health" {
    "{\"v\":1,\"id\":\"probe-health\",\"op\":\"health\"}"
  } else if mode == "shutdown" {
    "{\"v\":1,\"id\":\"probe-shutdown\",\"op\":\"shutdown\"}"
  } else {
    println("unknown mode")
    exit(2)
    ""
  }
  let names = @ipc.names()
  let conn = @ipc.connect(names.pipe, timeout_ms=3000) catch {
    @ipc.IpcError(m) => {
      println("CONNECT_FAIL " + m)
      exit(1)
      panic()
    }
  }
  @ipc.write_line(conn, request) catch {
    @ipc.IpcError(m) => {
      println("WRITE_FAIL " + m)
      exit(1)
    }
  }
  let line = @ipc.read_line(conn) catch {
    @ipc.IpcError(m) => {
      println("READ_FAIL " + m)
      exit(1)
      None
    }
  }
  @ipc.close(conn)
  match line {
    Some(l) => println(l)
    None => {
      println("NO_RESPONSE")
      exit(1)
    }
  }
}
