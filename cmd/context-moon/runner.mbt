///|
extern "c" fn cm_cli_stdin_is_tty_raw() -> Int32 = "cm_cli_stdin_is_tty"

///|
#borrow(path)
extern "c" fn cm_cli_file_exists_raw(path : Bytes) -> Int32 = "cm_cli_file_exists"

///|
pub(all) suberror RpcError {
  RpcError(String)
}

///|
pub fn stdin_is_tty() -> Bool {
  cm_cli_stdin_is_tty_raw() != 0
}

///|
async fn read_stdin_line() -> String? {
  let line = @stdio.stdin.read_until("\n") catch { _ => return None }
  match line {
    None => None
    Some(value) => {
      let out = if value.has_suffix("\r") {
        value[:value.length() - 1].to_owned()
      } else {
        value
      }
      if out == "" {
        None
      } else {
        Some(out)
      }
    }
  }
}

///|
async fn write_stdout(line : String) -> Unit {
  @stdio.stdout.write(line + "\n") catch {
    _ => ()
  }
}

///|
fn env_or(key : String, fallback : String) -> String {
  match @env.get_env_var(key) {
    Some(v) if v != "" => v
    _ => fallback
  }
}

///|
fn json_obj(pairs : Array[(String, Json)]) -> Json {
  Json::object(Map::from_array(pairs))
}

///|
fn opt_string(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(Json::String(s)) => Some(s)
    _ => None
  }
}

///|
fn connect_daemon(args : Array[String]) -> @ipc.Conn raise RpcError {
  let names = @ipc.names()
  let first : @ipc.Conn? = Some(@ipc.connect(names.pipe, timeout_ms=250)) catch {
    @ipc.IpcError(_) => None
  }
  match first {
    Some(conn) => conn
    None => {
      let auto = env_or("CONTEXT_MOON_NO_AUTOSTART", "0") != "1"
      if auto && args.length() > 0 {
        let argv0 = args[0]
        let _ = try {
          let _ = @ipc.spawn_detached(argv0, "daemon")
          true
        } catch {
          @ipc.IpcError(_) => false
        }
      }
      @ipc.connect(names.pipe, timeout_ms=5000) catch {
        @ipc.IpcError(m) => raise RpcError(m)
      }
    }
  }
}

///|
fn rpc_call(
  args : Array[String],
  op : String,
  host : String,
  session_id : String,
  project_root : String,
  cwd : String,
  payload : Json,
) -> Json raise RpcError {
  let conn = connect_daemon(args)
  let request = json_obj([
    ("v", Json::number(1.0)),
    ("id", Json::string("req-1")),
    ("op", Json::string(op)),
    ("host", Json::string(host)),
    ("sessionId", Json::string(session_id)),
    ("projectRoot", Json::string(project_root)),
    ("cwd", Json::string(cwd)),
    ("payload", payload),
  ]).stringify()
  let response_text : String? = try {
    @ipc.write_line(conn, request)
    @ipc.read_line(conn)
  } catch {
    @ipc.IpcError(m) => {
      @ipc.close(conn)
      raise RpcError(m)
    }
  }
  @ipc.close(conn)
  let line = match response_text {
    Some(l) => l
    None => raise RpcError("daemon closed the connection without a response")
  }
  let parsed = @json.parse(line) catch {
    _ => raise RpcError("invalid JSON from daemon")
  }
  let map = match parsed {
    Json::Object(m) => m
    _ => raise RpcError("invalid response from daemon")
  }
  match map.get("ok") {
    Some(Json::True) =>
      match map.get("result") {
        Some(r) => r
        None => Json::null()
      }
    _ => {
      let message = match map.get("error") {
        Some(Json::Object(em)) =>
          match opt_string(em, "message") {
            Some(m) => m
            None => "daemon error"
          }
        _ => "daemon error"
      }
      raise RpcError(message)
    }
  }
}

///|
fn current_dir() -> String {
  match @env.current_dir() {
    Some(d) => d
    None => "."
  }
}

///|
fn mcp_session() -> String {
  match @env.get_env_var("CONTEXT_MOON_SESSION_ID") {
    Some(v) if v != "" => v
    _ => env_or("CLAUDE_SESSION_ID", "mcp-session")
  }
}

///|
fn parse_agent(args : Array[String]) -> String {
  let mut i = 0
  let mut agent = "claude-code"
  while i < args.length() {
    if args[i] == "--agent" && i + 1 < args.length() {
      agent = args[i + 1]
      i += 1
    }
    i += 1
  }
  agent
}

///|
fn rpc_error_json(id : Json, code : Int32, message : String) -> Json {
  json_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", id),
    (
      "error",
      json_obj([
        ("code", Json::number(code.to_double())),
        ("message", Json::string(message)),
      ]),
    ),
  ])
}

///|
async fn run_mcp(args : Array[String]) -> Int32 {
  let host = parse_agent(args)
  let session_id = mcp_session()
  let cwd = current_dir()
  while true {
    let line = match read_stdin_line() {
      Some(l) => l
      None => break
    }
    if line == "" {
      continue
    }
    let parsed = @json.parse(line) catch {
      _ => {
        write_stdout(
          rpc_error_json(Json::null(), -32700, "parse error").stringify(),
        )
        continue
      }
    }
    let map = match parsed {
      Json::Object(m) => m
      _ => {
        write_stdout(
          rpc_error_json(Json::null(), -32600, "invalid request").stringify(),
        )
        continue
      }
    }
    let id = match map.get("id") {
      Some(v) => v
      None => Json::null()
    }
    let meth = match opt_string(map, "method") {
      Some(m) => m
      None => ""
    }
    let params = match map.get("params") {
      Some(Json::Object(m)) => m
      _ => Map::from_array([])
    }
    if meth == "notifications/initialized" || id is Json::Null {
      continue
    }
    let response = match meth {
      "initialize" =>
        json_obj([
          ("jsonrpc", Json::string("2.0")),
          ("id", id),
          (
            "result",
            json_obj([
              ("protocolVersion", Json::string("2024-11-05")),
              ("capabilities", json_obj([("tools", json_obj([]))])),
              (
                "serverInfo",
                json_obj([
                  ("name", Json::string("context-mode")),
                  ("version", Json::string("0.1.0")),
                ]),
              ),
            ]),
          ),
        ])
      "ping" =>
        json_obj([
          ("jsonrpc", Json::string("2.0")),
          ("id", id),
          ("result", json_obj([])),
        ])
      "tools/list" =>
        json_obj([
          ("jsonrpc", Json::string("2.0")),
          ("id", id),
          ("result", json_obj([("tools", Json::array(@tools.list_tools()))])),
        ])
      "tools/call" => {
        let name = match opt_string(params, "name") {
          Some(n) => n
          None => ""
        }
        let arguments = match params.get("arguments") {
          Some(a) => a
          None => json_obj([])
        }
        let payload = json_obj([
          ("name", Json::string(name)),
          ("arguments", arguments),
        ])
        let tool_outcome : (Json?, String) = (
          Some(rpc_call(args, "tool.call", host, session_id, cwd, cwd, payload)),
          "",
        ) catch {
          RpcError(m) => (None, m)
        }
        match tool_outcome {
          (Some(result), _) => {
            let result_map = match result {
              Json::Object(m) => m
              _ => Map::from_array([])
            }
            let text = match opt_string(result_map, "text") {
              Some(t) => t
              None => ""
            }
            let is_error = match result_map.get("isError") {
              Some(Json::True) => true
              _ => false
            }
            json_obj([
              ("jsonrpc", Json::string("2.0")),
              ("id", id),
              (
                "result",
                json_obj([
                  (
                    "content",
                    Json::array([
                      json_obj([
                        ("type", Json::string("text")),
                        ("text", Json::string(text)),
                      ]),
                    ]),
                  ),
                  ("isError", Json::boolean(is_error)),
                ]),
              ),
            ])
          }
          (None, message) =>
            json_obj([
              ("jsonrpc", Json::string("2.0")),
              ("id", id),
              (
                "result",
                json_obj([
                  (
                    "content",
                    Json::array([
                      json_obj([
                        ("type", Json::string("text")),
                        (
                          "text",
                          Json::string(
                            if message == "" {
                              "daemon unavailable"
                            } else {
                              message
                            },
                          ),
                        ),
                      ]),
                    ]),
                  ),
                  ("isError", Json::boolean(true)),
                ]),
              ),
            ])
        }
      }
      _ => rpc_error_json(id, -32601, "method not found: " + meth)
    }
    write_stdout(response.stringify())
  }
  0
}

///|
async fn run_doctor(args : Array[String]) -> Int32 {
  let cwd = if args.length() >= 4 && args[2] == "--cwd" {
    args[3]
  } else if args.length() == 2 {
    current_dir()
  } else {
    println("usage: context-moon doctor [--cwd <dir>]")
    return 2
  }
  let project = @project.resolve(cwd) catch {
    @project.ProjectError(m) => {
      println("doctor: cannot resolve project: " + m)
      return 1
    }
  }
  let db_path = @daemon.data_root() +
    "/projects/" +
    project.project_key +
    "/context.db"
  if cm_cli_file_exists_raw(@utf8.encode(db_path)) == 0 {
    println("doctor: database not found: " + db_path)
    return 1
  }
  let store = @store.Store::open_readonly(db_path) catch {
    @store.StoreError(m) => {
      println("doctor: " + m)
      return 1
    }
  }
  let report = @admin.doctor(store) catch {
    @admin.AdminError(m) => {
      store.close() catch {
        @store.StoreError(_) => ()
      }
      println("doctor: " + m)
      return 1
    }
  }
  store.close() catch {
    @store.StoreError(m) => {
      println("doctor: " + m)
      return 1
    }
  }
  println(report)
  if report.contains("result = OK") {
    0
  } else {
    1
  }
}

///|
async fn run_exec_worker(_args : Array[String]) -> Int32 {
  let line = match read_stdin_line() {
    Some(l) => l
    None => ""
  }
  if line == "" {
    return 2
  }
  let response = @daemon.handle_request_inline(line)
  write_stdout(response)
  0
}

///|
fn run_exec_reaper(args : Array[String]) -> Int32 {
  if args.length() < 4 {
    return 2
  }
  let pid = @string.parse_int(args[2]) catch { _ => return 2 }
  @exec.reap_and_remove(pid, args[3])
  0
}

///|
pub async fn run_extra(args : Array[String]) -> Int32 {
  if args.length() <= 1 {
    return -1
  }
  match args[1] {
    "daemon" => @daemon.run()
    "server" | "mcp" => run_mcp(args)
    "hook" => run_hook(args)
    "tool" => run_tool_bridge(args)
    "tools" => run_tools(args)
    "__exec-worker" => run_exec_worker(args)
    "__exec-reaper" => run_exec_reaper(args)
    "doctor" => run_doctor(args)
    "setup" => run_setup(args)
    "migrate" => run_migrate(args)
    "upgrade" => run_upgrade(args)
    _ => -1
  }
}
