///|
#borrow(path)
extern "c" fn cm_tools_read_file_raw(path : Bytes) -> Bytes = "cm_tools_read_file"

///|
pub(all) suberror ToolError {
  ToolError(String)
}

///|
pub struct ToolOutcome {
  text : String
  is_error : Bool
}

///|
fn fail(message : String) -> ToolError {
  ToolError(message)
}

///|
fn get_string(map : Map[String, Json], key : String) -> String? raise ToolError {
  match map.get(key) {
    None => None
    Some(Json::String(value)) => Some(value)
    Some(Json::Null) => None
    Some(_) => raise fail("argument '" + key + "' must be a string")
  }
}

///|
fn get_string_array(
  map : Map[String, Json],
  key : String,
) -> Array[String] raise ToolError {
  match map.get(key) {
    None => raise fail("missing argument '" + key + "'")
    Some(Json::Array(items)) => {
      let out : Array[String] = []
      for item in items {
        match item {
          Json::String(s) => out.push(s)
          _ => raise fail("argument '" + key + "' must contain strings")
        }
      }
      out
    }
    Some(_) => raise fail("argument '" + key + "' must be an array of strings")
  }
}

///|
fn as_object(args : Json) -> Map[String, Json] raise ToolError {
  match args {
    Json::Object(map) => map
    _ => raise fail("arguments must be a JSON object")
  }
}

///|
fn check_keys(
  map : Map[String, Json],
  allowed : Array[String],
) -> Unit raise ToolError {
  for key in map.keys() {
    if !allowed.contains(key) {
      raise fail("unknown argument '" + key + "'")
    }
  }
}

///|
fn tool_obj(
  name : String,
  description : String,
  props : Array[(String, Json)],
  required : Array[String],
) -> Json {
  let req : Array[Json] = []
  for r in required {
    req.push(Json::string(r))
  }
  let schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object(Map::from_array(props))),
      ("required", Json::array(req)),
    ]),
  )
  Json::object(
    Map::from_array([
      ("name", Json::string(name)),
      ("description", Json::string(description)),
      ("inputSchema", schema),
    ]),
  )
}

///|
fn prop(name : String, typ : String, description : String) -> (String, Json) {
  (
    name,
    Json::object(
      Map::from_array([
        ("type", Json::string(typ)),
        ("description", Json::string(description)),
      ]),
    ),
  )
}

///|
pub fn list_tools() -> Array[Json] {
  [
    tool_obj(
      "ctx_execute",
      "Run a short program or shell command in the project directory and return its bounded output. When output may be large, set 'intent' so matching lines come back and the full output stays searchable with ctx_search.",
      [
        prop(
          "language", "string", "shell, powershell, javascript, typescript, python, or a program on PATH",
        ),
        prop("code", "string", "code or script to run"),
        prop(
          "file", "string", "optional local file path exposed to the code as CTX_FILE",
        ),
        prop(
          "intent", "string", "what you need from the output; enables indexed, intent-matched output",
        ),
        prop(
          "timeoutMs", "number", "timeout in milliseconds (default and maximum 600000)",
        ),
        prop(
          "background", "boolean", "start the program in the background and return its pid",
        ),
        prop(
          "summary", "boolean", "include the exit status and an echo of the code",
        ),
      ],
      ["language", "code"],
    ),
    tool_obj(
      "ctx_batch",
      "Run several shell commands, index their combined output, and answer several search queries over it in one call.",
      [
        prop("commands", "array", "shell commands to run in order"),
        prop("queries", "array", "queries to answer over the combined output"),
      ],
      ["commands", "queries"],
    ),
    tool_obj(
      "ctx_index",
      "Index text, a file path, or a named source into the shared Context Mode database so it can be searched later.",
      [
        prop("content", "string", "text content to index"),
        prop("path", "string", "local file path to index"),
        prop("url", "string", "URL to fetch and index (not supported yet)"),
        prop("source", "string", "optional source label"),
      ],
      [],
    ),
    tool_obj(
      "ctx_search",
      "Search indexed content in the current session, worktree, or project scope.",
      [
        prop("queries", "array", "list of query strings"),
        prop(
          "scope", "string", "session | worktree | project (default worktree)",
        ),
        prop("source", "string", "only search one source label"),
        prop(
          "offset", "number", "skip this many hits (relevance) or lines (source)",
        ),
        prop("sort", "string", "relevance (default) | timeline (oldest first)"),
        prop(
          "after", "number", "millisecond timestamp cursor for sort=timeline",
        ),
      ],
      ["queries"],
    ),
    tool_obj(
      "ctx_resume",
      "Return a compact summary of the current session, or the full event at a given seq.",
      [prop("seq", "number", "optional event seq to read in full")],
      [],
    ),
    tool_obj(
      "ctx_stats",
      "Report bytes kept out of the context window and row counts for this session and project.",
      [],
      [],
    ),
    tool_obj(
      "ctx_doctor",
      "Read-only diagnostics for the shared database (schema, integrity, FTS5, tables).",
      [],
      [],
    ),
    tool_obj(
      "ctx_upgrade",
      "Upgrade or uninstall this project's host installation. mode defaults to upgrade; confirmDelete also removes project data when uninstalling.",
      [
        (
          "mode",
          Json::object(
            Map::from_array([
              ("type", Json::string("string")),
              (
                "enum",
                Json::array([Json::string("upgrade"), Json::string("uninstall")]),
              ),
              ("description", Json::string("upgrade (default) or uninstall")),
            ]),
          ),
        ),
        prop(
          "confirmDelete", "boolean", "with mode uninstall, also delete stored project data",
        ),
      ],
      [],
    ),
    tool_obj(
      "ctx_purge",
      "Delete stored data for the current session, a source label, or the whole project.",
      [
        prop("session", "boolean", "true to purge the current session"),
        prop("source", "string", "source label to purge"),
        prop("project", "boolean", "true to purge the whole project"),
      ],
      [],
    ),
  ]
}

///|
fn read_file(path : String) -> String raise ToolError {
  let bytes = cm_tools_read_file_raw(@utf8.encode(path))
  if bytes.length() == 0 {
    raise fail("cannot read file or file is empty: " + path)
  }
  @utf8.decode_lossy(bytes)
}

///|
fn parse_uint_arg(
  map : Map[String, Json],
  name : String,
) -> Int64? raise ToolError {
  match map.get(name) {
    None | Some(Json::Null) => None
    Some(Json::Number(n, ..)) => {
      if n < 0.0 {
        raise fail("argument '" + name + "' must be a non-negative integer")
      }
      if n > 9007199254740991.0 {
        raise fail("argument '" + name + "' is too large")
      }
      let value = n.to_int64()
      if value.to_double() != n {
        raise fail("argument '" + name + "' must be an integer")
      }
      Some(value)
    }
    Some(_) => raise fail("argument '" + name + "' must be a number")
  }
}

///|
fn timeline_preview(body : String, max_bytes : Int64) -> String {
  let mut first = body
  for line in body.split("\n") {
    first = line.to_owned()
    break
  }
  if byte_len(first) > max_bytes {
    head_bytes(first, max_bytes)
  } else {
    first
  }
}

///|
fn ctx_index(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["content", "path", "url", "source"])
  let content = get_string(map, "content")
  let path = get_string(map, "path")
  let url = get_string(map, "url")
  let source = get_string(map, "source")
  match url {
    Some(_) =>
      raise fail(
        "ctx_index 'url' is not supported yet; use 'path' or 'content'",
      )
    None => ()
  }
  let (text, default_label) = match (content, path) {
    (Some(c), _) =>
      (c, "ctx_index:" + session_id + ":" + @env.now().to_string())
    (None, Some(p)) => (read_file(p), p)
    (None, None) => raise fail("ctx_index requires 'content' or 'path'")
  }
  let label = match source {
    Some(s) => s
    None => default_label
  }
  let result = @index.index_text(
    store, session_id, worktree, agent, label, text,
  ) catch {
    @index.IndexError(msg) => raise fail(msg)
  }
  {
    text: "Indexed \"" +
    label +
    "\": " +
    result.chunk_count.to_string() +
    " chunks (" +
    result.bytes_total.to_string() +
    " bytes).",
    is_error: false,
  }
}

///|
fn ctx_search(
  store : @store.Store,
  session_id : String,
  worktree : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["queries", "scope", "source", "offset", "sort", "after"])
  let queries = get_string_array(map, "queries")
  if queries.length() == 0 {
    raise fail("queries must not be empty")
  }
  let scope = match get_string(map, "scope") {
    Some(s) => s
    None => "worktree"
  }
  if scope != "session" && scope != "worktree" && scope != "project" {
    raise fail("scope must be session, worktree, or project")
  }
  let source = get_string(map, "source")
  let offset = match parse_uint_arg(map, "offset") {
    Some(v) => v
    None => 0L
  }
  if offset > 1000000L {
    raise fail("argument 'offset' is too large")
  }
  let after_opt = parse_uint_arg(map, "after")
  let sort = match get_string(map, "sort") {
    Some(s) => s
    None => "relevance"
  }
  if sort != "relevance" && sort != "timeline" {
    raise fail("sort must be relevance or timeline")
  }
  for q in queries {
    if q.trim() == "" && (source is None || source == Some("")) {
      raise fail("empty queries require a non-empty 'source' label")
    }
  }
  if sort == "timeline" {
    if offset != 0L {
      raise fail("drop offset; page a timeline with 'after'")
    }
    let after = match after_opt {
      Some(v) => v
      None => 0L
    }
    let rows = @index.timeline(store, session_id, worktree, scope, after, 100) catch {
      @index.IndexError(msg) => raise fail(msg)
    }
    if rows.length() == 0 {
      let suffix = if after > 0L { " after " + after.to_string() } else { "" }
      return {
        text: "No hits in scope " + scope + " for timeline" + suffix,
        is_error: false,
      }
    }
    let mut out = "Timeline in scope " + scope + ":\n"
    for row in rows {
      if row.kind == "source" {
        out += "[" + row.ts.to_string() + "] source " + row.label + "\n"
      } else {
        out += "[" +
          row.ts.to_string() +
          "] " +
          row.kind +
          " #" +
          row.seq.to_string() +
          (if row.label != "" { " " + row.label } else { "" }) +
          (if row.body != "" {
            " " + timeline_preview(row.body, 240L)
          } else {
            ""
          }) +
          "\n"
      }
    }
    return { text: out, is_error: false, }
  }
  match after_opt {
    Some(_) => raise fail("'after' requires sort=timeline")
    None => ()
  }
  let seen : Array[Int64] = []
  let lines : Array[String] = []
  for q in queries {
    let trimmed = q.trim()
    let mut handled = false
    match source {
      Some(label) if label != "" => {
        if trimmed == "" {
          let source_hits = @index.source_lines(
            store, session_id, worktree, scope, label, 8, offset,
          ) catch {
            @index.IndexError(msg) => raise fail(msg)
          }
          for hit in source_hits {
            lines.push(
              "[" + label + "] line=" + hit.ord.to_string() + ": " + hit.body,
            )
          }
        } else {
          let hits = @index.search_source(
            store, q, session_id, worktree, scope, label, 5, offset,
          ) catch {
            @index.IndexError(msg) => raise fail(msg)
          }
          for hit in hits {
            if !seen.contains(hit.rowid) {
              seen.push(hit.rowid)
              let label_text = if hit.label == "" {
                "source " + hit.source_id.to_string()
              } else {
                hit.label
              }
              lines.push(
                "[" +
                label_text +
                "] session=" +
                hit.session_id +
                " line=" +
                hit.ord.to_string() +
                ": " +
                hit.snippet,
              )
            }
          }
        }
        handled = true
      }
      _ => ()
    }
    if !handled {
      let hits = @index.search(store, q, session_id, worktree, scope, 5, offset) catch {
        @index.IndexError(msg) => raise fail(msg)
      }
      for hit in hits {
        if !seen.contains(hit.rowid) {
          seen.push(hit.rowid)
          let label = if hit.label == "" {
            "source " + hit.source_id.to_string()
          } else {
            hit.label
          }
          lines.push(
            "[" +
            label +
            "] session=" +
            hit.session_id +
            " line=" +
            hit.ord.to_string() +
            ": " +
            hit.snippet,
          )
        }
      }
    }
  }
  if lines.length() == 0 {
    if offset > 0L {
      return {
        text: "No more hits past offset " +
        offset.to_string() +
        " in scope " +
        scope +
        " for: " +
        queries.join(", "),
        is_error: false,
      }
    }
    return {
      text: "No matches in scope " + scope + " for: " + queries.join(", "),
      is_error: false,
    }
  }
  let mut out = "Matches in scope " + scope + ":\n"
  let mut i = 1
  for line in lines {
    out += i.to_string() + ". " + line + "\n"
    i += 1
  }
  { text: out, is_error: false, }
}

///|
fn step(stmt : @store.Stmt) -> Bool raise ToolError {
  stmt.step() catch {
    @store.StoreError(msg) => raise fail(msg)
  }
}

///|
fn ctx_resume(
  store : @store.Store,
  session_id : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["seq"])
  let seq : Int64? = match map.get("seq") {
    None => None
    Some(Json::Null) => None
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    Some(_) => raise fail("'seq' must be a number")
  }
  match seq {
    Some(s) => {
      let stmt = store.prepare(
        "SELECT body FROM events WHERE seq = ? AND session_id = ?",
      ) catch {
        @store.StoreError(msg) => raise fail(msg)
      }
      stmt.bind_int(1, s) catch {
        @store.StoreError(msg) => raise fail(msg)
      }
      stmt.bind_text(2, session_id) catch {
        @store.StoreError(msg) => raise fail(msg)
      }
      let ok = stmt.step() catch { @store.StoreError(msg) => raise fail(msg) }
      let body = if ok { stmt.column_text(0) } else { "" }
      stmt.finalize()
      if !ok {
        raise fail("no event with seq " + s.to_string() + " in this session")
      }
      { text: body, is_error: false, }
    }
    None => {
      let stmt = store.prepare(
        "SELECT seq, kind, body FROM events WHERE session_id = ? ORDER BY seq DESC LIMIT 5",
      ) catch {
        @store.StoreError(msg) => raise fail(msg)
      }
      stmt.bind_text(1, session_id) catch {
        @store.StoreError(msg) => raise fail(msg)
      }
      let lines : Array[String] = []
      while step(stmt) {
        let body = stmt.column_text(2)
        let short = if body.length() > 400 {
          body.substring(end=400) + "..."
        } else {
          body
        }
        lines.push(
          "#" +
          stmt.column_int(0).to_string() +
          " " +
          stmt.column_text(1) +
          ": " +
          short,
        )
      }
      stmt.finalize()
      let out = if lines.length() == 0 {
        "No events for this session."
      } else {
        "Recent events:\n" + lines.join("\n")
      }
      { text: out, is_error: false, }
    }
  }
}

///|
fn ctx_stats(
  store : @store.Store,
  session_id : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, [])
  let out = @admin.stats(store, session_id) catch {
    @admin.AdminError(m) => raise fail(m)
  }
  { text: out, is_error: false, }
}

///|
fn ctx_purge(
  store : @store.Store,
  session_id : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["session", "source", "project"])
  let target_session : String? = match map.get("session") {
    None => None
    Some(Json::Null) => None
    Some(Json::True) => Some(session_id)
    Some(Json::String(s)) =>
      if s == session_id {
        Some(s)
      } else {
        raise fail("session purge is limited to the current session")
      }
    Some(_) => raise fail("'session' must be true or the current session id")
  }
  let source = get_string(map, "source")
  let project = match map.get("project") {
    Some(Json::True) => true
    _ => false
  }
  let count = (if target_session is Some(_) { 1 } else { 0 }) +
    (if source is Some(_) { 1 } else { 0 }) +
    (if project { 1 } else { 0 })
  if count != 1 {
    raise fail("ctx_purge requires exactly one of session, source, or project")
  }
  let out = @admin.purge(store, target_session, source, project) catch {
    @admin.AdminError(m) => raise fail(m)
  }
  { text: out, is_error: false, }
}

///|
fn ctx_doctor(store : @store.Store, args : Json) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, [])
  let out = @admin.doctor(store) catch { @admin.AdminError(m) => raise fail(m) }
  { text: out, is_error: false, }
}

///|
pub fn call_at(
  store : @store.Store,
  session_id : String,
  worktree : String,
  cwd : String,
  agent : String,
  name : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  match name {
    "ctx_execute" => ctx_execute(store, session_id, worktree, agent, cwd, args)
    "ctx_batch" => ctx_batch(store, session_id, worktree, agent, cwd, args)
    "ctx_index" => ctx_index(store, session_id, worktree, agent, args)
    "ctx_search" => ctx_search(store, session_id, worktree, args)
    "ctx_resume" => ctx_resume(store, session_id, args)
    "ctx_stats" => ctx_stats(store, session_id, args)
    "ctx_purge" => ctx_purge(store, session_id, args)
    "ctx_doctor" => ctx_doctor(store, args)
    "ctx_upgrade" => ctx_upgrade(store, worktree, agent, args)
    _ => raise fail("unknown tool: " + name)
  }
}

///|
pub fn call(
  store : @store.Store,
  session_id : String,
  worktree : String,
  agent : String,
  name : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  call_at(store, session_id, worktree, worktree, agent, name, args)
}
