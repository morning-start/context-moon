///|
priv struct SetupBackupFile {
  path : String
  existed : Bool
  data : Bytes
}

///|
fn setup_short(text : String) -> String {
  let msg = text.trim().to_owned()
  if msg.length() > 400 {
    msg.substring(start=0, end=400)
  } else {
    msg
  }
}

///|
fn setup_run_claude(
  claude : String,
  args : Array[String],
  config_dir : String,
  cwd : String,
) -> @exec.ExecResult {
  @exec.run_raw(
    claude,
    args,
    cwd,
    [("CLAUDE_CONFIG_DIR", config_dir)],
    @exec.exec_env_unset,
    120000L,
    false,
    "",
  )
}

///|
fn setup_claude_ok(
  claude : String,
  args : Array[String],
  config_dir : String,
  cwd : String,
) -> String raise SetupError {
  let result = setup_run_claude(claude, args, config_dir, cwd)
  if result.status == 1 {
    raise SetupError("claude command timed out: " + args.join(" "))
  }
  if result.status == 2 {
    raise SetupError("failed to start claude: " + result.error)
  }
  if result.exit_code != 0 {
    raise SetupError(
      "claude " + args.join(" ") + " failed: " + setup_short(result.output),
    )
  }
  result.output
}

///|
fn setup_parse_json(text : String, label : String) -> Json raise SetupError {
  @json.parse(text) catch {
    _ => raise SetupError(label + " returned invalid JSON")
  }
}

///|
fn setup_plugin_present(
  claude : String,
  config_dir : String,
  cwd : String,
) -> Bool raise SetupError {
  let out = setup_claude_ok(
    claude,
    ["plugin", "list", "--json"],
    config_dir,
    cwd,
  )
  let parsed = setup_parse_json(out, "claude plugin list")
  match parsed {
    Json::Array(items) => {
      for item in items {
        match item {
          Json::Object(fields) =>
            match fields.get("id") {
              Some(Json::String(id)) if id == "context-mode@context-mode" =>
                return true
              _ => ()
            }
          _ => ()
        }
      }
      false
    }
    _ =>
      raise SetupError("claude plugin list returned an unexpected JSON shape")
  }
}

///|
fn setup_marketplace_path(
  claude : String,
  config_dir : String,
  cwd : String,
) -> String? raise SetupError {
  let out = setup_claude_ok(
    claude,
    ["plugin", "marketplace", "list", "--json"],
    config_dir,
    cwd,
  )
  let parsed = setup_parse_json(out, "claude marketplace list")
  match parsed {
    Json::Array(items) => {
      for item in items {
        match item {
          Json::Object(fields) => {
            let name = match fields.get("name") {
              Some(Json::String(s)) => s
              _ => ""
            }
            if name == "context-mode" {
              let path = match fields.get("path") {
                Some(Json::String(p)) => p
                _ =>
                  match fields.get("installLocation") {
                    Some(Json::String(p)) => p
                    _ => ""
                  }
              }
              return Some(path)
            }
          }
          _ => ()
        }
      }
      None
    }
    _ =>
      raise SetupError(
        "claude marketplace list returned an unexpected JSON shape",
      )
  }
}

///|
fn setup_norm_path(path : String) -> String {
  path.replace_all(old="\\", new="/").to_lower()
}

///|
async fn setup_claude_backup(config_dir : String) -> Array[SetupBackupFile] {
  let paths : Array[String] = [
    config_dir + "/settings.json",
    config_dir + "/.claude.json",
    config_dir + "/settings.local.json",
    config_dir + "/plugins/installed_plugins.json",
    config_dir + "/plugins/known_marketplaces.json",
  ]
  let out : Array[SetupBackupFile] = []
  for path in paths {
    let existed = file_exists(path)
    let data = if existed { read_file_bytes(path) } else { @utf8.encode("") }
    out.push({ path, existed, data, })
  }
  out
}

///|
async fn setup_claude_restore(backup : Array[SetupBackupFile]) -> Bool {
  let mut ok = true
  for file in backup {
    if file.existed {
      if !write_file_bytes(file.path, file.data) {
        ok = false
      }
    } else if file_exists(file.path) {
      if !delete_file(file.path) {
        ok = false
      }
    }
  }
  ok
}

///|
fn setup_report_host(
  host : String,
  mode : String,
  outcome : String,
  ok : Bool,
  steps : Array[String],
  error : String,
  as_json : Bool,
) -> Unit {
  if as_json {
    let step_json : Array[Json] = []
    for step in steps {
      step_json.push(Json::string(step))
    }
    println(
      json_obj([
        ("command", Json::string("setup")),
        ("mode", Json::string(mode)),
        ("host", Json::string(host)),
        ("ok", Json::boolean(ok)),
        ("outcome", Json::string(outcome)),
        ("steps", Json::array(step_json)),
        ("error", Json::string(error)),
      ]).stringify(),
    )
  } else {
    if ok {
      println("setup " + mode + " (" + outcome + "): " + host)
    } else {
      eprintln("setup " + mode + " failed: " + error)
    }
    for step in steps {
      println("  " + step)
    }
  }
}

///|
fn setup_report(
  mode : String,
  outcome : String,
  ok : Bool,
  steps : Array[String],
  error : String,
  as_json : Bool,
) -> Unit {
  setup_report_host("claude-code", mode, outcome, ok, steps, error, as_json)
}

///|
async fn setup_claude_apply(as_json : Bool) -> Int32 {
  let claude = @exec.which("claude")
  let steps : Array[String] = []
  if claude == "" {
    setup_report(
      "repair", "failed", false, steps, "claude not found on PATH", as_json,
    )
    return 1
  }
  let config_dir = setup_claude_config_dir()
  let cwd = source_root()
  let marketplace_root = cwd
  if !file_exists(marketplace_root + "/.claude-plugin/marketplace.json") {
    setup_report(
      "repair", "failed", false, steps, "run setup from the repository root that contains .claude-plugin/marketplace.json",
      as_json,
    )
    return 1
  }
  let legacy_cleanup = migrate_claude_cleanup_plan(config_dir) catch {
    SetupError(m) => {
      setup_report("repair", "failed", false, steps, m, as_json)
      return 1
    }
  }
  if migrate_cleanup_total(legacy_cleanup) > 0 {
    setup_report(
      "repair",
      "legacy-entries",
      false,
      steps,
      "legacy context-mode hook/MCP entries found; run " +
      "context-moon migrate --agents claude-code --yes first",
      as_json,
    )
    return 1
  }
  let backup = setup_claude_backup(config_dir)
  let mut added_marketplace = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let market_path = setup_marketplace_path(claude, config_dir, cwd)
    match market_path {
      Some(path) if setup_norm_path(path) != setup_norm_path(marketplace_root) =>
        raise SetupError(
          "existing marketplace context-mode points to " +
          path +
          "; run context-moon migrate --agents claude-code --yes to replace it",
        )
      _ => ()
    }
    let plugin_present = setup_plugin_present(claude, config_dir, cwd)
    if plugin_present {
      outcome = "already-installed"
      ok = true
    } else {
      match market_path {
        None => {
          let _ = setup_claude_ok(
            claude,
            ["plugin", "marketplace", "add", marketplace_root, "--json"],
            config_dir,
            cwd,
          )
          added_marketplace = true
          steps.push("marketplace add: " + marketplace_root)
        }
        Some(_) => steps.push("marketplace already present")
      }
      let _ = setup_claude_ok(
        claude,
        ["plugin", "install", "context-mode@context-mode", "--json", "-y"],
        config_dir,
        cwd,
      )
      installed_plugin = true
      steps.push("plugin install: context-mode@context-mode")
      if !setup_plugin_present(claude, config_dir, cwd) {
        raise SetupError("installed plugin did not appear in plugin list")
      }
      outcome = "installed"
      ok = true
    }
  } catch {
    SetupError(m) => {
      error = m
      if installed_plugin {
        let result = setup_run_claude(
          claude,
          ["plugin", "uninstall", "context-mode@context-mode", "--json", "-y"],
          config_dir,
          cwd,
        )
        if result.status == 0 && result.exit_code == 0 {
          steps.push("rollback: plugin uninstall")
        } else {
          steps.push("rollback: plugin uninstall failed")
        }
      }
      if added_marketplace {
        let result = setup_run_claude(
          claude,
          ["plugin", "marketplace", "remove", "context-mode", "--json"],
          config_dir,
          cwd,
        )
        if result.status == 0 && result.exit_code == 0 {
          steps.push("rollback: marketplace remove")
        } else {
          steps.push("rollback: marketplace remove failed")
        }
      }
      if setup_claude_restore(backup) {
        steps.push("restore config files")
      } else {
        steps.push("restore config files failed")
      }
      outcome = "rolled-back"
    }
  }
  setup_report("repair", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
async fn setup_claude_remove(as_json : Bool) -> Int32 {
  let claude = @exec.which("claude")
  let steps : Array[String] = []
  if claude == "" {
    setup_report(
      "remove", "failed", false, steps, "claude not found on PATH", as_json,
    )
    return 1
  }
  let config_dir = setup_claude_config_dir()
  let cwd = source_root()
  let marketplace_root = cwd
  let backup = setup_claude_backup(config_dir)
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let market_path = setup_marketplace_path(claude, config_dir, cwd)
    match market_path {
      Some(path) if setup_norm_path(path) != setup_norm_path(marketplace_root) =>
        raise SetupError(
          "existing marketplace context-mode points to " +
          path +
          "; refusing to remove it",
        )
      _ => ()
    }
    let plugin_present = setup_plugin_present(claude, config_dir, cwd)
    if !plugin_present && market_path is None {
      outcome = "already-absent"
      ok = true
    } else {
      if plugin_present {
        let _ = setup_claude_ok(
          claude,
          ["plugin", "uninstall", "context-mode@context-mode", "--json", "-y"],
          config_dir,
          cwd,
        )
        steps.push("plugin uninstall: context-mode@context-mode")
      }
      if market_path is Some(_) {
        let _ = setup_claude_ok(
          claude,
          ["plugin", "marketplace", "remove", "context-mode", "--json"],
          config_dir,
          cwd,
        )
        steps.push("marketplace remove: context-mode")
      }
      if setup_plugin_present(claude, config_dir, cwd) {
        raise SetupError("plugin is still present after remove")
      }
      if setup_marketplace_path(claude, config_dir, cwd) is Some(_) {
        raise SetupError("marketplace is still present after remove")
      }
      outcome = "removed"
      ok = true
    }
  } catch {
    SetupError(m) => {
      error = m
      if setup_claude_restore(backup) {
        steps.push("restore config files")
      } else {
        steps.push("restore config files failed")
      }
      outcome = "rolled-back"
    }
  }
  setup_report("remove", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}
