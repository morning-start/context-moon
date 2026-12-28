///|
#borrow(path, text)
extern "c" fn cm_daemon_append_raw(path : Bytes, text : Bytes) = "cm_daemon_append"

///|
#borrow(path)
extern "c" fn cm_daemon_file_size_raw(path : Bytes) -> Int64 = "cm_daemon_file_size"

///|
#borrow(path, text)
extern "c" fn cm_daemon_write_file_raw(path : Bytes, text : Bytes) = "cm_daemon_write_file"

///|
extern "c" fn cm_daemon_idle_start_raw(ms : Int32) = "cm_daemon_idle_start"

///|
extern "c" fn cm_daemon_idle_enter_raw() = "cm_daemon_idle_enter"

///|
extern "c" fn cm_daemon_idle_leave_raw() = "cm_daemon_idle_leave"

///|
#borrow(request)
extern "c" fn cm_daemon_spawn_worker_raw(
  conn_handle : Int64,
  request : Bytes,
) -> Int32 = "cm_daemon_spawn_worker"

///|
pub(all) suberror DaemonError {
  DaemonError(String)
}

///|
pub let protocol_version : Int32 = 1

///|
pub let schema_version : Int32 = 12

///|
pub let replace_trigger_bytes : Int64 = 4096

///|
pub let replace_return_bytes : Int64 = 96

///|
pub fn data_root() -> String {
  match @env.get_env_var("CONTEXT_MODE_DATA_DIR") {
    Some(v) if v != "" => v
    _ =>
      match @env.get_env_var("USERPROFILE") {
        Some(u) if u != "" => u + "/.context-mode"
        _ =>
          match @env.get_env_var("HOME") {
            Some(h) if h != "" => h + "/.context-mode"
            _ => ".context-mode"
          }
      }
  }
}

///|
fn log_line(message : String) -> Unit {
  let path = data_root() + "/context-moon/logs/daemon.log"
  cm_daemon_append_raw(@utf8.encode(path), @utf8.encode(message))
}

///|
fn ensure_runtime_dirs() -> Unit raise DaemonError {
  @ipc.ensure_dir(data_root() + "/context-moon/run") catch {
    @ipc.IpcError(m) => raise DaemonError(m)
  }
  @ipc.ensure_dir(data_root() + "/context-moon/logs") catch {
    @ipc.IpcError(m) => raise DaemonError(m)
  }
}

///|
fn json_obj(pairs : Array[(String, Json)]) -> Json {
  Json::object(Map::from_array(pairs))
}

///|
fn ok_response(id : String, result : Json) -> String {
  json_obj([
    ("v", Json::number(1.0)),
    ("id", Json::string(id)),
    ("ok", Json::boolean(true)),
    ("result", result),
  ]).stringify()
}

///|
fn err_response(id : String, code : String, message : String) -> String {
  json_obj([
    ("v", Json::number(1.0)),
    ("id", Json::string(id)),
    ("ok", Json::boolean(false)),
    (
      "error",
      json_obj([
        ("code", Json::string(code)),
        ("message", Json::string(message)),
      ]),
    ),
  ]).stringify()
}

///|
fn opt_string(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(Json::String(s)) => Some(s)
    _ => None
  }
}

///|
fn req_string(
  map : Map[String, Json],
  key : String,
) -> String raise DaemonError {
  match opt_string(map, key) {
    Some(s) if s != "" => s
    _ => raise DaemonError("missing or empty '" + key + "'")
  }
}

///|
let store_cache : Map[String, @store.Store] = Map::from_array([])

///|
let store_order : Array[String] = []

///|
let max_store_pool : Int32 = 4

///|
fn close_pool() -> Unit {
  for key in store_order {
    match store_cache.get(key) {
      Some(store) => store.close() catch { @store.StoreError(_) => () }
      None => ()
    }
  }
  store_order.clear()
  store_cache.clear()
}

///|
async fn open_project(
  project_root : String,
) -> (@project.Project, @store.Store) raise DaemonError {
  let project = @project.resolve(project_root) catch {
    @project.ProjectError(m) => raise DaemonError(m)
  }
  let dir = data_root() + "/projects/" + project.project_key
  @ipc.ensure_dir(dir) catch {
    @ipc.IpcError(m) => raise DaemonError(m)
  }
  // Upstream-compatible live owner marker: owners/<serverId>.pid containing this PID.
  let owners = dir + "/owners"
  @ipc.ensure_dir(owners) catch {
    @ipc.IpcError(m) => raise DaemonError(m)
  }
  let owner_file = owners +
    "/context-moon-" +
    @ipc.process_id().to_string() +
    ".pid"
  cm_daemon_write_file_raw(
    @utf8.encode(owner_file),
    @utf8.encode(@ipc.process_id().to_string()),
  )
  match store_cache.get(project.project_key) {
    Some(store) => {
      log_line("store pool hit " + project.project_key)
      // Move the hit to the most-recently-used end so eviction is LRU.
      let mut i = 0
      while i < store_order.length() {
        if store_order[i] == project.project_key {
          let _ = store_order.remove(i)
          break
        }
        i += 1
      }
      store_order.push(project.project_key)
      return (project, store)
    }
    None => ()
  }
  if store_order.length() >= max_store_pool {
    let old = store_order.remove(0)
    log_line("store pool evict " + old)
    match store_cache.remove_and_get(old) {
      Some(store) => store.close() catch { @store.StoreError(_) => () }
      None => ()
    }
  }
  let store = @store.Store::open(dir + "/context.db") catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  log_line("store pool open " + project.project_key)
  store_cache.set(project.project_key, store)
  store_order.push(project.project_key)
  (project, store)
}

///|
fn bytes_of(text : String) -> Int64 {
  @utf8.encode(text).length().to_int64()
}

///|
fn preview(text : String, max_bytes : Int32) -> String {
  let bytes = @utf8.encode(text)
  if bytes.length() <= max_bytes {
    text
  } else {
    @utf8.decode_lossy(bytes.exact_view(start=0, end=max_bytes))
  }
}

///|

///|
fn stable_json(value : Json) -> String {
  match value {
    Json::Array(items) => {
      let parts : Array[String] = []
      for item in items {
        parts.push(stable_json(item))
      }
      "[" + parts.join(",") + "]"
    }
    Json::Object(m) => {
      let keys : Array[String] = []
      for k in m.keys() {
        keys.push(k)
      }
      let sorted : Array[String] = []
      for k in keys {
        let mut pos = sorted.length()
        sorted.push(k)
        while pos > 0 && sorted[pos - 1] > sorted[pos] {
          let tmp = sorted[pos - 1]
          sorted[pos - 1] = sorted[pos]
          sorted[pos] = tmp
          pos -= 1
        }
      }
      let parts : Array[String] = []
      for k in sorted {
        match m.get(k) {
          Some(v) =>
            parts.push(Json::string(k).stringify() + ":" + stable_json(v))
          None => ()
        }
      }
      "{" + parts.join(",") + "}"
    }
    _ => value.stringify()
  }
}

///|
fn tool_path_of(map : Map[String, Json]) -> String {
  for k in ["file_path", "path", "absolute_path", "filePath"] {
    match map.get(k) {
      Some(Json::String(s)) => return s
      _ => ()
    }
  }
  ""
}

///|
fn exit_code_of(text : String) -> Int64 {
  let prefix = "Exit code "
  let mut first = ""
  for line in text.split("\n") {
    first = line.to_string()
    break
  }
  if !first.has_prefix(prefix) {
    return -1L
  }
  let rest = first.substring(start=prefix.length())
  let mut n : Int64 = 0L
  let mut digits = 0
  for ch in rest {
    if ch < '0' || ch > '9' {
      break
    }
    n = n * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    digits += 1
  }
  if digits == 0 {
    -1L
  } else {
    n
  }
}

///|
fn is_edit_tool(tool : String) -> Bool {
  let lower = tool.to_lower()
  lower == "edit" ||
  lower == "write" ||
  lower == "multiedit" ||
  lower == "notebookedit" ||
  lower == "apply_patch" ||
  lower == "edit_file" ||
  lower == "write_file" ||
  lower == "str_replace_editor" ||
  lower == "create_file"
}

///|
fn is_shell_tool(tool : String) -> Bool {
  let lower = tool.to_lower()
  lower == "bash" ||
  lower == "powershell" ||
  lower == "shell" ||
  lower == "run_shell_command" ||
  lower == "exec_command" ||
  lower == "terminal" ||
  lower == "execute_command"
}

///|
fn tool_command_of(map : Map[String, Json]) -> String {
  for k in ["command", "cmd", "code"] {
    match map.get(k) {
      Some(Json::String(s)) => return s
      _ => ()
    }
  }
  ""
}

///|
fn tool_intent_of(map : Map[String, Json]) -> String {
  let parts : Array[String] = []
  for
    k in [
      "prompt", "description", "command", "cmd", "file_path", "path", "url", "pattern",
      "query",
    ] {
    match map.get(k) {
      Some(Json::String(s)) if s.trim().length() > 0 => parts.push(s)
      _ => ()
    }
  }
  parts.join(" ")
}

///|
/// Quote-aware whitespace folding outside quotes, matching the journal command key.
fn canonical_command(code : String) -> String {
  let sb = StringBuilder()
  let mut quote : Int32 = 0
  let mut escaped = false
  let mut gap = false
  for ch in code {
    let c = ch.to_int()
    if quote == 0 && !escaped && (c == 32 || c == 9 || c == 10 || c == 13) {
      if sb.to_string().length() > 0 {
        gap = true
      }
      continue
    }
    if gap {
      sb.write_char(' ')
      gap = false
    }
    sb.write_char(ch)
    if escaped {
      escaped = false
    } else if c == 92 && quote != 39 {
      escaped = true
    } else if quote == 0 && (c == 39 || c == 34) {
      quote = c
    } else if c == quote {
      quote = 0
    }
  }
  sb.to_string()
}

///|
fn insert_toolerr_event(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  tool : String,
  key : String,
  path : String,
  exit_code : Int64,
  body : String,
  bytes : Int64,
  returned_bytes : Int64,
) -> Unit raise DaemonError {
  let now = @env.now().reinterpret_as_int64()
  let stmt = store.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, tool, key, path, ok, exit_code, bytes, body, turn, sandbox_bytes, returned_bytes, created_at, accessed_at) VALUES (?, ?, ?, 'toolerr', ?, ?, ?, 0, ?, ?, ?, 0, ?, ?, ?, ?)",
  ) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(1, session_id) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(2, worktree) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(3, agent) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(4, tool) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(5, key) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(6, path) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(7, exit_code) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(8, bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(9, body) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(10, bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(11, returned_bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(12, now) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(13, now) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  let _ = stmt.step() catch { @store.StoreError(m) => raise DaemonError(m) }
  stmt.finalize()
}

///|
fn insert_journal_event(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  kind : String,
  tool : String,
  key : String,
  path : String,
  ok : Int64,
  exit_code : Int64,
  body : String,
  bytes : Int64,
  returned_bytes : Int64,
) -> Unit raise DaemonError {
  let now = @env.now().reinterpret_as_int64()
  let stmt = store.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, tool, key, path, ok, exit_code, bytes, body, turn, sandbox_bytes, returned_bytes, created_at, accessed_at) VALUES (?, ?, ?, ?, ?, NULLIF(?, ''), NULLIF(?, ''), ?, NULLIF(?, -1), ?, ?, 0, ?, ?, ?, ?)",
  ) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(1, session_id) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(2, worktree) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(3, agent) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(4, kind) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(5, tool) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(6, key) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(7, path) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(8, ok) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(9, exit_code) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(10, bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_text(11, body) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(12, bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(13, returned_bytes) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(14, now) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  stmt.bind_int(15, now) catch {
    @store.StoreError(m) => raise DaemonError(m)
  }
  let _ = stmt.step() catch { @store.StoreError(m) => raise DaemonError(m) }
  stmt.finalize()
}

///|
async fn handle_hook_post(
  host : String,
  session_id : String,
  project_root : String,
  payload : Json,
) -> String raise DaemonError {
  let map = match payload {
    Json::Object(m) => m
    _ => raise DaemonError("payload must be an object")
  }
  let tool = match opt_string(map, "tool") {
    Some(s) => s
    None => "tool"
  }
  let text = match opt_string(map, "text") {
    Some(s) => s
    None => raise DaemonError("payload.text is required")
  }
  let is_error = match map.get("isError") {
    Some(Json::True) => true
    _ => false
  }
  let call_id = match opt_string(map, "callId") {
    Some(s) if s != "" => s
    _ => @env.now().to_string()
  }
  let input_map = match map.get("tool_input") {
    Some(Json::Object(m)) => m
    _ => Map::from_array([])
  }
  let path = tool_path_of(input_map)
  let edit = is_edit_tool(tool)
  let shell = is_shell_tool(tool)
  let toolerr_key = if is_error {
    tool + ":" + stable_json(Json::object(input_map))
  } else {
    ""
  }
  let cmd_key = if shell {
    tool + ":" + canonical_command(tool_command_of(input_map))
  } else {
    ""
  }
  let exit_code = exit_code_of(text)
  let bytes = bytes_of(text)
  if bytes <= replace_trigger_bytes && !is_error {
    if edit || shell {
      let (project, store) = open_project(project_root)
      let kind = if edit { "edit" } else { "cmd" }
      let event_key = if shell { cmd_key } else { "" }
      insert_journal_event(
        store,
        session_id,
        project.worktree,
        host,
        kind,
        tool,
        event_key,
        path,
        1L,
        exit_code,
        text,
        bytes,
        bytes,
      ) catch {
        DaemonError(m) => log_line("hook.post event insert failed: " + m)
      }
    }
    return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let (project, store) = open_project(project_root)
  if bytes <= replace_trigger_bytes {
    insert_toolerr_event(
      store,
      session_id,
      project.worktree,
      host,
      tool,
      toolerr_key,
      path,
      exit_code,
      text,
      bytes,
      bytes,
    ) catch {
      DaemonError(m) => log_line("hook.post event insert failed: " + m)
    }
    return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let label = "context-moon:post:" +
    tool +
    ":" +
    call_id +
    (if is_error { ":error" } else { "" })
  let indexed_source = try {
    let result = @index.index_text(
      store,
      session_id,
      project.worktree,
      host,
      label,
      text,
    )
    Some(result.source_id)
  } catch {
    @index.IndexError(m) => {
      log_line("hook.post index failed: " + m)
      None
    }
  }
  match indexed_source {
    None =>
      return json_obj([
        ("decision", Json::string("allow")),
        ("meta", json_obj([("indexed", Json::boolean(false))])),
      ]).stringify()
    Some(_) => ()
  }
  let mut pointer = "context-mode: " +
    tool +
    " output was " +
    bytes.to_string() +
    " bytes. The full output was indexed as \"" +
    label +
    "\". Use ctx_search with queries describing what you need; the full output remains in the local Context Mode index."
  if is_error {
    pointer += "\nFirst " +
      preview(text, 300).length().to_string() +
      " characters:\n" +
      preview(text, 300)
  } else {
    match indexed_source {
      Some(source_id) => {
        let intent = tool_intent_of(input_map)
        if intent != "" {
          let lines : Array[@index.LineHit] = @index.select_lines(
            store, session_id, source_id, intent, 8,
          ) catch {
            @index.IndexError(m) => {
              log_line("hook.post select failed: " + m)
              []
            }
          }
          if lines.length() > 0 {
            let bodies : Array[String] = []
            for line in lines {
              bodies.push(line.body)
            }
            let selected = @index.pack_lines(bodies, replace_return_bytes)
            if selected != "" {
              pointer = selected + "\n" + pointer
            }
          }
        }
      }
      None => ()
    }
  }
  let returned = if is_error { bytes } else { bytes_of(pointer) }
  let kind = if is_error {
    "toolerr"
  } else if edit {
    "edit"
  } else if shell {
    "cmd"
  } else {
    "index"
  }
  let body = if kind == "index" { "" } else { text }
  let event_key = if kind == "toolerr" {
    toolerr_key
  } else if kind == "cmd" {
    cmd_key
  } else if kind == "index" {
    if path != "" {
      path
    } else {
      tool
    }
  } else {
    ""
  }
  try {
    if is_error {
      insert_toolerr_event(
        store,
        session_id,
        project.worktree,
        host,
        tool,
        event_key,
        path,
        exit_code,
        body,
        bytes,
        returned,
      )
    } else {
      insert_journal_event(
        store,
        session_id,
        project.worktree,
        host,
        kind,
        tool,
        event_key,
        path,
        1L,
        exit_code,
        body,
        bytes,
        returned,
      )
    }
  } catch {
    DaemonError(m) => {
      log_line("hook.post event insert failed: " + m)
      return json_obj([
        ("decision", Json::string("allow")),
        ("meta", json_obj([("indexed", Json::boolean(false))])),
      ]).stringify()
    }
  }
  json_obj([
    ("decision", Json::string("replace")),
    ("text", Json::string(pointer)),
    ("source", Json::string(label)),
    ("bytes", Json::number(bytes.to_double())),
    ("savedBytes", Json::number((bytes - returned).to_double())),
  ]).stringify()
}

///|
const READ_DENY_BYTES : Int64 = 16384

///|
fn handle_hook_pre(payload : Json, cwd : String) -> String raise DaemonError {
  let map = match payload {
    Json::Object(m) => m
    _ => raise DaemonError("payload must be an object")
  }
  let tool = match opt_string(map, "tool") {
    Some(s) => s
    None => ""
  }
  let lower = tool.to_lower()
  if lower != "read" && lower != "read_file" {
    return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let has_range = match map.get("hasRange") {
    Some(Json::True) => true
    _ => false
  }
  if has_range {
    return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let path = match opt_string(map, "path") {
    Some(s) if s != "" => s
    _ => return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let is_abs = if path.length() >= 2 && path.get(1) is Some(':') {
    true
  } else {
    path.has_prefix("/") || path.has_prefix("\\")
  }
  let full = if is_abs { path } else { cwd + "/" + path }
  let size = cm_daemon_file_size_raw(@utf8.encode(full))
  if size <= READ_DENY_BYTES {
    return json_obj([("decision", Json::string("allow"))]).stringify()
  }
  let reason = "context-mode: \"" +
    path +
    "\" is " +
    size.to_string() +
    " bytes; reading it whole would put all of it in the conversation. Read a ranged part with offset/limit, or call ctx_execute({language:\"shell\", code:\"head -50 '" +
    path +
    "'\"}); print only the answer."
  json_obj([
    ("decision", Json::string("deny")),
    ("reason", Json::string(reason)),
  ]).stringify()
}

///|
async fn handle_session(
  op : String,
  host : String,
  session_id : String,
  project_root : String,
  payload : Json,
) -> String raise DaemonError {
  let (project, store) = open_project(project_root)
  let map = match payload {
    Json::Object(m) => m
    _ => Map::from_array([])
  }
  let result = if op == "session.start" {
    let notice = @session.start(store, session_id) catch {
      @session.SessionError(m) => raise DaemonError(m)
    }
    json_obj([("text", Json::string(notice))])
  } else if op == "session.prompt" {
    let text = match opt_string(map, "text") {
      Some(t) => t
      None =>
        match opt_string(map, "prompt") {
          Some(t) => t
          None => ""
        }
    }
    @session.prompt(store, session_id, project.worktree, host, text) catch {
      @session.SessionError(m) => raise DaemonError(m)
    }
    json_obj([])
  } else if op == "session.compact" || op == "session.state" {
    let block = @session.state_block(store, session_id) catch {
      @session.SessionError(m) => raise DaemonError(m)
    }
    json_obj([("text", Json::string(block))])
  } else {
    json_obj([])
  }
  result.stringify()
}

///|
async fn handle_tool_call(
  host : String,
  session_id : String,
  worktree : String,
  cwd : String,
  payload : Json,
) -> String raise DaemonError {
  let map = match payload {
    Json::Object(m) => m
    _ => raise DaemonError("payload must be an object")
  }
  let name = req_string(map, "name")
  let arguments = match map.get("arguments") {
    Some(v) => v
    None => Json::object(Map::from_array([]))
  }
  let (project, store) = open_project(worktree)
  let result = @tools.call_at(
    store,
    session_id,
    project.worktree,
    cwd,
    host,
    name,
    arguments,
  ) catch {
    @tools.ToolError(m) => raise DaemonError(m)
  }
  json_obj([
    ("text", Json::string(result.text)),
    ("isError", Json::boolean(result.is_error)),
  ]).stringify()
}

///|
async fn dispatch(
  line : String,
  conn_handle : Int64,
  offload_exec : Bool,
) -> (String, Bool) {
  let parsed = @json.parse(line) catch {
    _ => return (err_response("", "BAD_REQUEST", "invalid JSON"), false)
  }
  let map = match parsed {
    Json::Object(m) => m
    _ =>
      return (
        err_response("", "BAD_REQUEST", "request must be a JSON object"),
        false,
      )
  }
  let id = match opt_string(map, "id") {
    Some(s) => s
    None => ""
  }
  let op = match opt_string(map, "op") {
    Some(s) => s
    None => return (err_response(id, "BAD_REQUEST", "missing op"), false)
  }
  let version_ok = match map.get("v") {
    Some(Json::Number(n, ..)) => n == 1.0
    None => true
    _ => false
  }
  if !version_ok {
    return (
      err_response(
        id, "UNSUPPORTED_VERSION", "unsupported protocol version; expected 1",
      ),
      false,
    )
  }
  if op == "health" {
    let result = json_obj([
      ("version", Json::string("0.1.0")),
      ("protocol", Json::number(1.0)),
      ("schema", Json::number(12.0)),
      ("dataRoot", Json::string(data_root())),
    ])
    return (ok_response(id, result), false)
  }
  if op == "shutdown" {
    return (
      ok_response(id, json_obj([("shutdown", Json::boolean(true))])),
      true,
    )
  }
  let session_ops = [
    "session.start", "session.prompt", "session.compact", "session.state", "session.end",
  ]
  let is_session_op = session_ops.contains(op)
  if op != "hook.post" &&
    op != "hook.pre" &&
    op != "tool.call" &&
    !is_session_op {
    return (err_response(id, "UNKNOWN_OP", "unknown op: " + op), false)
  }
  let host = match opt_string(map, "host") {
    Some(s) if s != "" => s
    _ => "claude-code"
  }
  let session_id = match opt_string(map, "sessionId") {
    Some(s) => s
    None => return (err_response(id, "BAD_REQUEST", "missing sessionId"), false)
  }
  let project_root = match opt_string(map, "projectRoot") {
    Some(s) if s != "" => s
    _ =>
      match opt_string(map, "cwd") {
        Some(s) if s != "" => s
        _ =>
          return (
            err_response(id, "BAD_REQUEST", "missing projectRoot/cwd"),
            false,
          )
      }
  }
  let payload = match map.get("payload") {
    Some(p) => p
    None => Json::object(Map::from_array([]))
  }
  let cwd = match opt_string(map, "cwd") {
    Some(c) if c != "" => c
    _ => project_root
  }
  if offload_exec && op == "tool.call" {
    let pm = match payload {
      Json::Object(m) => m
      _ => Map::from_array([])
    }
    let tool_name = match pm.get("name") {
      Some(Json::String(s)) => s
      _ => ""
    }
    if tool_name == "ctx_execute" || tool_name == "ctx_batch" {
      let rc = cm_daemon_spawn_worker_raw(conn_handle, @utf8.encode(line))
      if rc == 0 {
        return ("", false)
      }
      log_line(
        "worker spawn failed rc=" + rc.to_string() + "; running inline op=" + op,
      )
    }
  }
  let result = try {
    if op == "hook.post" {
      handle_hook_post(host, session_id, project_root, payload)
    } else if op == "hook.pre" {
      handle_hook_pre(payload, cwd)
    } else if op == "tool.call" {
      handle_tool_call(host, session_id, project_root, cwd, payload)
    } else {
      handle_session(op, host, session_id, project_root, payload)
    }
  } catch {
    DaemonError(m) => {
      log_line("request error: " + m + " op=" + op)
      return (err_response(id, "INTERNAL", m), false)
    }
  }
  (
    ok_response(
      id,
      @json.parse(result) catch {
        _ => Json::object(Map::from_array([]))
      },
    ),
    false,
  )
}

///|
pub async fn handle_request(line : String) -> String {
  let (response, _) = dispatch(line, 0L, false)
  response
}

///|
/// Same as handle_request but used by the execution worker process, which must
/// run tool.call inline instead of handing it off again.
pub async fn handle_request_inline(line : String) -> String {
  let (response, _) = dispatch(line, 0L, false)
  response
}

///|
pub async fn run() -> Int32 {
  let names = @ipc.names()
  let rc = @ipc.lock_acquire(names.mutex)
  if rc == 1 {
    println("SERVER_REFUSED reason=already-running")
    return 2
  }
  if rc != 0 {
    println("DAEMON_ERROR stage=lock code=" + rc.to_string())
    return 3
  }
  ensure_runtime_dirs() catch {
    DaemonError(m) => {
      println("DAEMON_ERROR stage=dir " + m)
      @ipc.lock_release()
      return 4
    }
  }
  let listener = @ipc.listen(names.pipe) catch {
    @ipc.IpcError(m) => {
      println("DAEMON_ERROR stage=listen " + m)
      @ipc.lock_release()
      return 5
    }
  }
  let idle_ms : Int32 = match @env.get_env_var("CONTEXT_MOON_IDLE_MS") {
    Some(s) => @string.parse_int(s) catch { _ => 1800000 }
    None => 1800000
  }
  cm_daemon_idle_start_raw(idle_ms)
  println("DAEMON_LISTENING pipe=" + names.pipe)
  log_line("daemon listening " + names.pipe)
  let mut terminate = false
  while !terminate {
    let conn = @ipc.accept(listener) catch {
      @ipc.IpcError(m) => {
        log_line("accept failed: " + m)
        terminate = true
        break
      }
    }
    let mut open = true
    let mut handed_off = false
    while open {
      let line_opt : String? = @ipc.read_line(conn) catch {
        @ipc.IpcError(m) => {
          log_line("read failed: " + m)
          None
        }
      }
      match line_opt {
        None => open = false
        Some(line) =>
          if line != "" {
            cm_daemon_idle_enter_raw()
            let (response, shutdown) = dispatch(
              line,
              @ipc.raw_handle(conn),
              true,
            )
            if response == "" {
              handed_off = true
              open = false
            } else {
              @ipc.write_line(conn, response) catch {
                @ipc.IpcError(m) => {
                  log_line("write failed: " + m)
                  open = false
                }
              }
            }
            cm_daemon_idle_leave_raw()
            if shutdown {
              terminate = true
              open = false
            }
          }
      }
    }
    if handed_off {
      @ipc.detach(conn)
    } else {
      @ipc.disconnect(conn)
    }
  }
  @ipc.close_listener(listener)
  close_pool()
  @ipc.lock_release()
  0
}
