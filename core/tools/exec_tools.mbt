///|
let shell_languages : Array[String] = [
  "shell", "sh", "bash", "zsh", "dash", "ksh", "fish",
]

///|
priv struct ExecPlan {
  program : String
  args : Array[String]
  temp_path : String
  env : Array[(String, String)]
}

///|
fn is_windows() -> Bool {
  @exec.os_name() == "windows"
}

///|
fn byte_len(s : String) -> Int64 {
  @utf8.encode(s).length().to_int64()
}

///|
fn insert_exec_event(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  tool : String,
  key : String,
  path : String,
  is_error : Bool,
  exit_code : Int64?,
  sandbox_bytes : Int64,
  body : String,
) -> Unit raise ToolError {
  let now = @env.now().reinterpret_as_int64()
  let stmt = store.prepare(
    "INSERT INTO events(session_id, worktree, agent, kind, tool, key, path, ok, exit_code, bytes, body, turn, sandbox_bytes, returned_bytes, created_at, accessed_at) VALUES (?, ?, ?, ?, ?, NULLIF(?, ''), NULLIF(?, ''), ?, NULLIF(?, -1), ?, ?, 0, ?, ?, ?, ?)",
  ) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(1, session_id) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(2, worktree) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(3, agent) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(4, if is_error { "toolerr" } else { "cmd" }) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(5, tool) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(6, key) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(7, path) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(8, if is_error { 0L } else { 1L }) catch {
    @store.StoreError(m) => raise fail(m)
  }
  let exit_value = match exit_code {
    Some(code) => code
    None => -1L
  }
  stmt.bind_int(9, exit_value) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(10, sandbox_bytes) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_text(11, body) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(12, sandbox_bytes) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(13, byte_len(body)) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(14, now) catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.bind_int(15, now) catch {
    @store.StoreError(m) => raise fail(m)
  }
  let _ = stmt.step() catch {
    @store.StoreError(m) => raise fail(m)
  }
  stmt.finalize()
}

///|
/// Journal is best-effort: a failure to write it must not discard the tool
/// result that was already produced (and indexed, when large).
fn journal_exec(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  tool : String,
  key : String,
  path : String,
  is_error : Bool,
  exit_code : Int64?,
  sandbox_bytes : Int64,
  body : String,
) -> Unit {
  try {
    insert_exec_event(
      store,
      session_id,
      worktree,
      agent,
      tool,
      key,
      path,
      is_error,
      exit_code,
      sandbox_bytes,
      body,
    )
  } catch {
    ToolError(_) => ()
  }
}

///|
fn batch_event_key(commands : Array[String]) -> String {
  let joined = commands.join(" ")
  let key = "ctx_batch:" + joined
  if byte_len(key) > 200L {
    head_bytes(key, 200L)
  } else {
    key
  }
}

///|
fn tail_bytes(s : String, max_bytes : Int64) -> String {
  let bytes = @utf8.encode(s)
  let total = bytes.length()
  if max_bytes <= 0L {
    return ""
  }
  let mut start = if total.to_int64() > max_bytes {
    (total.to_int64() - max_bytes).to_int()
  } else {
    0
  }
  while start < total && (bytes[start].to_int() & 0xC0) == 0x80 {
    start += 1
  }
  @utf8.decode_lossy(bytes.exact_view(start~, end=total))
}

///|
fn head_bytes(s : String, max_bytes : Int64) -> String {
  let bytes = @utf8.encode(s)
  let total = bytes.length()
  if max_bytes <= 0L {
    return ""
  }
  let mut end = if total.to_int64() > max_bytes {
    max_bytes.to_int()
  } else {
    total
  }
  if end >= total {
    return s
  }
  while end > 0 && (bytes[end].to_int() & 0xC0) == 0x80 {
    end -= 1
  }
  @utf8.decode_lossy(bytes.exact_view(start=0, end~))
}

///|
fn cap_text(text : String, cap : Int64) -> String {
  if byte_len(text) <= cap {
    return text
  }
  let note = "\n[output truncated at " + cap.to_string() + " bytes]"
  let budget = cap - byte_len(note)
  if budget <= 0L {
    return head_bytes(text, cap)
  }
  head_bytes(text, budget) + note
}

///|
fn json_escape(s : String) -> String {
  s
  .replace_all(old="\\", new="\\\\")
  .replace_all(old="\"", new="\\\"")
  .replace_all(old="\n", new="\\n")
  .replace_all(old="\r", new="\\r")
  .replace_all(old="\t", new="\\t")
}

///|
fn arg_string(map : Map[String, Json], key : String) -> String raise ToolError {
  match map.get(key) {
    Some(Json::String(s)) if s != "" => s
    Some(Json::String(_)) =>
      raise fail("argument '" + key + "' must not be empty")
    Some(Json::Null) | None => raise fail("missing argument '" + key + "'")
    Some(_) => raise fail("argument '" + key + "' must be a string")
  }
}

///|
fn arg_bool(map : Map[String, Json], key : String) -> Bool raise ToolError {
  match map.get(key) {
    None | Some(Json::Null) => false
    Some(Json::True) => true
    Some(Json::False) => false
    Some(_) => raise fail("argument '" + key + "' must be a boolean")
  }
}

///|
fn reject_nul(value : String, what : String) -> Unit raise ToolError {
  for b in @utf8.encode(value) {
    if b == b'\x00' {
      raise fail(what + " must not contain NUL bytes")
    }
  }
}

///|
fn which_first(candidates : Array[String]) -> String {
  for candidate in candidates {
    let found = @exec.which(candidate)
    if found != "" {
      return found
    }
  }
  ""
}

///|
fn shell_invocation(
  language : String,
  code : String,
) -> (String, Array[String]) raise ToolError {
  if is_windows() {
    let bash = @exec.git_bash()
    if bash == "" {
      raise fail(
        "shell requires Git Bash on Windows. Fix: install Git for Windows or use language \"powershell\".",
      )
    }
    return (bash, ["-c", code])
  }
  let mut program = ""
  if language == "shell" {
    program = @exec.which("sh")
  } else {
    program = @exec.which(language)
  }
  if program == "" {
    raise fail(
      "No " +
      language +
      " runtime on PATH. Fix: install it or pick another language.",
    )
  }
  (program, ["-c", code])
}

///|
fn plan_exec(language : String, code : String) -> ExecPlan raise ToolError {
  let env : Array[(String, String)] = [
    ("NO_COLOR", "1"),
    ("FORCE_COLOR", "0"),
    ("PYTHONUTF8", "1"),
  ]
  if language == "shell" {
    let (program, args) = shell_invocation(language, code)
    return { program, args, temp_path: "", env, }
  }
  if language == "powershell" {
    let program = if is_windows() {
      which_first(["pwsh.exe", "pwsh", "powershell.exe"])
    } else {
      which_first(["pwsh", "powershell"])
    }
    if program == "" {
      raise fail(
        "No PowerShell runtime on PATH. Fix: install PowerShell (pwsh) or pick another language.",
      )
    }
    let temp = @exec.write_temp(
      "ps1",
      "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8\n" + code,
    )
    if temp == "" {
      raise fail("cannot create a temporary PowerShell script")
    }
    return {
      program,
      args: [
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", temp,
      ],
      temp_path: temp,
      env,
    }
  }
  if language == "javascript" || language == "typescript" {
    let program = if is_windows() {
      which_first(["node.exe", "node"])
    } else {
      which_first(["node"])
    }
    if program == "" {
      raise fail(
        "No Node runtime on PATH. Fix: install Node.js or pick another language.",
      )
    }
    let ext = if language == "javascript" { "js" } else { "ts" }
    let temp = @exec.write_temp(ext, code)
    if temp == "" {
      raise fail("cannot create a temporary script file")
    }
    return { program, args: [temp], temp_path: temp, env, }
  }
  if language == "python" {
    let program = if is_windows() {
      which_first(["python.exe", "py.exe", "python"])
    } else {
      which_first(["python3", "python"])
    }
    if program == "" {
      raise fail(
        "No python runtime on PATH. Fix: install it or pick another language.",
      )
    }
    let temp = @exec.write_temp("py", code)
    if temp == "" {
      raise fail("cannot create a temporary script file")
    }
    return { program, args: [temp], temp_path: temp, env, }
  }
  if shell_languages.contains(language) {
    if is_windows() && (language == "bash" || language == "sh") {
      let bash = @exec.git_bash()
      if bash == "" {
        raise fail(
          "shell requires Git Bash on Windows. Fix: install Git for Windows or use language \"powershell\".",
        )
      }
      return { program: bash, args: ["-c", code], temp_path: "", env, }
    }
    let (program, args) = shell_invocation(language, code)
    return { program, args, temp_path: "", env, }
  }
  let candidates = if is_windows() {
    [language, language + ".exe"]
  } else {
    [language]
  }
  let program = which_first(candidates)
  if program == "" {
    raise fail(
      "Invalid argument language \"" +
      language +
      "\". Fix: pass shell, powershell, javascript, typescript, python, or the name of a program on PATH.",
    )
  }
  let temp = @exec.write_temp("", code)
  if temp == "" {
    raise fail("cannot create a temporary script file")
  }
  { program, args: [temp], temp_path: temp, env, }
}

///|
fn parse_timeout(map : Map[String, Json]) -> Int64 raise ToolError {
  match map.get("timeoutMs") {
    None | Some(Json::Null) => @exec.EXEC_TIMEOUT_MS
    Some(Json::Number(n, ..)) => {
      if n <= 0.0 {
        raise fail("argument 'timeoutMs' must be a positive integer")
      }
      if n >= @exec.EXEC_TIMEOUT_MS.to_double() {
        return @exec.EXEC_TIMEOUT_MS
      }
      let value = n.to_int64()
      if n != value.to_double() {
        raise fail("argument 'timeoutMs' must be an integer")
      }
      value
    }
    Some(_) => raise fail("argument 'timeoutMs' must be a number")
  }
}

///|
fn source_label_for(code : String) -> String {
  let mut first = code
  for line in code.split("\n") {
    first = line.to_owned()
    break
  }
  let label = "ctx_execute:" + first
  if label.length() > 80 {
    label[:80].to_string()
  } else {
    label
  }
}

///|
fn exec_search_footer(intent : String, label : String) -> String {
  let query = if byte_len(intent) > 160L { "..." } else { intent }
  "ctx_search({queries:[\"" +
  json_escape(query) +
  "\"], source:\"" +
  json_escape(label) +
  "\"})"
}

///|
fn ctx_execute(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  cwd : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, [
    "language", "code", "file", "intent", "timeoutMs", "background", "summary",
  ])
  let language = arg_string(map, "language")
  let code = arg_string(map, "code")
  reject_nul(code, "code")
  let file = get_string(map, "file")
  let intent = match get_string(map, "intent") {
    Some(s) => s
    None => ""
  }
  let timeout_ms = parse_timeout(map)
  let background = arg_bool(map, "background")
  let summary = arg_bool(map, "summary")
  let plan = plan_exec(language, code)
  let event_label = source_label_for(code)
  let mut event_path = ""
  match file {
    Some(f) => {
      reject_nul(f, "file")
      let abs = if (f.length() >= 2 && f.get(1) == Some(':')) ||
        f.has_prefix("/") ||
        f.has_prefix("\\") {
        f
      } else {
        cwd + "/" + f
      }
      plan.env.push(("CTX_FILE", abs))
      event_path = abs
    }
    None => ()
  }
  let result = @exec.run_raw(
    plan.program,
    plan.args,
    cwd,
    plan.env,
    @exec.exec_env_unset,
    timeout_ms,
    background,
    if background {
      plan.temp_path
    } else {
      ""
    },
  )
  if plan.temp_path != "" && !background {
    @exec.remove_file(plan.temp_path)
  }
  if result.background {
    let text = "started in background, pid " + result.pid.to_string()
    journal_exec(
      store,
      session_id,
      worktree,
      agent,
      "ctx_execute",
      event_label,
      event_path,
      false,
      None,
      0L,
      text,
    )
    return { text, is_error: false }
  }
  if result.status == 1 {
    let text = "Timed out after " +
      timeout_ms.to_string() +
      " ms. Fix: pass background: true."
    journal_exec(
      store,
      session_id,
      worktree,
      agent,
      "ctx_execute",
      event_label,
      event_path,
      true,
      None,
      0L,
      text,
    )
    return {
      text,
      is_error: true,
    }
  }
  if result.status == 2 {
    let message = if result.error == "" {
      "execution failed"
    } else {
      result.error
    }
    journal_exec(
      store,
      session_id,
      worktree,
      agent,
      "ctx_execute",
      event_label,
      event_path,
      true,
      None,
      0L,
      message,
    )
    return { text: message, is_error: true, }
  }
  let mut output = result.output
  if result.truncated {
    output += "\n[context-mode: output exceeded " +
      @exec.EXEC_CAPTURE_CAP.to_string() +
      " bytes and was cut]"
  }
  let exit_error = result.exit_code != 0
  let is_error = exit_error || result.truncated
  let header = "exit " +
    result.exit_code.to_string() +
    " · " +
    byte_len(output).to_string() +
    " B"
  let summary_block = if summary {
    "```" + language + "\n" + head_bytes(code, 2048L) + "\n```\n"
  } else {
    ""
  }
  let direct = (if result.exit_code == 0 && !summary && output != "" {
      ""
    } else {
      header + "\n"
    }) +
    summary_block +
    output
  let full_for_size = header + "\n" + summary_block + output
  let fits = byte_len(full_for_size) <= @exec.EXEC_OUTPUT_CAP
  let full_bytes = byte_len(output)
  let result_exit = result.exit_code.to_int64()
  if intent == "" && fits {
    let text = cap_text(direct, @exec.EXEC_OUTPUT_CAP)
    journal_exec(
      store,
      session_id,
      worktree,
      agent,
      "ctx_execute",
      event_label,
      event_path,
      is_error,
      Some(result_exit),
      full_bytes,
      text,
    )
    return { text, is_error }
  }
  let label = event_label
  let indexed : @index.IndexResult? = Some(
    @index.index_text(store, session_id, worktree, agent, label, output),
  ) catch {
    @index.IndexError(_) => None
  }
  match indexed {
    None => {
      let note = "\n[context-mode: failed to index the full output; showing a bounded preview]"
      let text = cap_text(direct + note, @exec.EXEC_OUTPUT_CAP)
      journal_exec(
        store,
        session_id,
        worktree,
        agent,
        "ctx_execute",
        event_label,
        event_path,
        true,
        Some(result_exit),
        full_bytes,
        text,
      )
      return {
        text,
        is_error: true,
      }
    }
    Some(index_result) => {
      let footer = exec_search_footer(intent, label)
      let base = header + "\n" + summary_block
      let budget = @exec.EXEC_OUTPUT_CAP -
        byte_len(base) -
        byte_len(footer) -
        2L
      let mut body = ""
      if budget >= 128L {
        if intent != "" {
          let lines : Array[@index.LineHit] = @index.select_lines(
            store,
            session_id,
            index_result.source_id,
            intent,
            16,
          ) catch {
            @index.IndexError(_) => []
          }
          let bodies : Array[String] = []
          for line in lines {
            bodies.push(line.body)
          }
          body = @index.pack_lines(bodies, budget)
          if body == "" {
            body = tail_bytes(output, budget)
          }
        } else {
          body = tail_bytes(output, budget)
        }
      }
      let text = base + body + (if body != "" { "\n" } else { "" }) + footer
      let final_text = cap_text(text, @exec.EXEC_OUTPUT_CAP)
      journal_exec(
        store,
        session_id,
        worktree,
        agent,
        "ctx_execute",
        event_label,
        event_path,
        is_error,
        Some(result_exit),
        full_bytes,
        final_text,
      )
      { text: final_text, is_error }
    }
  }
}

///|
fn lowercase_terms(query : String) -> Array[String] {
  let terms : Array[String] = []
  for raw in query.to_lower().split(" ") {
    let term = raw.trim().to_owned()
    if term != "" {
      terms.push(term)
    }
  }
  terms
}

///|
fn local_select_lines(
  text : String,
  query : String,
  limit : Int32,
) -> Array[String] {
  let terms = lowercase_terms(query)
  let out : Array[String] = []
  if terms.length() == 0 {
    return out
  }
  let lines = text.split("\n")
  for line in lines {
    if out.length() >= limit {
      break
    }
    let lower = line.to_lower()
    let mut hit = false
    for term in terms {
      if lower.contains(term) {
        hit = true
      }
    }
    if hit {
      out.push(line.to_owned())
    }
  }
  out
}

///|
fn batch_transcript(
  commands : Array[String],
  outputs : Array[String],
) -> String {
  let parts : Array[String] = []
  let mut i = 0
  while i < commands.length() {
    let out = outputs[i]
    let sep = if out == "" || out.has_suffix("\n") { "" } else { "\n" }
    parts.push("$ " + commands[i] + "\n" + out + sep)
    i += 1
  }
  parts.join("")
}

///|
fn batch_sections_local(
  text : String,
  queries : Array[String],
) -> (String, Bool) {
  let parts : Array[String] = []
  let mut any_hit = false
  for query in queries {
    let lines = local_select_lines(text, query, 8)
    if lines.length() > 0 {
      any_hit = true
      parts.push("## " + query + "\n" + lines.join("\n"))
    } else {
      parts.push("## " + query + "\nNo hits.")
    }
  }
  (parts.join("\n"), any_hit)
}

///|
fn batch_footer(queries : Array[String], label : String) -> String {
  let parts : Array[String] = []
  let mut i = 0
  while i < queries.length() && i < 4 {
    let q = if byte_len(queries[i]) > 60L {
      head_bytes(queries[i], 60L)
    } else {
      queries[i]
    }
    parts.push("\"" + json_escape(q) + "\"")
    i += 1
  }
  "more: ctx_search({queries:[" +
  parts.join(",") +
  "], source:\"" +
  json_escape(label) +
  "\"})"
}

///|
fn ctx_batch(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  cwd : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["commands", "queries"])
  let commands = get_string_array(map, "commands")
  let queries = get_string_array(map, "queries")
  if commands.length() == 0 {
    raise fail("commands must not be empty")
  }
  if queries.length() == 0 {
    raise fail("queries must not be empty")
  }
  for c in commands {
    if c.trim() == "" {
      raise fail("commands must not contain empty strings")
    }
    reject_nul(c, "commands")
  }
  for q in queries {
    if q.trim() == "" {
      raise fail("queries must not contain empty strings")
    }
  }
  let outputs : Array[String] = []
  let codes : Array[Int32] = []
  let mut first_fail_index = -1
  let mut first_fail_code : Int32 = 0
  let mut i = 0
  while i < commands.length() {
    let (program, plan_args) = shell_invocation("shell", commands[i])
    let result = @exec.run_raw(
      program,
      plan_args,
      cwd,
      [("NO_COLOR", "1"), ("FORCE_COLOR", "0"), ("PYTHONUTF8", "1")],
      @exec.exec_env_unset,
      @exec.EXEC_TIMEOUT_MS,
      false,
      "",
    )
    let mut code : Int32 = result.exit_code
    let mut out = result.output
    if result.status == 1 {
      code = -1
      out = "[command " +
        (i + 1).to_string() +
        " timed out after " +
        @exec.EXEC_TIMEOUT_MS.to_string() +
        " ms]"
    } else if result.status == 2 {
      code = -1
      out = if result.error == "" {
        "[command failed to start]"
      } else {
        result.error
      }
    }
    if code != 0 && first_fail_index < 0 {
      first_fail_index = i
      first_fail_code = code
    }
    outputs.push(out)
    codes.push(code)
    i += 1
  }
  let combined = outputs.join("")
  let transcript = batch_transcript(commands, outputs)
  let failure_header = if first_fail_index >= 0 {
    "exit " +
    first_fail_code.to_string() +
    " (command " +
    (first_fail_index + 1).to_string() +
    ")\n"
  } else {
    ""
  }
  let sandbox_bytes = byte_len(combined)
  let event_exit : Int64? = if first_fail_index >= 0 {
    if first_fail_code >= 0 {
      Some(first_fail_code.to_int64())
    } else {
      None
    }
  } else {
    Some(0L)
  }
  let event_key = batch_event_key(commands)
  if byte_len(combined) <= @exec.EXEC_OUTPUT_CAP {
    let (sections, any_hit) = batch_sections_local(combined, queries)
    let mut text = failure_header + sections
    if first_fail_index >= 0 || !any_hit {
      if transcript != "" {
        if text != "" {
          text += "\n"
        }
        text += transcript
      }
    }
    if text == "" {
      text = "No output from commands."
    }
    let final_text = cap_text(text, @exec.EXEC_OUTPUT_CAP)
    journal_exec(
      store,
      session_id,
      worktree,
      agent,
      "ctx_batch",
      event_key,
      "",
      false,
      event_exit,
      sandbox_bytes,
      final_text,
    )
    return { text: final_text, is_error: false, }
  }
  let label = "ctx_batch:" + @env.now().to_string()
  let indexed : @index.IndexResult? = Some(
    @index.index_text(store, session_id, worktree, agent, label, combined),
  ) catch {
    @index.IndexError(_) => None
  }
  match indexed {
    None => {
      let (sections, _) = batch_sections_local(combined, queries)
      let note = "\n[context-mode: failed to index the full batch output; showing matched sections]"
      let text = failure_header + sections + note
      let final_text = cap_text(text, @exec.EXEC_OUTPUT_CAP)
      journal_exec(
        store,
        session_id,
        worktree,
        agent,
        "ctx_batch",
        event_key,
        "",
        true,
        event_exit,
        sandbox_bytes,
        final_text,
      )
      { text: final_text, is_error: true, }
    }
    Some(index_result) => {
      let footer = batch_footer(queries, label)
      let per_query_budget = {
        let available = @exec.EXEC_OUTPUT_CAP -
          byte_len(failure_header) -
          byte_len(footer) -
          64L
        let each = available / queries.length().to_int64()
        if each < 256L {
          256L
        } else {
          each
        }
      }
      let parts : Array[String] = []
      for query in queries {
        let lines : Array[@index.LineHit] = @index.select_lines(
          store,
          session_id,
          index_result.source_id,
          query,
          12,
        ) catch {
          @index.IndexError(_) => []
        }
        let bodies : Array[String] = []
        for line in lines {
          bodies.push(line.body)
        }
        let packed = @index.pack_lines(bodies, per_query_budget)
        if packed == "" {
          parts.push("## " + query + "\nNo hits.")
        } else {
          parts.push("## " + query + "\n" + packed)
        }
      }
      let text = failure_header + parts.join("\n") + "\n" + footer
      let final_text = cap_text(text, @exec.EXEC_OUTPUT_CAP)
      journal_exec(
        store,
        session_id,
        worktree,
        agent,
        "ctx_batch",
        event_key,
        "",
        false,
        event_exit,
        sandbox_bytes,
        final_text,
      )
      { text: final_text, is_error: false, }
    }
  }
}
