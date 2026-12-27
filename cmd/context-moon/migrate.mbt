///|
priv struct MigrateOptions {
  dry_run : Bool
  yes : Bool
  json : Bool
  help : Bool
  agent : String
  profile : String?
}

///|
priv struct MigrateFileCleanup {
  path : String
  hooks : Int32
  mcp : Int32
  new_text : String
}

///|
fn migrate_usage() -> String {
  [
    "usage: context-moon migrate --agents <claude-code|codex> [--dry-run] [--yes] [--json]",
    "       context-moon migrate --agents dsh --profile <name> [--dry-run] [--yes] [--json]",
    "", "Replace an old context-mode installation with this project.", "This command is only run when you invoke it; setup never migrates automatically.",
    "", "  --dry-run      show the migration plan without changing anything (default without --yes)",
    "  --yes          apply the migration; requires an explicit --agents value",
    "  --json         emit machine-readable JSON", "  --agents <id>  claude-code, codex or dsh",
    "  --profile <name> DSH profile (required for --agents dsh)", "", "Migrates the CLI-managed context-mode marketplace/plugin, old host hook entries,",
    "and old MCP server entries. DSH migrates the old context-mode package entry;",
    "Project-scoped MCP entries, DSH provider entries and custom scripts", "are not rewritten; back up and review them separately.",
  ].join("\n")
}

///|
fn migrate_parse_args(args : Array[String]) -> MigrateOptions raise SetupError {
  let mut dry_run = false
  let mut yes = false
  let mut json = false
  let mut help = false
  let mut agents : Array[String]? = None
  let mut profile : String? = None
  let mut i = 2
  while i < args.length() {
    let arg = args[i]
    if arg == "--dry-run" {
      dry_run = true
    } else if arg == "--yes" || arg == "-y" {
      yes = true
    } else if arg == "--json" {
      json = true
    } else if arg == "--help" || arg == "-h" {
      help = true
    } else if arg == "--agents" {
      if i + 1 >= args.length() {
        raise SetupError("--agents requires a value")
      }
      i += 1
      let raw = args[i]
      let ids : Array[String] = []
      let known = setup_known_ids()
      for part in raw.split(",") {
        let id = part.trim().to_owned()
        if id != "" {
          if !known.contains(id) {
            raise SetupError("unknown agent: " + id)
          }
          if !ids.contains(id) {
            ids.push(id)
          }
        }
      }
      if ids.length() == 0 {
        raise SetupError("--agents requires at least one agent id")
      }
      agents = Some(ids)
    } else if arg == "--profile" {
      if i + 1 >= args.length() {
        raise SetupError("--profile requires a value")
      }
      i += 1
      let name = args[i].trim().to_owned()
      if !setup_valid_profile_name(name) {
        raise SetupError(
          "--profile requires a simple profile name without path separators",
        )
      }
      profile = Some(name)
    } else if arg.has_prefix("--profile=") {
      let name = arg.substring(start=10).trim().to_owned()
      if !setup_valid_profile_name(name) {
        raise SetupError(
          "--profile requires a simple profile name without path separators",
        )
      }
      profile = Some(name)
    } else if arg == "--no-color" ||
      arg == "--quiet" ||
      arg == "-q" ||
      arg == "--verbose" ||
      arg == "--debug" ||
      arg == "--no-input" {
      ()
    } else {
      raise SetupError("unknown option: " + arg)
    }
    i += 1
  }
  if help {
    return { dry_run, yes, json, help, agent: "", profile, }
  }
  if dry_run && yes {
    raise SetupError("choose either --dry-run or --yes")
  }
  let selected = match agents {
    Some(ids) => ids
    None =>
      raise SetupError("migrate requires --agents claude-code, codex or dsh")
  }
  if selected.length() != 1 {
    raise SetupError("migrate requires exactly one agent")
  }
  let agent = selected[0]
  if agent != "claude-code" && agent != "codex" && agent != "dsh" {
    raise SetupError(
      "migrate currently supports only claude-code, codex and dsh",
    )
  }
  if agent == "dsh" && profile is None {
    raise SetupError("migrate --agents dsh requires --profile <name>")
  }
  if agent != "dsh" && profile is Some(_) {
    raise SetupError("--profile is only valid with --agents dsh")
  }
  { dry_run, yes, json, help, agent, profile, }
}

///|
fn migrate_report(
  host : String,
  dry_run : Bool,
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
        ("command", Json::string("migrate")),
        ("host", Json::string(host)),
        ("dryRun", Json::boolean(dry_run)),
        ("ok", Json::boolean(ok)),
        ("outcome", Json::string(outcome)),
        ("steps", Json::array(step_json)),
        ("error", Json::string(error)),
      ]).stringify(),
    )
  } else {
    if ok {
      println(
        "migrate (" +
        (if dry_run { "preview" } else { "apply" }) +
        ", " +
        outcome +
        "): " +
        host,
      )
    } else {
      eprintln("migrate failed: " + error)
    }
    for step in steps {
      println("  " + step)
    }
  }
}

///|
fn migrate_legacy_command(command : String) -> Bool {
  let lower = command.to_lower()
  lower.contains("context-mode") && !lower.contains("context-moon")
}

///|
fn migrate_collect_json_strings(value : Json, out : Array[String]) -> Unit {
  match value {
    Json::String(s) => out.push(s)
    Json::Array(items) =>
      for item in items {
        migrate_collect_json_strings(item, out)
      }
    Json::Object(fields) =>
      for entry in fields.to_array() {
        migrate_collect_json_strings(entry.1, out)
      }
    _ => ()
  }
}

///|
fn migrate_legacy_mcp_server(value : Json) -> Bool {
  let strings : Array[String] = []
  migrate_collect_json_strings(value, strings)
  let joined = strings.join(" ").to_lower()
  joined.contains("context-mode") && !joined.contains("context-moon")
}

///|
fn migrate_clean_hook_value(value : Json) -> (Json?, Int32) {
  match value {
    Json::Object(fields) => {
      match fields.get("command") {
        Some(Json::String(command)) if migrate_legacy_command(command) =>
          return (None, 1)
        _ => ()
      }
      let mut count = 0
      for entry in fields.to_array() {
        let (cleaned, removed) = migrate_clean_hook_value(entry.1)
        count += removed
        match cleaned {
          Some(new_value) => fields.set(entry.0, new_value)
          None => {
            fields.remove(entry.0)
            ()
          }
        }
      }
      let empty_hooks = match fields.get("hooks") {
        Some(Json::Array(items)) if items.is_empty() => true
        _ => false
      }
      if empty_hooks || fields.is_empty() {
        (None, count)
      } else {
        (Some(Json::object(fields)), count)
      }
    }
    Json::Array(items) => {
      let out : Array[Json] = []
      let mut count = 0
      for item in items {
        let (cleaned, removed) = migrate_clean_hook_value(item)
        count += removed
        match cleaned {
          Some(new_value) => out.push(new_value)
          None => ()
        }
      }
      (Some(Json::array(out)), count)
    }
    _ => (Some(value), 0)
  }
}

///|
fn migrate_clean_hooks_root(root : Map[String, Json]) -> Int32 {
  match root.get("hooks") {
    Some(Json::Object(events)) => {
      let mut total = 0
      for entry in events.to_array() {
        let (cleaned, removed) = migrate_clean_hook_value(entry.1)
        total += removed
        match cleaned {
          Some(Json::Array(items)) if items.is_empty() => {
            events.remove(entry.0)
            ()
          }
          Some(new_value) => events.set(entry.0, new_value)
          None => {
            events.remove(entry.0)
            ()
          }
        }
      }
      if events.is_empty() {
        root.remove("hooks")
      } else {
        root.set("hooks", Json::object(events))
      }
      total
    }
    _ => 0
  }
}

///|
fn migrate_clean_mcp_root(root : Map[String, Json]) -> Int32 {
  match root.get("mcpServers") {
    Some(Json::Object(servers)) => {
      let mut removed = 0
      for entry in servers.to_array() {
        if entry.0 == "context-mode" && migrate_legacy_mcp_server(entry.1) {
          servers.remove(entry.0)
          removed += 1
        }
      }
      if removed > 0 {
        if servers.is_empty() {
          root.remove("mcpServers")
        } else {
          root.set("mcpServers", Json::object(servers))
        }
      }
      removed
    }
    _ => 0
  }
}

///|
fn migrate_claude_cleanup_plan(
  config_dir : String,
) -> Array[MigrateFileCleanup] raise SetupError {
  let paths : Array[String] = [
    config_dir + "/settings.json",
    config_dir + "/settings.local.json",
    config_dir + "/.claude.json",
  ]
  let out : Array[MigrateFileCleanup] = []
  for path in paths {
    if cm_cli_file_exists_raw(@utf8.encode(path)) == 0 {
      continue
    }
    let text = @utf8.decode_lossy(cm_cli_read_file_raw(@utf8.encode(path)))
    if text.trim() == "" {
      continue
    }
    let parsed_text = text.trim_start(chars="\u{FEFF}")
    let parsed = @json.parse(parsed_text) catch {
      _ => raise SetupError(path + " is not valid JSON; migration aborted")
    }
    let root = match parsed {
      Json::Object(fields) => fields
      _ =>
        raise SetupError(
          path + " does not contain a JSON object; migration aborted",
        )
    }
    let hooks = migrate_clean_hooks_root(root)
    let mcp = migrate_clean_mcp_root(root)
    if hooks + mcp > 0 {
      out.push({
        path,
        hooks,
        mcp,
        new_text: Json::object(root).stringify(indent=2) + "\n",
      })
    }
  }
  out
}

///|
fn migrate_cleanup_total(files : Array[MigrateFileCleanup]) -> Int32 {
  let mut total = 0
  for file in files {
    total += file.hooks + file.mcp
  }
  total
}

///|
fn migrate_append_cleanup_steps(
  steps : Array[String],
  files : Array[MigrateFileCleanup],
) -> Unit {
  for file in files {
    if file.hooks > 0 {
      steps.push(
        "remove " +
        file.hooks.to_string() +
        " legacy hook entr" +
        (if file.hooks == 1 { "y" } else { "ies" }) +
        ": " +
        file.path,
      )
    }
    if file.mcp > 0 {
      steps.push(
        "remove " +
        file.mcp.to_string() +
        " legacy MCP server entr" +
        (if file.mcp == 1 { "y" } else { "ies" }) +
        ": " +
        file.path,
      )
    }
  }
}

///|
fn migrate_claude(preview : Bool, as_json : Bool) -> Int32 {
  let claude = @exec.which("claude")
  let steps : Array[String] = []
  if claude == "" {
    migrate_report(
      "claude-code", preview, "failed", false, steps, "claude not found on PATH",
      as_json,
    )
    return 1
  }
  let config_dir = setup_claude_config_dir()
  let cwd = current_dir()
  let marketplace_root = cwd
  if cm_cli_file_exists_raw(
      @utf8.encode(marketplace_root + "/.claude-plugin/marketplace.json"),
    ) ==
    0 {
    migrate_report(
      "claude-code", preview, "failed", false, steps, "run migrate from the repository root that contains .claude-plugin/marketplace.json",
      as_json,
    )
    return 1
  }
  let cleanup = migrate_claude_cleanup_plan(config_dir) catch {
    SetupError(m) => {
      migrate_report("claude-code", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let market_path = setup_marketplace_path(claude, config_dir, cwd) catch {
    SetupError(m) => {
      migrate_report("claude-code", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let plugin_present = setup_plugin_present(claude, config_dir, cwd) catch {
    SetupError(m) => {
      migrate_report("claude-code", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let market_is_ours = match market_path {
    Some(path) => setup_norm_path(path) == setup_norm_path(marketplace_root)
    None => false
  }
  let old_market : String? = match market_path {
    Some(path) if setup_norm_path(path) != setup_norm_path(marketplace_root) =>
      Some(path)
    _ => None
  }
  let need_market_add = !market_is_ours
  let cleanup_total = migrate_cleanup_total(cleanup)
  let has_legacy = old_market is Some(_) ||
    cleanup_total > 0 ||
    (plugin_present && need_market_add)
  if !has_legacy {
    let outcome = if plugin_present && market_is_ours {
      "already-migrated"
    } else {
      "no-legacy"
    }
    migrate_report("claude-code", preview, outcome, true, steps, "", as_json)
    return 0
  }
  migrate_append_cleanup_steps(steps, cleanup)
  if old_market is Some(_) {
    if plugin_present {
      steps.push("uninstall legacy plugin: context-mode@context-mode")
    }
    steps.push("remove legacy marketplace: context-mode")
    steps.push("marketplace add: " + marketplace_root)
  } else if plugin_present && need_market_add {
    steps.push("uninstall existing plugin: context-mode@context-mode")
    steps.push("marketplace add: " + marketplace_root)
  } else if need_market_add {
    steps.push("marketplace add: " + marketplace_root)
  }
  let will_install = !plugin_present || need_market_add
  if will_install {
    steps.push("plugin install: context-mode@context-mode")
  }
  if preview {
    migrate_report("claude-code", preview, "preview", true, steps, "", as_json)
    return 0
  }
  let backup = setup_claude_backup(config_dir)
  let mut added_ours = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    // Clean user settings before the host CLI rewrites its plugin bookkeeping.
    for file in cleanup {
      if cm_cli_write_file_raw(
          @utf8.encode(file.path),
          @utf8.encode(file.new_text),
        ) ==
        0 {
        raise SetupError("failed to write " + file.path)
      }
    }
    if old_market is Some(_) {
      if plugin_present {
        let _ = setup_claude_ok(
          claude,
          ["plugin", "uninstall", "context-mode@context-mode", "--json", "-y"],
          config_dir,
          cwd,
        )
        if setup_plugin_present(claude, config_dir, cwd) {
          raise SetupError("failed to uninstall the legacy plugin")
        }
      }
      let _ = setup_claude_ok(
        claude,
        ["plugin", "marketplace", "remove", "context-mode", "--json"],
        config_dir,
        cwd,
      )
    } else if plugin_present && need_market_add {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "uninstall", "context-mode@context-mode", "--json", "-y"],
        config_dir,
        cwd,
      )
      if setup_plugin_present(claude, config_dir, cwd) {
        raise SetupError("failed to uninstall the existing plugin")
      }
    }
    if need_market_add {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "marketplace", "add", marketplace_root, "--json"],
        config_dir,
        cwd,
      )
      added_ours = true
    }
    if !setup_plugin_present(claude, config_dir, cwd) {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "install", "context-mode@context-mode", "--json", "-y"],
        config_dir,
        cwd,
      )
      installed_plugin = true
    }
    if !setup_plugin_present(claude, config_dir, cwd) {
      raise SetupError("migrated plugin did not appear in plugin list")
    }
    match setup_marketplace_path(claude, config_dir, cwd) {
      Some(path) if setup_norm_path(path) == setup_norm_path(marketplace_root) =>
        ()
      _ =>
        raise SetupError(
          "migrated marketplace does not point at this repository",
        )
    }
    let remaining = migrate_claude_cleanup_plan(config_dir) catch {
      SetupError(m) => raise SetupError(m)
    }
    if migrate_cleanup_total(remaining) > 0 {
      raise SetupError("legacy context-mode entries remain after migration")
    }
    outcome = "migrated"
    ok = true
  } catch {
    SetupError(m) => {
      error = m
      if installed_plugin {
        let _ = setup_run_claude(
          claude,
          ["plugin", "uninstall", "context-mode@context-mode", "--json", "-y"],
          config_dir,
          cwd,
        )
        steps.push("rollback: plugin uninstall")
      }
      if added_ours {
        let _ = setup_run_claude(
          claude,
          ["plugin", "marketplace", "remove", "context-mode", "--json"],
          config_dir,
          cwd,
        )
        steps.push("rollback: marketplace remove")
      }
      if setup_claude_restore(backup) {
        steps.push("restore config files")
      } else {
        steps.push("restore config files failed")
      }
      if old_market is Some(_) {
        steps.push("old plugin/marketplace cache may need manual reinstall")
      }
      outcome = "rolled-back"
    }
  }
  migrate_report("claude-code", preview, outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
fn migrate_codex(preview : Bool, as_json : Bool) -> Int32 {
  let codex = @exec.which("codex")
  let steps : Array[String] = []
  if codex == "" {
    migrate_report(
      "codex", preview, "failed", false, steps, "codex not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  if cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/.claude-plugin/marketplace.json"),
    ) ==
    0 ||
    cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/hosts/claude-code/.codex-plugin/plugin.json"),
    ) ==
    0 {
    migrate_report(
      "codex", preview, "failed", false, steps, "run migrate from the repository root with .claude-plugin/marketplace.json and hosts/claude-code/.codex-plugin/plugin.json",
      as_json,
    )
    return 1
  }
  let codex_home = setup_codex_home()
  let cleanup = setup_codex_cleanup_plan(codex_home) catch {
    SetupError(m) => {
      migrate_report("codex", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let market_path = setup_codex_marketplace_path(codex, codex_home, cwd) catch {
    SetupError(m) => {
      migrate_report("codex", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let state = setup_codex_plugin_state(codex, codex_home, cwd) catch {
    SetupError(m) => {
      migrate_report("codex", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let mcp_ok = setup_codex_mcp_agent_ok(codex, codex_home, cwd) catch {
    SetupError(m) => {
      migrate_report("codex", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  let market_is_ours = match market_path {
    Some(path) => setup_norm_path(path) == setup_norm_path(cwd)
    None => false
  }
  let old_market : String? = match market_path {
    Some(path) if setup_norm_path(path) != setup_norm_path(cwd) => Some(path)
    _ => None
  }
  let need_market_add = !market_is_ours
  let source_is_ours = state.present &&
    setup_norm_path(state.source) == setup_codex_expected_source(cwd)
  let plugin_stale = state.present && !source_is_ours
  let mcp_stale = state.present && !mcp_ok
  let cleanup_total = migrate_cleanup_total(cleanup)
  let has_legacy = old_market is Some(_) ||
    cleanup_total > 0 ||
    plugin_stale ||
    mcp_stale
  if !has_legacy {
    let outcome = if state.present && source_is_ours && mcp_ok && market_is_ours {
      "already-migrated"
    } else {
      "no-legacy"
    }
    migrate_report("codex", preview, outcome, true, steps, "", as_json)
    return 0
  }
  migrate_append_cleanup_steps(steps, cleanup)
  let plugin_needs_install = !state.present ||
    plugin_stale ||
    mcp_stale ||
    old_market is Some(_)
  if state.present && plugin_needs_install {
    steps.push("plugin remove: context-mode@context-mode")
  }
  if old_market is Some(_) {
    steps.push("marketplace remove: context-mode")
    steps.push("marketplace add: " + cwd)
  } else if need_market_add {
    steps.push("marketplace add: " + cwd)
  }
  if plugin_needs_install {
    steps.push("plugin add: context-mode@context-mode")
  }
  if preview {
    migrate_report("codex", preview, "preview", true, steps, "", as_json)
    return 0
  }
  let backup = setup_backup_paths([
    codex_home + "/config.toml",
    codex_home + "/hooks.json",
    codex_home + "/plugins/installed_plugins.json",
  ])
  let mut added_ours = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    for file in cleanup {
      if cm_cli_write_file_raw(
          @utf8.encode(file.path),
          @utf8.encode(file.new_text),
        ) ==
        0 {
        raise SetupError("failed to write " + file.path)
      }
    }
    if state.present && plugin_needs_install {
      let _ = setup_codex_ok(
        codex,
        ["plugin", "remove", "context-mode@context-mode", "--json"],
        codex_home,
        cwd,
      )
      if setup_codex_plugin_state(codex, codex_home, cwd).present {
        raise SetupError("failed to remove the old Codex plugin")
      }
    }
    if old_market is Some(_) {
      let _ = setup_codex_ok(
        codex,
        ["plugin", "marketplace", "remove", "context-mode", "--json"],
        codex_home,
        cwd,
      )
    }
    if need_market_add {
      let _ = setup_codex_ok(
        codex,
        ["plugin", "marketplace", "add", cwd, "--json"],
        codex_home,
        cwd,
      )
      added_ours = true
    }
    if plugin_needs_install {
      let _ = setup_codex_ok(
        codex,
        ["plugin", "add", "context-mode@context-mode", "--json"],
        codex_home,
        cwd,
      )
      installed_plugin = true
    }
    let _ = setup_codex_verify(codex, codex_home, cwd)
    let remaining = setup_codex_cleanup_plan(codex_home) catch {
      SetupError(m) => raise SetupError(m)
    }
    if migrate_cleanup_total(remaining) > 0 {
      raise SetupError("legacy context-mode entries remain after migration")
    }
    outcome = "migrated"
    ok = true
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
      if added_ours {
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
      if old_market is Some(_) {
        steps.push("old plugin/marketplace cache may need manual reinstall")
      }
      outcome = "rolled-back"
    }
  }
  migrate_report("codex", preview, outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
fn migrate_dsh(profile : String, preview : Bool, as_json : Bool) -> Int32 {
  let dsh = setup_find_dsh()
  let steps : Array[String] = []
  if dsh == "" {
    migrate_report(
      "dsh", preview, "failed", false, steps, "dsh not found on PATH", as_json,
    )
    return 1
  }
  let cwd = current_dir()
  let dsh_home = setup_dsh_home()
  let profile_dir = dsh_home + "/profiles/" + profile
  if !@exec.path_exists(profile_dir) {
    migrate_report(
      "dsh",
      preview,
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
      migrate_report("dsh", preview, "failed", false, steps, m, as_json)
      return 1
    }
  }
  if state.legacy_provider {
    migrate_report(
      "dsh", preview, "failed", false, steps, "dsh-context-enhance is an independent provider route; migrate does not rewrite it. Disable or remove it manually.",
      as_json,
    )
    return 1
  }
  if !state.legacy_context_mode {
    let outcome = if state.dependency && state.bundle {
      "already-migrated"
    } else {
      "no-legacy"
    }
    migrate_report("dsh", preview, outcome, true, steps, "", as_json)
    return 0
  }
  let needs_add = !state.dependency || !state.bundle
  steps.push("dsh plugin remove: context-mode")
  if needs_add {
    steps.push("dsh plugin add: @context-moon/dsh-plugin")
  }
  if preview {
    migrate_report("dsh", preview, "preview", true, steps, "", as_json)
    return 0
  }
  let plugin_path = cwd + "/hosts/dsh"
  if needs_add &&
    cm_cli_file_exists_raw(@utf8.encode(plugin_path + "/package.json")) == 0 {
    migrate_report(
      "dsh", preview, "failed", false, steps, "DSH plugin package is missing at hosts/dsh/package.json",
      as_json,
    )
    return 1
  }
  let backup = setup_dsh_backup(profile_dir)
  let mut added_ours = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    let _ = setup_dsh_ok(
      dsh,
      ["plugin", "--profile", profile, "remove", "context-mode"],
      dsh_home,
      cwd,
    )
    let after_remove = setup_dsh_state(profile_dir)
    if after_remove.legacy_context_mode {
      raise SetupError(
        "legacy context-mode dependency/bundle remains after dsh plugin remove",
      )
    }
    if needs_add {
      let _ = setup_dsh_ok(
        dsh,
        ["plugin", "--profile", profile, "add", plugin_path],
        dsh_home,
        cwd,
      )
      added_ours = true
    }
    let after = setup_dsh_state(profile_dir)
    if !after.dependency || !after.bundle {
      raise SetupError(
        "@context-moon/dsh-plugin is not registered after DSH migration",
      )
    }
    if after.legacy_context_mode || after.legacy_provider {
      raise SetupError("legacy DSH entries remain after migration")
    }
    outcome = "migrated"
    ok = true
  } catch {
    SetupError(m) => {
      error = m
      if added_ours {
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
  migrate_report("dsh", preview, outcome, ok, steps, error, as_json)
  if ok {
    0
  } else {
    1
  }
}

///|
pub fn run_migrate(args : Array[String]) -> Int32 {
  let opts = migrate_parse_args(args) catch {
    SetupError(m) => {
      eprintln("migrate: " + m)
      eprintln(migrate_usage())
      return 2
    }
  }
  if opts.help {
    println(migrate_usage())
    return 0
  }
  let preview = opts.dry_run || !opts.yes
  match opts.agent {
    "claude-code" => migrate_claude(preview, opts.json)
    "codex" => migrate_codex(preview, opts.json)
    "dsh" =>
      match opts.profile {
        Some(profile) => migrate_dsh(profile, preview, opts.json)
        None => {
          eprintln("migrate: --agents dsh requires --profile <name>")
          2
        }
      }
    _ => {
      eprintln("migrate: unsupported agent")
      2
    }
  }
}
