///|
fn alias_string(map : Map[String, Json], keys : Array[String]) -> String? {
  for key in keys {
    match map.get(key) {
      Some(Json::String(s)) if s != "" => return Some(s)
      _ => ()
    }
  }
  None
}

///|
fn field_object(
  map : Map[String, Json],
  keys : Array[String],
) -> Map[String, Json] {
  for key in keys {
    match map.get(key) {
      Some(Json::Object(m)) => return m
      _ => ()
    }
  }
  Map::from_array([])
}

///|
fn result_field(map : Map[String, Json], keys : Array[String]) -> Json? {
  for key in keys {
    match map.get(key) {
      Some(Json::Null) => ()
      Some(v) => return Some(v)
      None => ()
    }
  }
  None
}

///|
fn normalize_event(raw : String) -> String {
  match raw.to_lower() {
    "sessionstart" | "session_start" | "session-start" => "SessionStart"
    "userpromptsubmit"
    | "user_prompt_submit"
    | "userpromptsubmitted"
    | "input" => "UserPromptSubmit"
    "pretooluse"
    | "pre_tool_use"
    | "pre-tool-use"
    | "tool_call"
    | "beforetool" => "PreToolUse"
    "posttooluse"
    | "post_tool_use"
    | "post-tool-use"
    | "tool_result"
    | "aftertool" => "PostToolUse"
    "posttoolusefailure" | "post_tool_use_failure" | "tool_error" =>
      "PostToolUseFailure"
    "sessionend" | "session_end" | "session_shutdown" => "SessionEnd"
    _ => raw
  }
}

///|
fn extract_text(value : Json) -> String {
  match value {
    Json::String(s) => s
    Json::Array(items) => {
      let parts : Array[String] = []
      for item in items {
        let t = extract_text(item)
        if t != "" {
          parts.push(t)
        }
      }
      parts.join("\n")
    }
    Json::Object(m) => {
      let stdout = match m.get("stdout") {
        Some(Json::String(s)) => s
        _ => ""
      }
      let stderr = match m.get("stderr") {
        Some(Json::String(s)) => s
        _ => ""
      }
      if stdout != "" || stderr != "" {
        if stdout != "" && stderr != "" {
          stdout + "\n" + stderr
        } else if stdout != "" {
          stdout
        } else {
          stderr
        }
      } else {
        match m.get("content") {
          Some(v) => extract_text(v)
          None =>
            match m.get("textResultForLlm") {
              Some(Json::String(s)) => s
              _ =>
                match m.get("text") {
                  Some(Json::String(s)) => s
                  _ => ""
                }
            }
        }
      }
    }
    _ => ""
  }
}

///|
fn result_is_error(event : String, value : Json?) -> Bool {
  if event == "PostToolUseFailure" {
    return true
  }
  match value {
    Some(Json::Object(m)) =>
      match m.get("isError") {
        Some(Json::True) => true
        _ =>
          match m.get("is_error") {
            Some(Json::True) => true
            _ =>
              match m.get("error") {
                Some(Json::String(s)) if s != "" => true
                _ => false
              }
          }
      }
    _ => false
  }
}

///|
fn value_has_stdout(value : Json?) -> Bool {
  match value {
    Some(Json::Object(m)) => m.contains("stdout")
    _ => false
  }
}

///|
fn write_context_output(
  host : String,
  event_name : String,
  text : String,
) -> Unit {
  if host == "pi" || host == "dsh" {
    write_stdout(
      json_obj([("additionalContext", Json::string(text))]).stringify(),
    )
  } else {
    write_stdout(
      json_obj([
        (
          "hookSpecificOutput",
          json_obj([
            ("hookEventName", Json::string(event_name)),
            ("additionalContext", Json::string(text)),
          ]),
        ),
      ]).stringify(),
    )
  }
}

///|
fn write_pretool_deny(host : String, reason : String) -> Unit {
  if host == "pi" || host == "dsh" {
    write_stdout(
      json_obj([
        ("permissionDecision", Json::string("deny")),
        ("permissionDecisionReason", Json::string(reason)),
      ]).stringify(),
    )
  } else {
    write_stdout(
      json_obj([
        (
          "hookSpecificOutput",
          json_obj([
            ("hookEventName", Json::string("PreToolUse")),
            ("permissionDecision", Json::string("deny")),
            ("permissionDecisionReason", Json::string(reason)),
          ]),
        ),
      ]).stringify(),
    )
  }
}

///|
fn write_post_replace(
  host : String,
  event_name : String,
  tool_response : Json?,
  pointer : String,
) -> Unit {
  if host == "codex" {
    // Upstream Codex hooks declare no replace capability: index the result, return no patch.
    return
  } else if host == "pi" || host == "dsh" {
    write_stdout(
      json_obj([
        ("replace", Json::boolean(true)),
        ("text", Json::string(pointer)),
      ]).stringify(),
    )
  } else if value_has_stdout(tool_response) {
    write_stdout(
      json_obj([
        (
          "hookSpecificOutput",
          json_obj([
            ("hookEventName", Json::string(event_name)),
            (
              "updatedToolOutput",
              json_obj([
                ("interrupted", Json::boolean(false)),
                ("stdout", Json::string(pointer)),
              ]),
            ),
          ]),
        ),
      ]).stringify(),
    )
  } else {
    match tool_response {
      Some(Json::String(_)) | Some(Json::Array(_)) =>
        write_stdout(
          json_obj([
            (
              "hookSpecificOutput",
              json_obj([
                ("hookEventName", Json::string(event_name)),
                ("updatedToolOutput", Json::string(pointer)),
              ]),
            ),
          ]).stringify(),
        )
      _ =>
        write_stdout(
          json_obj([
            (
              "hookSpecificOutput",
              json_obj([
                ("hookEventName", Json::string(event_name)),
                ("additionalContext", Json::string(pointer)),
              ]),
            ),
          ]).stringify(),
        )
    }
  }
}

///|
fn run_hook(args : Array[String]) -> Int32 {
  let host = parse_agent(args)
  if host != "claude-code" && host != "codex" && host != "pi" && host != "dsh" {
    return 0
  }
  let line = match read_stdin_line() {
    Some(l) => l
    None => return 0
  }
  if line == "" {
    return 0
  }
  let parsed = @json.parse(line) catch { _ => return 0 }
  let map = match parsed {
    Json::Object(m) => m
    _ => return 0
  }
  let raw_event = match
    alias_string(map, ["hook_event_name", "hookEventName", "event", "type"]) {
    Some(e) => e
    None => ""
  }
  let event = normalize_event(raw_event)
  let session_id = match
    alias_string(map, ["session_id", "sessionId", "session"]) {
    Some(s) => s
    None => mcp_session()
  }
  let cwd = match
    alias_string(map, [
      "cwd", "workspace", "projectRoot", "project_root", "workspaceFolder", "directory",
    ]) {
    Some(s) => s
    None => current_dir()
  }
  let tool = match alias_string(map, ["tool_name", "toolName", "tool"]) {
    Some(s) => s
    None => "tool"
  }
  let call_id = match
    alias_string(map, ["tool_use_id", "toolCallId", "call_id", "callId"]) {
    Some(s) => s
    None => ""
  }
  if event == "SessionStart" {
    let source = match alias_string(map, ["source", "trigger"]) {
      Some(s) => s.to_lower()
      None => ""
    }
    let compact = source == "compact" ||
      source == "compaction" ||
      source == "precompact"
    let op = if compact { "session.state" } else { "session.start" }
    let result : Json? = Some(
      rpc_call(args, op, host, session_id, cwd, cwd, json_obj([])),
    ) catch {
      RpcError(_) => None
    }
    match result {
      Some(Json::Object(rm)) =>
        match opt_string(rm, "text") {
          Some(text) if text != "" =>
            write_context_output(host, "SessionStart", text)
          _ => ()
        }
      _ => ()
    }
    return 0
  }
  if event == "SessionEnd" {
    let _ = Some(
      rpc_call(args, "session.end", host, session_id, cwd, cwd, json_obj([])),
    ) catch {
      RpcError(_) => None
    }
    return 0
  }
  if event == "UserPromptSubmit" {
    let prompt = match alias_string(map, ["prompt", "message", "text"]) {
      Some(s) => s
      None => ""
    }
    if prompt != "" {
      let payload = json_obj([("text", Json::string(prompt))])
      let _ = Some(
        rpc_call(args, "session.prompt", host, session_id, cwd, cwd, payload),
      ) catch {
        RpcError(_) => None
      }
    }
    return 0
  }
  if event == "PreToolUse" {
    let input_map = field_object(map, [
      "tool_input", "toolInput", "toolArgs", "input", "args",
    ])
    let path = match
      alias_string(input_map, ["file_path", "path", "absolute_path", "filePath"]) {
      Some(p) => p
      None => ""
    }
    let has_range = input_map.contains("offset") ||
      input_map.contains("limit") ||
      input_map.contains("start_line") ||
      input_map.contains("end_line") ||
      input_map.contains("startLine") ||
      input_map.contains("endLine") ||
      input_map.contains("range") ||
      input_map.contains("lines")
    let payload = json_obj([
      ("tool", Json::string(tool)),
      ("path", Json::string(path)),
      ("hasRange", Json::boolean(has_range)),
    ])
    let prepared : Json? = Some(
      rpc_call(args, "hook.pre", host, session_id, cwd, cwd, payload),
    ) catch {
      RpcError(_) => None
    }
    match prepared {
      Some(Json::Object(rm)) => {
        let decision = match opt_string(rm, "decision") {
          Some(d) => d
          None => "allow"
        }
        if decision == "deny" {
          let reason = match opt_string(rm, "reason") {
            Some(r) => r
            None =>
              "context-mode: whole-file read denied; use a ranged read (offset/limit)."
          }
          write_pretool_deny(host, reason)
        }
      }
      _ => ()
    }
    return 0
  }
  if event != "PostToolUse" && event != "PostToolUseFailure" {
    return 0
  }
  let tool_response = match
    result_field(map, [
      "tool_response", "toolResponse", "tool_result", "toolResult", "result", "output",
      "content",
    ]) {
    Some(v) => Some(v)
    None =>
      match map.get("error") {
        Some(v) => Some(v)
        None => None
      }
  }
  let text = match tool_response {
    Some(v) => extract_text(v)
    None => ""
  }
  if text == "" {
    return 0
  }
  let is_error = result_is_error(event, tool_response)
  let input_map = field_object(map, [
    "tool_input", "toolInput", "toolArgs", "input", "args",
  ])
  let payload = json_obj([
    ("tool", Json::string(tool)),
    ("text", Json::string(text)),
    ("isError", Json::boolean(is_error)),
    ("callId", Json::string(call_id)),
    ("tool_input", Json::object(input_map)),
  ])
  let result : Json? = Some(
    rpc_call(args, "hook.post", host, session_id, cwd, cwd, payload),
  ) catch {
    RpcError(_) => None
  }
  match result {
    Some(Json::Object(rm)) => {
      let decision = match opt_string(rm, "decision") {
        Some(d) => d
        None => "allow"
      }
      if decision == "replace" && event == "PostToolUse" {
        match opt_string(rm, "text") {
          Some(pointer) if pointer != "" =>
            write_post_replace(host, event, tool_response, pointer)
          _ => ()
        }
      }
    }
    _ => ()
  }
  0
}

///|
fn flag_value(args : Array[String], flag : String) -> String? {
  let mut i = 2
  while i + 1 < args.length() {
    if args[i] == flag {
      return Some(args[i + 1])
    }
    i += 1
  }
  None
}

///|
fn write_tool_error(message : String) -> Unit {
  write_stdout(
    json_obj([("text", Json::string(message)), ("isError", Json::boolean(true))]).stringify(),
  )
}

///|
fn run_tools(_args : Array[String]) -> Int32 {
  let list = @tools.list_tools()
  write_stdout(json_obj([("tools", Json::array(list))]).stringify())
  0
}

///|
fn run_tool_bridge(args : Array[String]) -> Int32 {
  let host = match flag_value(args, "--agent") {
    Some(v) => v
    None => "pi"
  }
  let name = match flag_value(args, "--name") {
    Some(v) => v
    None => ""
  }
  if name == "" {
    write_tool_error("missing --name")
    return 0
  }
  let session_id = match flag_value(args, "--session") {
    Some(v) => v
    None => mcp_session()
  }
  let cwd = match flag_value(args, "--cwd") {
    Some(v) => v
    None => current_dir()
  }
  let line = match read_stdin_line() {
    Some(l) => l
    None => ""
  }
  let arguments : Json = if line == "" {
    json_obj([])
  } else {
    @json.parse(line) catch {
      _ => {
        write_tool_error("arguments must be valid JSON")
        return 0
      }
    }
  }
  let payload = json_obj([
    ("name", Json::string(name)),
    ("arguments", arguments),
  ])
  let result : Json? = Some(
    rpc_call(args, "tool.call", host, session_id, cwd, cwd, payload),
  ) catch {
    RpcError(m) => {
      write_tool_error(if m == "" { "daemon unavailable" } else { m })
      return 0
    }
  }
  match result {
    Some(Json::Object(rm)) => {
      let text = match opt_string(rm, "text") {
        Some(t) => t
        None => ""
      }
      let is_error = match rm.get("isError") {
        Some(Json::True) => true
        _ => false
      }
      write_stdout(
        json_obj([
          ("text", Json::string(text)),
          ("isError", Json::boolean(is_error)),
        ]).stringify(),
      )
    }
    _ => write_tool_error("daemon returned an invalid tool result")
  }
  0
}
