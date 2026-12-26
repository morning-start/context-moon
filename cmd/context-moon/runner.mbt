///|
extern "c" fn cm_cli_read_line_raw() -> Bytes = "cm_cli_read_line"
///|
extern "c" fn cm_cli_stdin_is_tty_raw() -> Int32 = "cm_cli_stdin_is_tty"
///|
#borrow(path)
extern "c" fn cm_cli_file_exists_raw(path : Bytes) -> Int32 = "cm_cli_file_exists"
///|
#borrow(data)
extern "c" fn cm_cli_write_stdout_raw(data : Bytes) = "cm_cli_write_stdout"

///|
pub(all) suberror RpcError {
  RpcError(String)
}

///|
pub fn stdin_is_tty() -> Bool {
  cm_cli_stdin_is_tty_raw() != 0
}

///|
fn read_stdin_line() -> String? {
  let bytes = cm_cli_read_line_raw()
  if bytes.length() == 0 { None } else { Some(@utf8.decode_lossy(bytes)) }
}

///|
fn write_stdout(line : String) -> Unit {
  cm_cli_write_stdout_raw(@utf8.encode(line))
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
  let first : @ipc.Conn? = try {
    Some(@ipc.connect(names.pipe, timeout_ms=250))
  } catch {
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
      @ipc.connect(names.pipe, timeout_ms=5000) catch { @ipc.IpcError(m) => raise RpcError(m) }
    }
  }
}

///|
fn rpc_call(args : Array[String], op : String, host : String, session_id : String, project_root : String, cwd : String, payload : Json) -> Json raise RpcError {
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
    @ipc.IpcError(m) => { @ipc.close(conn); raise RpcError(m) }
  }
  @ipc.close(conn)
  let line = match response_text { Some(l) => l; None => raise RpcError("daemon closed the connection without a response") }
  let parsed = @json.parse(line) catch { _ => raise RpcError("invalid JSON from daemon") }
  let map = match parsed { Json::Object(m) => m; _ => raise RpcError("invalid response from daemon") }
  match map.get("ok") {
    Some(Json::True) => match map.get("result") { Some(r) => r; None => Json::null() }
    _ => {
      let message = match map.get("error") {
        Some(Json::Object(em)) => match opt_string(em, "message") { Some(m) => m; None => "daemon error" }
        _ => "daemon error"
      }
      raise RpcError(message)
    }
  }
}

///|
fn current_dir() -> String {
  match @env.current_dir() { Some(d) => d; None => "." }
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
    ("error", json_obj([("code", Json::number(code.to_double())), ("message", Json::string(message))])),
  ])
}

///|
fn run_mcp(args : Array[String]) -> Int32 {
  let host = parse_agent(args)
  let session_id = mcp_session()
  let cwd = current_dir()
  while true {
    let line = match read_stdin_line() { Some(l) => l; None => break }
    if line == "" { continue }
    let parsed = @json.parse(line) catch { _ => { write_stdout(rpc_error_json(Json::null(), -32700, "parse error").stringify()); continue } }
    let map = match parsed { Json::Object(m) => m; _ => { write_stdout(rpc_error_json(Json::null(), -32600, "invalid request").stringify()); continue } }
    let id = match map.get("id") { Some(v) => v; None => Json::null() }
    let meth = match opt_string(map, "method") { Some(m) => m; None => "" }
    let params = match map.get("params") { Some(Json::Object(m)) => m; _ => Map::from_array([]) }
    if meth == "notifications/initialized" || id is Json::Null { continue }
    let response = match meth {
      "initialize" => json_obj([
        ("jsonrpc", Json::string("2.0")),
        ("id", id),
        ("result", json_obj([
          ("protocolVersion", Json::string("2024-11-05")),
          ("capabilities", json_obj([("tools", json_obj([]))])),
          ("serverInfo", json_obj([("name", Json::string("context-mode")), ("version", Json::string("0.1.0"))])),
        ])),
      ])
      "ping" => json_obj([("jsonrpc", Json::string("2.0")), ("id", id), ("result", json_obj([]))])
      "tools/list" => json_obj([
        ("jsonrpc", Json::string("2.0")),
        ("id", id),
        ("result", json_obj([("tools", Json::array(@tools.list_tools()))])),
      ])
      "tools/call" => {
        let name = match opt_string(params, "name") { Some(n) => n; None => "" }
        let arguments = match params.get("arguments") { Some(a) => a; None => json_obj([]) }
        let payload = json_obj([("name", Json::string(name)), ("arguments", arguments)])
        let tool_outcome : (Json?, String) = try {
          (Some(rpc_call(args, "tool.call", host, session_id, cwd, cwd, payload)), "")
        } catch {
          RpcError(m) => (None, m)
        }
        match tool_outcome {
          (Some(result), _) => {
            let result_map = match result { Json::Object(m) => m; _ => Map::from_array([]) }
            let text = match opt_string(result_map, "text") { Some(t) => t; None => "" }
            let is_error = match result_map.get("isError") { Some(Json::True) => true; _ => false }
            json_obj([
              ("jsonrpc", Json::string("2.0")),
              ("id", id),
              ("result", json_obj([
                ("content", Json::array([json_obj([("type", Json::string("text")), ("text", Json::string(text))])])),
                ("isError", Json::boolean(is_error)),
              ])),
            ])
          }
          (None, message) => json_obj([
            ("jsonrpc", Json::string("2.0")),
            ("id", id),
            ("result", json_obj([
              ("content", Json::array([json_obj([("type", Json::string("text")), ("text", Json::string(if message == "" { "daemon unavailable" } else { message }))])])),
              ("isError", Json::boolean(true)),
            ])),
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
fn response_text(response : Json?) -> (String, Bool) {
  match response {
    None => ("", false)
    Some(Json::String(s)) => (s, false)
    Some(Json::Object(m)) => {
      let stdout = match opt_string(m, "stdout") { Some(s) => s; None => "" }
      let stderr = match opt_string(m, "stderr") { Some(s) => s; None => "" }
      let is_error = match m.get("isError") { Some(Json::True) => true; _ => false }
      let text = if stdout != "" && stderr != "" { stdout + "\n" + stderr } else if stdout != "" { stdout } else { stderr }
      (text, is_error)
    }
    _ => ("", false)
  }
}

///|
fn run_hook(args : Array[String]) -> Int32 {
  let host = parse_agent(args)
  let line = match read_stdin_line() { Some(l) => l; None => return 0 }
  if line == "" { return 0 }
  let parsed = @json.parse(line) catch { _ => return 0 }
  let map = match parsed { Json::Object(m) => m; _ => return 0 }
  let event = match opt_string(map, "hook_event_name") { Some(e) => e; None => "" }
  let session_id = match opt_string(map, "session_id") { Some(s) if s != "" => s; _ => mcp_session() }
  let cwd = match opt_string(map, "cwd") { Some(s) if s != "" => s; _ => current_dir() }
  let tool = match opt_string(map, "tool_name") { Some(s) => s; None => "tool" }
  let call_id = match opt_string(map, "tool_use_id") { Some(s) => s; None => "" }
  let tool_response = map.get("tool_response")
  if event == "PreToolUse" {
    let input_map = match map.get("tool_input") { Some(Json::Object(m)) => m; _ => Map::from_array([]) }
    let path = match opt_string(input_map, "file_path") { Some(p) => p; None => match opt_string(input_map, "path") { Some(p) => p; None => "" } }
    let has_range = input_map.contains("offset") || input_map.contains("limit")
    let payload = json_obj([
      ("tool", Json::string(tool)),
      ("path", Json::string(path)),
      ("hasRange", Json::boolean(has_range)),
    ])
    let prepared : Json? = try {
      Some(rpc_call(args, "hook.pre", host, session_id, cwd, cwd, payload))
    } catch {
      RpcError(_) => None
    }
    match prepared {
      Some(Json::Object(rm)) => {
        let decision = match opt_string(rm, "decision") { Some(d) => d; None => "allow" }
        if decision == "deny" {
          let reason = match opt_string(rm, "reason") { Some(r) => r; None => "context-mode: whole-file read denied; use a ranged read (offset/limit)." }
          let response = json_obj([
            ("hookSpecificOutput", json_obj([
              ("hookEventName", Json::string("PreToolUse")),
              ("permissionDecision", Json::string("deny")),
              ("permissionDecisionReason", Json::string(reason)),
            ])),
          ])
          write_stdout(response.stringify())
        }
      }
      _ => ()
    }
    return 0
  }
  if event != "PostToolUse" { return 0 }
  let (text, is_error) = response_text(tool_response)
  if text == "" { return 0 }
  let payload = json_obj([
    ("tool", Json::string(tool)),
    ("text", Json::string(text)),
    ("isError", Json::boolean(is_error)),
    ("callId", Json::string(call_id)),
  ])
  let result : Json? = try {
    Some(rpc_call(args, "hook.post", host, session_id, cwd, cwd, payload))
  } catch {
    RpcError(_) => None
  }
  match result {
    None => return 0
    Some(Json::Object(rm)) => {
      let decision = match opt_string(rm, "decision") { Some(d) => d; None => "allow" }
      if decision != "replace" { return 0 }
      let pointer = match opt_string(rm, "text") { Some(t) => t; None => return 0 }
      let has_stdout = match tool_response {
        Some(Json::Object(tm)) => tm.contains("stdout")
        _ => false
      }
      let response = if has_stdout {
        json_obj([
          ("hookSpecificOutput", json_obj([
            ("hookEventName", Json::string("PostToolUse")),
            ("updatedToolOutput", json_obj([
              ("interrupted", Json::boolean(false)),
              ("stdout", Json::string(pointer)),
            ])),
          ])),
        ])
      } else {
        json_obj([
          ("hookSpecificOutput", json_obj([
            ("hookEventName", Json::string("PostToolUse")),
            ("additionalContext", Json::string(pointer)),
          ])),
        ])
      }
      write_stdout(response.stringify())
    }
    _ => ()
  }
  0
}

///|
fn run_doctor(args : Array[String]) -> Int32 {
  let cwd = if args.length() >= 4 && args[2] == "--cwd" {
    args[3]
  } else if args.length() == 2 {
    current_dir()
  } else {
    println("usage: context-moon doctor [--cwd <dir>]");
    return 2
  }
  let project = @project.resolve(cwd) catch { @project.ProjectError(m) => { println("doctor: cannot resolve project: " + m); return 1 } }
  let db_path = @daemon.data_root() + "/projects/" + project.project_key + "/context.db"
  if cm_cli_file_exists_raw(@utf8.encode(db_path)) == 0 {
    println("doctor: database not found: " + db_path)
    return 1
  }
  let store = @store.Store::open_readonly(db_path) catch { @store.StoreError(m) => { println("doctor: " + m); return 1 } }
  let report = @admin.doctor(store) catch {
    @admin.AdminError(m) => {
      store.close() catch { @store.StoreError(_) => () }
      println("doctor: " + m)
      return 1
    }
  }
  store.close() catch { @store.StoreError(m) => { println("doctor: " + m); return 1 } }
  println(report)
  if report.contains("result = OK") { 0 } else { 1 }
}

///|
pub fn run_extra(args : Array[String]) -> Int32 {
  if args.length() <= 1 { return -1 }
  match args[1] {
    "daemon" => @daemon.run()
    "server" | "mcp" => run_mcp(args)
    "hook" => run_hook(args)
    "doctor" => run_doctor(args)
    _ => -1
  }
}