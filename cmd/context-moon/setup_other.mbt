///|
fn setup_backup_paths(paths : Array[String]) -> Array[SetupBackupFile] {
  let out : Array[SetupBackupFile] = []
  for path in paths {
    let existed = cm_cli_file_exists_raw(@utf8.encode(path)) != 0
    let data = if existed {
      cm_cli_read_file_raw(@utf8.encode(path))
    } else {
      @utf8.encode("")
    }
    out.push({ path, existed, data, })
  }
  out
}

///|
fn setup_ps_quote(value : String) -> String {
  "'" + value.replace_all(old="'", new="''") + "'"
}

///|
fn setup_find_dsh() -> String {
  let direct = @exec.which("dsh")
  if direct != "" {
    return direct
  }
  let cmd = @exec.which("dsh.cmd")
  if cmd != "" {
    return cmd
  }
  let bat = @exec.which("dsh.bat")
  if bat != "" {
    return bat
  }
  let path = match @env.get_env_var("PATH") {
    Some(v) if v != "" => v
    _ =>
      match @env.get_env_var("Path") {
        Some(v) if v != "" => v
        _ => ""
      }
  }
  if path == "" {
    return ""
  }
  for part in path.split(";") {
    let dir = part.trim().trim(chars="\"").to_owned()
    if dir == "" {
      continue
    }
    for ext in [".cmd", ".bat", ".exe"] {
      let candidate = dir + "/dsh" + ext
      if @exec.path_exists(candidate) {
        return candidate
      }
    }
  }
  ""
}

///|
fn setup_run_tool(
  program : String,
  args : Array[String],
  cwd : String,
  env_set : Array[(String, String)],
) -> @exec.ExecResult {
  let lower = setup_norm_path(program)
  if @exec.os_name() == "windows" &&
    (lower.has_suffix(".cmd") || lower.has_suffix(".bat")) {
    let mut script = "& " + setup_ps_quote(program)
    for arg in args {
      script += " " + setup_ps_quote(arg)
    }
    let powershell = @exec.which("powershell.exe")
    let ps = if powershell == "" { "powershell.exe" } else { powershell }
    return @exec.run_raw(
      ps,
      ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", script],
      cwd,
      env_set,
      @exec.exec_env_unset,
      120000L,
      false,
      "",
    )
  }
  @exec.run_raw(
    program, args, cwd, env_set, @exec.exec_env_unset, 120000L, false, "",
  )
}

///|
fn setup_codex_ok(
  codex : String,
  args : Array[String],
  codex_home : String,
  cwd : String,
) -> String raise SetupError {
  let result = setup_run_tool(codex, args, cwd, [("CODEX_HOME", codex_home)])
  if result.status == 1 {
    raise SetupError("codex command timed out: " + args.join(" "))
  }
  if result.status == 2 {
    raise SetupError("failed to start codex: " + result.error)
  }
  if result.exit_code != 0 {
    raise SetupError(
      "codex " + args.join(" ") + " failed: " + setup_short(result.output),
    )
  }
  result.output
}

///|
fn setup_codex_marketplace_path(
  codex : String,
  codex_home : String,
  cwd : String,
) -> String? raise SetupError {
  let out = setup_codex_ok(
    codex,
    ["plugin", "marketplace", "list", "--json"],
    codex_home,
    cwd,
  )
  let parsed = setup_parse_json(out, "codex plugin marketplace list")
  match parsed {
    Json::Object(root) =>
      match root.get("marketplaces") {
        Some(Json::Array(items)) => {
          for item in items {
            match item {
              Json::Object(fields) => {
                let name = match fields.get("name") {
                  Some(Json::String(s)) => s
                  _ => ""
                }
                if name == "context-mode" {
                  match fields.get("root") {
                    Some(Json::String(path)) => return Some(path)
                    _ => ()
                  }
                }
              }
              _ => ()
            }
          }
          None
        }
        _ =>
          raise SetupError(
            "codex marketplace list returned an unexpected JSON shape",
          )
      }
    _ =>
      raise SetupError(
        "codex marketplace list returned an unexpected JSON shape",
      )
  }
}

///|
priv struct CodexPluginState {
  present : Bool
  source : String
}

///|
fn setup_codex_plugin_state(
  codex : String,
  codex_home : String,
  cwd : String,
) -> CodexPluginState raise SetupError {
  let out = setup_codex_ok(codex, ["plugin", "list", "--json"], codex_home, cwd)
  let parsed = setup_parse_json(out, "codex plugin list")
  match parsed {
    Json::Object(root) =>
      match root.get("installed") {
        Some(Json::Array(items)) => {
          for item in items {
            match item {
              Json::Object(fields) => {
                let id = match fields.get("pluginId") {
                  Some(Json::String(s)) => s
                  _ => ""
                }
                if id == "context-mode@context-mode" {
                  let source = match fields.get("source") {
                    Some(Json::Object(source_fields)) =>
                      match source_fields.get("path") {
                        Some(Json::String(path)) => path
                        _ => ""
                      }
                    _ => ""
                  }
                  return { present: true, source, }
                }
              }
              _ => ()
            }
          }
          { present: false, source: "", }
        }
        _ =>
          raise SetupError(
            "codex plugin list returned an unexpected JSON shape",
          )
      }
    _ => raise SetupError("codex plugin list returned an unexpected JSON shape")
  }
}

///|
fn setup_codex_mcp_agent_ok(
  codex : String,
  codex_home : String,
  cwd : String,
) -> Bool raise SetupError {
  let out = setup_codex_ok(codex, ["mcp", "list", "--json"], codex_home, cwd)
  let parsed = setup_parse_json(out, "codex mcp list")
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
              match fields.get("transport") {
                Some(Json::Object(transport)) =>
                  match transport.get("args") {
                    Some(Json::Array(args)) => {
                      let mut has_agent = false
                      for arg in args {
                        match arg {
                          Json::String(s) if s == "codex" => has_agent = true
                          _ => ()
                        }
                      }
                      return has_agent
                    }
                    _ => ()
                  }
                _ => ()
              }
            }
          }
          _ => ()
        }
      }
      false
    }
    _ => raise SetupError("codex mcp list returned an unexpected JSON shape")
  }
}

///|
fn setup_codex_expected_source(cwd : String) -> String {
  setup_norm_path(cwd + "/hosts/claude-code")
}

///|
fn setup_codex_config_clean(text : String) -> (String, Int32) {
  let crlf = text.contains("\r\n")
  let normalized = if crlf {
    text.replace_all(old="\r\n", new="\n")
  } else {
    text
  }
  let lines = normalized.split("\n")
  let blocks : Array[Array[String]] = []
  let mut current : Array[String] = []
  for line in lines {
    let trimmed = line.trim_start()
    if trimmed.has_prefix("[") {
      if current.length() > 0 {
        blocks.push(current)
      }
      current = []
      current.push(line.to_owned())
    } else {
      current.push(line.to_owned())
    }
  }
  if current.length() > 0 {
    blocks.push(current)
  }
  let out_lines : Array[String] = []
  let mut removed = 0
  for block in blocks {
    if block.length() == 0 {
      continue
    }
    let header = block[0].trim()
    let lower = header.to_lower()
    let is_mcp_header = lower.has_prefix("[") &&
      lower.contains("mcp_servers") &&
      lower.contains("context-mode")
    let mut current_marker = false
    if is_mcp_header {
      let body = block.join("\n").to_lower()
      current_marker = body.contains("context-moon")
    }
    if is_mcp_header && !current_marker {
      removed += 1
    } else {
      for line in block {
        out_lines.push(line)
      }
    }
  }
  let newline = if crlf { "\r\n" } else { "\n" }
  (out_lines.join(newline), removed)
}

///|
fn setup_codex_cleanup_plan(
  codex_home : String,
) -> Array[MigrateFileCleanup] raise SetupError {
  let out : Array[MigrateFileCleanup] = []
  let config_path = codex_home + "/config.toml"
  if cm_cli_file_exists_raw(@utf8.encode(config_path)) != 0 {
    let text = @utf8.decode_lossy(
        cm_cli_read_file_raw(@utf8.encode(config_path)),
      )
      .trim_start(chars="\u{FEFF}")
      .to_owned()
    let (new_text, removed) = setup_codex_config_clean(text)
    if removed > 0 {
      out.push({ path: config_path, hooks: 0, mcp: removed, new_text, })
    }
  }
  let hooks_path = codex_home + "/hooks.json"
  if cm_cli_file_exists_raw(@utf8.encode(hooks_path)) != 0 {
    let text = @utf8.decode_lossy(
      cm_cli_read_file_raw(@utf8.encode(hooks_path)),
    )
    if text.trim() != "" {
      let parsed_text = text.trim_start(chars="\u{FEFF}")
      let parsed = @json.parse(parsed_text) catch {
        _ =>
          raise SetupError(hooks_path + " is not valid JSON; migration aborted")
      }
      let root = match parsed {
        Json::Object(fields) => fields
        _ =>
          raise SetupError(
            hooks_path + " does not contain a JSON object; migration aborted",
          )
      }
      let hooks = migrate_clean_hooks_root(root)
      if hooks > 0 {
        out.push({
          path: hooks_path,
          hooks,
          mcp: 0,
          new_text: Json::object(root).stringify(indent=2) + "\n",
        })
      }
    }
  }
  out
}

///|
fn setup_codex_verify(
  codex : String,
  codex_home : String,
  cwd : String,
) -> CodexPluginState raise SetupError {
  let state = setup_codex_plugin_state(codex, codex_home, cwd)
  if !state.present {
    raise SetupError("migrated plugin did not appear in codex plugin list")
  }
  if setup_norm_path(state.source) != setup_codex_expected_source(cwd) {
    raise SetupError(
      "installed plugin source is " +
      state.source +
      ", expected " +
      cwd +
      "/hosts/claude-code",
    )
  }
  match setup_codex_marketplace_path(codex, codex_home, cwd) {
    Some(path) if setup_norm_path(path) == setup_norm_path(cwd) => ()
    _ => raise SetupError("codex marketplace does not point at this repository")
  }
  if !setup_codex_mcp_agent_ok(codex, codex_home, cwd) {
    raise SetupError("codex MCP server is not configured with --agent codex")
  }
  state
}

///|
fn setup_codex_apply(as_json : Bool) -> Int32 {
  let codex = @exec.which("codex")
  let steps : Array[String] = []
  if codex == "" {
    setup_report_host(
      "codex", "repair", "failed", false, steps, "codex not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  if cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/.claude-plugin/marketplace.json"),
    ) ==
    0 {
    setup_report_host(
      "codex", "repair", "failed", false, steps, "run setup from the repository root that contains .claude-plugin/marketplace.json",
      as_json,
    )
    return 1
  }
  if cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/hosts/claude-code/.codex-plugin/plugin.json"),
    ) ==
    0 {
    setup_report_host(
      "codex", "repair", "failed", false, steps, "Codex plugin manifest is missing from hosts/claude-code/.codex-plugin",
      as_json,
    )
    return 1
  }
  let codex_home = setup_codex_home()
  let cleanup = setup_codex_cleanup_plan(codex_home) catch {
    SetupError(m) => {
      setup_report_host("codex", "repair", "failed", false, steps, m, as_json)
      return 1
    }
  }
  if migrate_cleanup_total(cleanup) > 0 {
    setup_report_host(
      "codex",
      "repair",
      "legacy-entries",
      false,
      steps,
      "legacy context-mode hook/MCP entries found; run " +
      "context-moon migrate --agents codex --yes first",
      as_json,
    )
    return 1
  }
  let backup = setup_backup_paths([
    codex_home + "/config.toml",
    codex_home + "/hooks.json",
    codex_home + "/plugins/installed_plugins.json",
  ])
  let mut added_marketplace = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let market_path = setup_codex_marketplace_path(codex, codex_home, cwd)
    match market_path {
      Some(path) if setup_norm_path(path) != setup_norm_path(cwd) =>
        raise SetupError(
          "existing marketplace context-mode points to " +
          path +
          "; run context-moon migrate --agents codex --yes to replace it",
        )
      _ => ()
    }
    let state = setup_codex_plugin_state(codex, codex_home, cwd)
    if state.present {
      if setup_norm_path(state.source) != setup_codex_expected_source(cwd) {
        raise SetupError(
          "installed context-mode plugin source is " +
          state.source +
          "; run context-moon migrate --agents codex --yes",
        )
      }
      if market_path is None {
        let _ = setup_codex_ok(
          codex,
          ["plugin", "marketplace", "add", cwd, "--json"],
          codex_home,
          cwd,
        )
        added_marketplace = true
        steps.push("marketplace add: " + cwd)
      }
      if !setup_codex_mcp_agent_ok(codex, codex_home, cwd) {
        raise SetupError(
          "installed plugin has no Codex MCP transport; " +
          "run context-moon migrate --agents codex --yes",
        )
      }
      outcome = "already-installed"
      ok = true
    } else {
      if market_path is None {
        let _ = setup_codex_ok(
          codex,
          ["plugin", "marketplace", "add", cwd, "--json"],
          codex_home,
          cwd,
        )
        added_marketplace = true
        steps.push("marketplace add: " + cwd)
      } else {
        steps.push("marketplace already present")
      }
      let _ = setup_codex_ok(
        codex,
        ["plugin", "add", "context-mode@context-mode", "--json"],
        codex_home,
        cwd,
      )
      installed_plugin = true
      steps.push("plugin add: context-mode@context-mode")
      let _ = setup_codex_verify(codex, codex_home, cwd)
      outcome = "installed"
      ok = true
    }
  } catch {
    SetupError(m) => {
      error = m
      if installed_plugin {
        let _ = setup_run_tool(
          codex,
          ["plugin", "remove", "context-mode@context-mode", "--json"],
          cwd,
          [("CODEX_HOME", codex_home)],
        )
        steps.push("rollback: plugin remove")
      }
      if added_marketplace {
        let _ = setup_run_tool(
          codex,
          ["plugin", "marketplace", "remove", "context-mode", "--json"],
          cwd,
          [("CODEX_HOME", codex_home)],
        )
        steps.push("rollback: marketplace remove")
      }
      if setup_claude_restore(backup) {
        steps.push("restore config files")
      } else {
        steps.push("restore config files failed")
      }
      outcome = "rolled-back"
    }
  }
  setup_report_host("codex", "repair", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
fn setup_codex_remove(as_json : Bool) -> Int32 {
  let codex = @exec.which("codex")
  let steps : Array[String] = []
  if codex == "" {
    setup_report_host(
      "codex", "remove", "failed", false, steps, "codex not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  let codex_home = setup_codex_home()
  let backup = setup_backup_paths([
    codex_home + "/config.toml",
    codex_home + "/hooks.json",
    codex_home + "/plugins/installed_plugins.json",
  ])
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let market_path = setup_codex_marketplace_path(codex, codex_home, cwd)
    match market_path {
      Some(path) if setup_norm_path(path) != setup_norm_path(cwd) =>
        raise SetupError(
          "existing marketplace context-mode points to " +
          path +
          "; refusing to remove it",
        )
      _ => ()
    }
    let state = setup_codex_plugin_state(codex, codex_home, cwd)
    if !state.present && market_path is None {
      outcome = "already-absent"
      ok = true
    } else {
      if state.present {
        let _ = setup_codex_ok(
          codex,
          ["plugin", "remove", "context-mode@context-mode", "--json"],
          codex_home,
          cwd,
        )
        steps.push("plugin remove: context-mode@context-mode")
      }
      if market_path is Some(_) {
        let _ = setup_codex_ok(
          codex,
          ["plugin", "marketplace", "remove", "context-mode", "--json"],
          codex_home,
          cwd,
        )
        steps.push("marketplace remove: context-mode")
      }
      if setup_codex_plugin_state(codex, codex_home, cwd).present {
        raise SetupError("plugin is still present after remove")
      }
      if setup_codex_marketplace_path(codex, codex_home, cwd) is Some(_) {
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
  setup_report_host("codex", "remove", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
priv struct DshProfileState {
  dependency : Bool
  bundle : Bool
  legacy : Bool
  legacy_context_mode : Bool
  legacy_provider : Bool
}

///|
fn setup_dsh_state(profile_dir : String) -> DshProfileState raise SetupError {
  let package_path = profile_dir + "/package.json"
  if cm_cli_file_exists_raw(@utf8.encode(package_path)) == 0 {
    return {
      dependency: false,
      bundle: false,
      legacy: false,
      legacy_context_mode: false,
      legacy_provider: false,
    }
  }
  let text = @utf8.decode_lossy(
    cm_cli_read_file_raw(@utf8.encode(package_path)),
  ).trim_start(chars="\u{FEFF}")
  let parsed = @json.parse(text) catch {
    _ => raise SetupError(package_path + " is not valid JSON")
  }
  let root = match parsed {
    Json::Object(fields) => fields
    _ => raise SetupError(package_path + " does not contain a JSON object")
  }
  let mut dependency = false
  let mut bundle = false
  let mut legacy = false
  let mut legacy_context_mode = false
  let mut legacy_provider = false
  match root.get("dependencies") {
    Some(Json::Object(deps)) =>
      for entry in deps.to_array() {
        let key = entry.0.to_lower()
        if key == "@context-moon/dsh-plugin" {
          dependency = true
        }
        if key == "context-mode" {
          legacy = true
          legacy_context_mode = true
        }
        if key.contains("dsh-context-enhance") {
          legacy = true
          legacy_provider = true
        }
      }
    _ => ()
  }
  match root.get("dsh") {
    Some(Json::Object(dsh)) =>
      match dsh.get("profile") {
        Some(Json::Object(profile)) =>
          match profile.get("bundles") {
            Some(Json::Array(bundles)) =>
              for item in bundles {
                match item {
                  Json::String(name) => {
                    let lower = name.to_lower()
                    if name == "@context-moon/dsh-plugin" {
                      bundle = true
                    }
                    if lower == "context-mode" {
                      legacy = true
                      legacy_context_mode = true
                    }
                    if lower.contains("dsh-context-enhance") {
                      legacy = true
                      legacy_provider = true
                    }
                  }
                  _ => ()
                }
              }
            _ => ()
          }
        _ => ()
      }
    _ => ()
  }
  { dependency, bundle, legacy, legacy_context_mode, legacy_provider, }
}

///|
fn setup_dsh_ok(
  dsh : String,
  args : Array[String],
  dsh_home : String,
  cwd : String,
) -> String raise SetupError {
  let result = setup_run_tool(dsh, args, cwd, [("DSH_HOME", dsh_home)])
  if result.status == 1 {
    raise SetupError("dsh command timed out: " + args.join(" "))
  }
  if result.status == 2 {
    raise SetupError("failed to start dsh: " + result.error)
  }
  if result.exit_code != 0 {
    raise SetupError(
      "dsh " + args.join(" ") + " failed: " + setup_short(result.output),
    )
  }
  result.output
}

///|
fn setup_dsh_backup(profile_dir : String) -> Array[SetupBackupFile] {
  setup_backup_paths([
    profile_dir + "/package.json",
    profile_dir + "/cordis.patch.yml",
    profile_dir + "/cordis.yml",
    profile_dir + "/pnpm-lock.yaml",
  ])
}

///|
fn setup_dsh_apply(profile : String, as_json : Bool) -> Int32 {
  let dsh = setup_find_dsh()
  let steps : Array[String] = []
  if dsh == "" {
    setup_report_host(
      "dsh", "repair", "failed", false, steps, "dsh not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  let dsh_home = setup_dsh_home()
  let profile_dir = dsh_home + "/profiles/" + profile
  if !@exec.path_exists(profile_dir) {
    setup_report_host(
      "dsh",
      "repair",
      "failed",
      false,
      steps,
      "DSH profile \"" +
      profile +
      "\" does not exist under " +
      dsh_home +
      "/profiles; create it first",
      as_json,
    )
    return 1
  }
  let plugin_path = cwd + "/hosts/dsh"
  if cm_cli_file_exists_raw(@utf8.encode(plugin_path + "/package.json")) == 0 {
    setup_report_host(
      "dsh", "repair", "failed", false, steps, "DSH plugin package is missing at hosts/dsh/package.json",
      as_json,
    )
    return 1
  }
  let state = setup_dsh_state(profile_dir) catch {
    SetupError(m) => {
      setup_report_host("dsh", "repair", "failed", false, steps, m, as_json)
      return 1
    }
  }
  if state.legacy {
    let detail = if state.legacy_provider {
      "legacy dsh-context-enhance provider entries exist in profile " +
      profile +
      "; migrate does not rewrite the external provider route; disable or remove it first"
    } else {
      "legacy context-mode dependency/bundle exists in profile " +
      profile +
      "; run context-moon migrate --agents dsh --profile " +
      profile +
      " --yes first"
    }
    setup_report_host(
      "dsh", "repair", "legacy-entries", false, steps, detail, as_json,
    )
    return 1
  }
  if state.dependency && state.bundle {
    setup_report_host(
      "dsh", "repair", "already-installed", true, steps, "", as_json,
    )
    return 0
  }
  let backup = setup_dsh_backup(profile_dir)
  let mut installed = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let _ = setup_dsh_ok(
      dsh,
      ["plugin", "--profile", profile, "add", plugin_path],
      dsh_home,
      cwd,
    )
    installed = true
    steps.push("dsh plugin add: @context-moon/dsh-plugin")
    let after = setup_dsh_state(profile_dir)
    if !after.dependency || !after.bundle {
      raise SetupError("DSH plugin was not registered in the profile")
    }
    outcome = "installed"
    ok = true
  } catch {
    SetupError(m) => {
      error = m
      if installed {
        let _ = setup_run_tool(
          dsh,
          ["plugin", "--profile", profile, "remove", "@context-moon/dsh-plugin"],
          cwd,
          [("DSH_HOME", dsh_home)],
        )
        steps.push("rollback: dsh plugin remove")
      }
      if setup_claude_restore(backup) {
        steps.push("restore profile files")
      } else {
        steps.push("restore profile files failed")
      }
      outcome = "rolled-back"
    }
  }
  setup_report_host("dsh", "repair", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
fn setup_dsh_remove(profile : String, as_json : Bool) -> Int32 {
  let dsh = setup_find_dsh()
  let steps : Array[String] = []
  if dsh == "" {
    setup_report_host(
      "dsh", "remove", "failed", false, steps, "dsh not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  let dsh_home = setup_dsh_home()
  let profile_dir = dsh_home + "/profiles/" + profile
  if !@exec.path_exists(profile_dir) {
    setup_report_host(
      "dsh",
      "remove",
      "failed",
      false,
      steps,
      "DSH profile \"" +
      profile +
      "\" does not exist under " +
      dsh_home +
      "/profiles",
      as_json,
    )
    return 1
  }
  let state = setup_dsh_state(profile_dir) catch {
    SetupError(m) => {
      setup_report_host("dsh", "remove", "failed", false, steps, m, as_json)
      return 1
    }
  }
  if !state.dependency && !state.bundle {
    setup_report_host(
      "dsh", "remove", "already-absent", true, steps, "", as_json,
    )
    return 0
  }
  let backup = setup_dsh_backup(profile_dir)
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let _ = setup_dsh_ok(
      dsh,
      ["plugin", "--profile", profile, "remove", "@context-moon/dsh-plugin"],
      dsh_home,
      cwd,
    )
    steps.push("dsh plugin remove: @context-moon/dsh-plugin")
    let after = setup_dsh_state(profile_dir)
    if after.dependency || after.bundle {
      raise SetupError("DSH plugin is still registered after remove")
    }
    outcome = "removed"
    ok = true
  } catch {
    SetupError(m) => {
      error = m
      if setup_claude_restore(backup) {
        steps.push("restore profile files")
      } else {
        steps.push("restore profile files failed")
      }
      outcome = "rolled-back"
    }
  }
  setup_report_host("dsh", "remove", outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}
