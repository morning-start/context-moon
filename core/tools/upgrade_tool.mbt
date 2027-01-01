///|
async fn upgrade_tool_cli() -> String noraise {
  match @env.get_env_var("CONTEXT_MOON_BIN") {
    Some(value) if value != "" => return value
    _ => ()
  }
  match @env.get_env_var("CONTEXT_MODE_BIN") {
    Some(value) if value != "" => return value
    _ => ()
  }
  let direct = @exec.which("context-moon")
  if direct != "" {
    return direct
  }
  let compat = @exec.which("context-mode")
  if compat != "" {
    return compat
  }
  ""
}

///|
fn upgrade_dsh_profile() -> String? {
  match @env.get_env_var("CONTEXT_MOON_DSH_PROFILE") {
    Some(value) if value != "" => return Some(value)
    _ => ()
  }
  match @env.get_env_var("DSH_PROFILE") {
    Some(value) if value != "" => return Some(value)
    _ => None
  }
}

///|
fn upgrade_string_field(root : Map[String, Json], key : String) -> String {
  match root.get(key) {
    Some(Json::String(value)) => value
    _ => ""
  }
}

///|
fn upgrade_steps_field(root : Map[String, Json]) -> Array[String] {
  let out : Array[String] = []
  match root.get("steps") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(value) => out.push(value)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn upgrade_tool_cell(value : String) -> String {
  value.replace_all(old="|", new="\\|").replace_all(old="\n", new=" ")
}

///|
fn upgrade_tool_table(rows : Array[(String, String, String)]) -> String {
  let lines : Array[String] = ["| Area | Before | After |", "|---|---|---|"]
  for row in rows {
    lines.push(
      "| " +
      upgrade_tool_cell(row.0) +
      " | " +
      upgrade_tool_cell(row.1) +
      " | " +
      upgrade_tool_cell(row.2) +
      " |",
    )
  }
  lines.join("\n")
}

///|
fn upgrade_tool_json(raw : String) -> Map[String, Json] raise ToolError {
  let text = raw.trim()
  let parsed = @json.parse(text) catch {
    _ => raise fail("context-moon upgrade returned invalid JSON")
  }
  match parsed {
    Json::Object(map) => map
    _ => raise fail("context-moon upgrade returned an unexpected JSON shape")
  }
}

///|
fn upgrade_tool_agent_result(
  root : Map[String, Json],
  agent : String,
) -> Map[String, Json]? {
  match root.get("agents") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(fields) if upgrade_string_field(fields, "id") == agent =>
            return Some(fields)
          _ => ()
        }
      }
    _ => ()
  }
  None
}

///|
async fn ctx_upgrade(
  store : @store.Store,
  worktree : String,
  agent : String,
  args : Json,
) -> ToolOutcome raise ToolError {
  let map = as_object(args)
  check_keys(map, ["mode", "confirmDelete"])
  let mode = match get_string(map, "mode") {
    Some(value) => value
    None => "upgrade"
  }
  if mode != "upgrade" && mode != "uninstall" {
    raise fail("'mode' must be \"upgrade\" or \"uninstall\"")
  }
  let confirm_delete = match map.get("confirmDelete") {
    None | Some(Json::Null) => false
    Some(Json::True) => true
    Some(Json::False) => false
    Some(_) => raise fail("'confirmDelete' must be a boolean")
  }
  let cli = upgrade_tool_cli()
  if cli == "" {
    raise fail(
      "context-moon binary not found; set CONTEXT_MOON_BIN or put context-moon on PATH",
    )
  }
  let argv : Array[String] = if mode == "upgrade" {
    ["upgrade", "--yes", "--json", "--agents", agent]
  } else {
    ["setup", "--remove", "--yes", "--json", "--agents", agent]
  }
  if agent == "dsh" {
    let profile = match upgrade_dsh_profile() {
      Some(value) => value
      None =>
        raise fail(
          "DSH profile is unknown; set CONTEXT_MOON_DSH_PROFILE or run context-moon upgrade --agents dsh --profile <name>",
        )
    }
    argv.push("--profile")
    argv.push(profile)
  }
  let result = @exec.run_raw(
    cli,
    argv,
    worktree,
    [],
    @exec.exec_env_unset,
    120000L,
    false,
    "",
  )
  if result.status == 1 {
    raise fail("context-moon " + argv.join(" ") + " timed out")
  }
  if result.status == 2 {
    raise fail("failed to start context-moon: " + result.error)
  }
  if result.exit_code != 0 {
    raise fail(
      "context-moon " +
      argv.join(" ") +
      " failed: " +
      result.output.trim().to_owned(),
    )
  }
  let root = upgrade_tool_json(result.output)
  let rows : Array[(String, String, String)] = []
  let ok = match root.get("ok") {
    Some(Json::True) => true
    _ => false
  }
  if !ok {
    let failure = match root.get("error") {
      Some(Json::String(value)) => value
      _ => "upgrade failed"
    }
    raise fail(failure)
  }
  if mode == "upgrade" {
    let outcome = upgrade_string_field(root, "outcome")
    let mut steps : Array[String] = []
    let agent_root = upgrade_tool_agent_result(root, agent)
    let agent_outcome = match agent_root {
      Some(fields) => upgrade_string_field(fields, "outcome")
      None => outcome
    }
    match agent_root {
      Some(fields) => steps = upgrade_steps_field(fields)
      None => steps = upgrade_steps_field(root)
    }
    rows.push(("host update", agent, agent_outcome))
    if steps.length() == 0 {
      rows.push(("steps", "", "none"))
    } else {
      for step in steps {
        rows.push(("step", "", step))
      }
    }
  } else {
    let outcome = upgrade_string_field(root, "outcome")
    rows.push(("host config", agent, outcome))
    for step in upgrade_steps_field(root) {
      rows.push(("step", "", step))
    }
    if confirm_delete {
      let purged = @admin.purge(store, None, None, true) catch {
        @admin.AdminError(m) => raise fail(m)
      }
      rows.push(("user data", worktree, purged))
    } else {
      rows.push(
        ("user data", worktree, "user data kept (confirmDelete not set)"),
      )
    }
  }
  { text: upgrade_tool_table(rows) + "\n\nrestart needed", is_error: false, }
}
