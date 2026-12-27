///|
priv struct UpgradeOptions {
  help : Bool
  json : Bool
  yes : Bool
  dry_run : Bool
  quiet : Bool
  verbose : Bool
  debug : Bool
  no_input : Bool
  no_color : Bool
  agents : Array[String]?
  profile : String?
  tag : String?
}

///|
priv struct UpgradeAgentResult {
  id : String
  ok : Bool
  outcome : String
  steps : Array[String]
  error : String
}

///|
fn upgrade_valid_tag(tag : String) -> Bool {
  tag != "" &&
  !tag.contains(" ") &&
  !tag.contains("\t") &&
  !tag.contains("/") &&
  !tag.contains("\\") &&
  !tag.contains("..")
}

///|
fn upgrade_slash(path : String) -> String {
  path.replace_all(old="\\", new="/")
}

///|
fn upgrade_dirname(path : String) -> String {
  let normalized = upgrade_slash(path)
  let mut end = normalized.length()
  while end > 0 && normalized.substring(start=end - 1, end~) == "/" {
    end -= 1
  }
  let trimmed = normalized.substring(start=0, end~)
  match trimmed.rev_find("/") {
    Some(index) if index > 0 =>
      if index == 2 && trimmed.substring(start=1, end=2) == ":" {
        trimmed.substring(start=0, end=3)
      } else {
        trimmed.substring(start=0, end=index)
      }
    Some(_) => "/"
    None => ""
  }
}

///|
fn upgrade_has_source(root : String) -> Bool {
  cm_cli_file_exists_raw(
    @utf8.encode(upgrade_slash(root) + "/.claude-plugin/marketplace.json"),
  ) !=
  0
}

///|
fn upgrade_walk_source(start : String) -> String? {
  if upgrade_has_source(start) {
    return Some(upgrade_slash(start))
  }
  let mut current = upgrade_dirname(start)
  while current != "" {
    if upgrade_has_source(current) {
      return Some(upgrade_slash(current))
    }
    let parent = upgrade_dirname(current)
    if parent == current || parent == "" {
      break
    }
    current = parent
  }
  None
}

///|
fn upgrade_source_root() -> String {
  match @env.get_env_var("CONTEXT_MOON_ROOT") {
    Some(value) if value != "" =>
      match upgrade_walk_source(value) {
        Some(root) => return root
        None => ()
      }
    _ => ()
  }
  let cwd = current_dir()
  match upgrade_walk_source(cwd) {
    Some(root) => return root
    None => ()
  }
  for name in ["CONTEXT_MOON_BIN", "CONTEXT_MODE_BIN"] {
    match @env.get_env_var(name) {
      Some(value) if value != "" =>
        match upgrade_walk_source(upgrade_dirname(value)) {
          Some(root) => return root
          None => ()
        }
      _ => ()
    }
  }
  for name in ["context-moon", "context-mode"] {
    let found = @exec.which(name)
    if found != "" {
      match upgrade_walk_source(upgrade_dirname(found)) {
        Some(root) => return root
        None => ()
      }
    }
  }
  cwd
}

///|
fn upgrade_usage() -> String {
  [
    "usage: context-moon upgrade [options]", "", "Refresh this project's host installation from the current local source.",
    "No npm package is downloaded. Existing host plugins/bundles are updated or",
    "reinstalled; old context-mode entries must be migrated first with `migrate`.",
    "", "Options:", "  --agents <ids>     claude-code, codex or dsh (default: detected Claude/Codex)",
    "  --profile <name>   DSH profile (required for --agents dsh)", "  --tag <tag>        accepted for CLI compatibility; no download is performed",
    "  --dry-run          show the update plan; change nothing", "  -y, --yes          apply the update",
    "  --json             emit machine-readable JSON", "  --no-input         accepted (no prompts are used)",
    "  --quiet, -q        accepted for compatibility", "  --verbose          accepted for compatibility",
    "  --debug            accepted for compatibility", "  --no-color         accepted for compatibility",
    "  -h, --help         show this help", "", "Exit codes: 0 success, 1 failed, 2 usage error.",
  ].join("\n")
}

///|
fn upgrade_parse_args(args : Array[String]) -> UpgradeOptions raise SetupError {
  let mut help = false
  let mut json = false
  let mut yes = false
  let mut dry_run = false
  let mut quiet = false
  let mut verbose = false
  let mut debug = false
  let mut no_input = false
  let mut no_color = false
  let mut agents : Array[String]? = None
  let mut profile : String? = None
  let mut tag : String? = None
  let mut i = 2
  while i < args.length() {
    let arg = args[i]
    if arg == "--help" || arg == "-h" {
      help = true
    } else if arg == "--json" {
      json = true
    } else if arg == "--yes" || arg == "-y" {
      yes = true
    } else if arg == "--dry-run" {
      dry_run = true
    } else if arg == "--quiet" || arg == "-q" {
      quiet = true
    } else if arg == "--verbose" {
      verbose = true
    } else if arg == "--debug" {
      debug = true
    } else if arg == "--no-input" {
      no_input = true
    } else if arg == "--no-color" {
      no_color = true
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
    } else if arg == "--tag" {
      if i + 1 >= args.length() {
        raise SetupError("--tag requires a value")
      }
      i += 1
      let value = args[i].trim().to_owned()
      if !upgrade_valid_tag(value) {
        raise SetupError("--tag is not a valid tag or version")
      }
      tag = Some(value)
    } else if arg.has_prefix("--tag=") {
      let value = arg.substring(start=6).trim().to_owned()
      if !upgrade_valid_tag(value) {
        raise SetupError("--tag is not a valid tag or version")
      }
      tag = Some(value)
    } else {
      raise SetupError("unknown option: " + arg)
    }
    i += 1
  }
  {
    help,
    json,
    yes,
    dry_run,
    quiet,
    verbose,
    debug,
    no_input,
    no_color,
    agents,
    profile,
    tag,
  }
}

///|
fn upgrade_select_agents(
  opts : UpgradeOptions,
) -> Array[String] raise SetupError {
  let explicit = match opts.agents {
    Some(ids) => ids
    None => []
  }
  let selected : Array[String] = []
  if explicit.length() > 0 {
    for id in explicit {
      if id != "claude-code" && id != "codex" && id != "dsh" {
        raise SetupError("upgrade supports only claude-code, codex and dsh")
      }
      selected.push(id)
    }
  } else if opts.profile is Some(_) {
    selected.push("dsh")
  } else {
    let infos = setup_detect(None)
    for info in infos {
      if (info.id == "claude-code" || info.id == "codex") && info.detected {
        selected.push(info.id)
      }
    }
  }
  if selected.contains("dsh") && opts.profile is None {
    raise SetupError("upgrade --agents dsh requires --profile <name>")
  }
  if opts.profile is Some(_) && !selected.contains("dsh") {
    raise SetupError("--profile is only valid when upgrading dsh")
  }
  selected
}

///|
fn upgrade_claude(dry_run : Bool) -> UpgradeAgentResult {
  let id = "claude-code"
  let steps : Array[String] = []
  let claude = @exec.which("claude")
  if claude == "" {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "claude not found on PATH",
    }
  }
  let cwd = upgrade_source_root()
  if cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/.claude-plugin/marketplace.json"),
    ) ==
    0 {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "run upgrade from the repository root that contains .claude-plugin/marketplace.json",
    }
  }
  let config_dir = setup_claude_config_dir()
  let cleanup = migrate_claude_cleanup_plan(config_dir) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  if migrate_cleanup_total(cleanup) > 0 {
    return {
      id,
      ok: false,
      outcome: "legacy-entries",
      steps,
      error: "legacy context-mode hook/MCP entries found; run context-moon migrate --agents claude-code --yes first",
    }
  }
  let market_path = setup_marketplace_path(claude, config_dir, cwd) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  match market_path {
    Some(path) if setup_norm_path(path) != setup_norm_path(cwd) =>
      return {
        id,
        ok: false,
        outcome: "failed",
        steps,
        error: "existing marketplace context-mode points to " +
        path +
        "; run context-moon migrate --agents claude-code --yes first",
      }
    _ => ()
  }
  let plugin_present = setup_plugin_present(claude, config_dir, cwd) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  let need_market = market_path is None
  let action = if plugin_present { "update" } else { "install" }
  if need_market {
    steps.push("marketplace add: " + cwd)
  }
  steps.push("plugin " + action + ": context-mode@context-mode")
  if dry_run {
    return { id, ok: true, outcome: "preview", steps, error: "", }
  }
  let backup = setup_claude_backup(config_dir)
  let mut added_market = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    if need_market {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "marketplace", "add", cwd, "--json"],
        config_dir,
        cwd,
      )
      added_market = true
    }
    if plugin_present {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "update", "context-mode@context-mode", "--json", "-y"],
        config_dir,
        cwd,
      )
      outcome = "updated"
    } else {
      let _ = setup_claude_ok(
        claude,
        ["plugin", "install", "context-mode@context-mode", "--json", "-y"],
        config_dir,
        cwd,
      )
      installed_plugin = true
      outcome = "installed"
    }
    if !setup_plugin_present(claude, config_dir, cwd) {
      raise SetupError("plugin did not appear in plugin list after upgrade")
    }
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
      if added_market {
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
      outcome = "rolled-back"
    }
  }
  { id, ok, outcome, steps, error, }
}

///|
fn upgrade_codex(dry_run : Bool) -> UpgradeAgentResult {
  let id = "codex"
  let steps : Array[String] = []
  let codex = @exec.which("codex")
  if codex == "" {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "codex not found on PATH",
    }
  }
  let cwd = upgrade_source_root()
  if cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/.claude-plugin/marketplace.json"),
    ) ==
    0 ||
    cm_cli_file_exists_raw(
      @utf8.encode(cwd + "/hosts/claude-code/.codex-plugin/plugin.json"),
    ) ==
    0 {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "run upgrade from the repository root with .claude-plugin/marketplace.json and hosts/claude-code/.codex-plugin/plugin.json",
    }
  }
  let codex_home = setup_codex_home()
  let cleanup = setup_codex_cleanup_plan(codex_home) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  if migrate_cleanup_total(cleanup) > 0 {
    return {
      id,
      ok: false,
      outcome: "legacy-entries",
      steps,
      error: "legacy context-mode hook/MCP entries found; run context-moon migrate --agents codex --yes first",
    }
  }
  let market_path = setup_codex_marketplace_path(codex, codex_home, cwd) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  match market_path {
    Some(path) if setup_norm_path(path) != setup_norm_path(cwd) =>
      return {
        id,
        ok: false,
        outcome: "failed",
        steps,
        error: "existing marketplace context-mode points to " +
        path +
        "; run context-moon migrate --agents codex --yes first",
      }
    _ => ()
  }
  let state = setup_codex_plugin_state(codex, codex_home, cwd) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  if state.present &&
    setup_norm_path(state.source) != setup_codex_expected_source(cwd) {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "installed context-mode plugin source is " +
      state.source +
      "; run context-moon migrate --agents codex --yes first",
    }
  }
  let need_market = market_path is None
  let action = if state.present { "update" } else { "install" }
  if need_market {
    steps.push("marketplace add: " + cwd)
  }
  steps.push("plugin " + action + ": context-mode@context-mode")
  if dry_run {
    return { id, ok: true, outcome: "preview", steps, error: "", }
  }
  let backup = setup_backup_paths([
    codex_home + "/config.toml",
    codex_home + "/hooks.json",
    codex_home + "/plugins/installed_plugins.json",
  ])
  let mut added_market = false
  let mut installed_plugin = false
  let mut outcome = "failed"
  let mut ok = false
  let mut error = ""
  try {
    if need_market {
      let _ = setup_codex_ok(
        codex,
        ["plugin", "marketplace", "add", cwd, "--json"],
        codex_home,
        cwd,
      )
      added_market = true
    }
    let _ = setup_codex_ok(
      codex,
      ["plugin", "add", "context-mode@context-mode", "--json"],
      codex_home,
      cwd,
    )
    if !state.present {
      installed_plugin = true
    }
    outcome = if state.present { "updated" } else { "installed" }
    let _ = setup_codex_verify(codex, codex_home, cwd)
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
      if added_market {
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
  { id, ok, outcome, steps, error, }
}

///|
fn upgrade_dsh(profile : String, dry_run : Bool) -> UpgradeAgentResult {
  let id = "dsh"
  let steps : Array[String] = []
  let dsh = setup_find_dsh()
  if dsh == "" {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "dsh not found on PATH",
    }
  }
  let cwd = upgrade_source_root()
  let dsh_home = setup_dsh_home()
  let profile_dir = dsh_home + "/profiles/" + profile
  if !@exec.path_exists(profile_dir) {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "DSH profile \"" +
      profile +
      "\" does not exist under " +
      dsh_home +
      "/profiles",
    }
  }
  let state = setup_dsh_state(profile_dir) catch {
    SetupError(m) =>
      return { id, ok: false, outcome: "failed", steps, error: m, }
  }
  if state.legacy_provider {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "dsh-context-enhance is an independent provider route; disable or remove it manually",
    }
  }
  if state.legacy_context_mode {
    return {
      id,
      ok: false,
      outcome: "legacy-entries",
      steps,
      error: "legacy context-mode dependency/bundle exists in profile " +
      profile +
      "; run context-moon migrate --agents dsh --profile " +
      profile +
      " --yes first",
    }
  }
  let plugin_path = cwd + "/hosts/dsh"
  if cm_cli_file_exists_raw(@utf8.encode(plugin_path + "/package.json")) == 0 {
    return {
      id,
      ok: false,
      outcome: "failed",
      steps,
      error: "DSH plugin package is missing at hosts/dsh/package.json",
    }
  }
  let action = if state.dependency && state.bundle {
    "update"
  } else {
    "install"
  }
  steps.push("dsh plugin " + action + ": @context-moon/dsh-plugin")
  if dry_run {
    return { id, ok: true, outcome: "preview", steps, error: "", }
  }
  let backup = setup_dsh_backup(profile_dir)
  let was_installed = state.dependency && state.bundle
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
    let after = setup_dsh_state(profile_dir)
    if !after.dependency || !after.bundle {
      raise SetupError(
        "@context-moon/dsh-plugin is not registered after upgrade",
      )
    }
    outcome = if was_installed { "updated" } else { "installed" }
    ok = true
  } catch {
    SetupError(m) => {
      error = m
      if !was_installed {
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
  { id, ok, outcome, steps, error, }
}

///|
fn upgrade_report(
  opts : UpgradeOptions,
  results : Array[UpgradeAgentResult],
  outcome : String,
  ok : Bool,
  dry_run : Bool,
) -> Unit {
  if opts.json {
    let agent_json : Array[Json] = []
    for result in results {
      let step_json : Array[Json] = []
      for step in result.steps {
        step_json.push(Json::string(step))
      }
      agent_json.push(
        json_obj([
          ("id", Json::string(result.id)),
          ("ok", Json::boolean(result.ok)),
          ("outcome", Json::string(result.outcome)),
          ("steps", Json::array(step_json)),
          ("error", Json::string(result.error)),
        ]),
      )
    }
    let tag_json = match opts.tag {
      Some(tag) => Json::string(tag)
      None => Json::null()
    }
    println(
      json_obj([
        ("command", Json::string("upgrade")),
        ("version", Json::string(VERSION)),
        ("dryRun", Json::boolean(dry_run)),
        ("ok", Json::boolean(ok)),
        ("outcome", Json::string(outcome)),
        ("tag", tag_json),
        ("agents", Json::array(agent_json)),
        ("error", Json::string("")),
      ]).stringify(),
    )
  } else {
    if results.length() == 0 {
      println("upgrade: no supported agents detected")
    } else {
      println(
        "upgrade " +
        (if dry_run { "preview" } else { "apply" }) +
        " (" +
        outcome +
        "): " +
        results.length().to_string() +
        " agent(s)",
      )
      for result in results {
        println("  [" + result.id + "] " + result.outcome)
        for step in result.steps {
          println("    " + step)
        }
        if result.error != "" {
          println("    error: " + result.error)
        }
      }
    }
    match opts.tag {
      Some(tag) =>
        println(
          "tag " +
          tag +
          " accepted for compatibility; no package download is performed",
        )
      None => ()
    }
  }
}

///|
pub fn run_upgrade(args : Array[String]) -> Int32 {
  let opts = upgrade_parse_args(args) catch {
    SetupError(m) => {
      eprintln("upgrade: " + m)
      eprintln(upgrade_usage())
      return 2
    }
  }
  if opts.help {
    println(upgrade_usage())
    return 0
  }
  let agents = upgrade_select_agents(opts) catch {
    SetupError(m) => {
      eprintln("upgrade: " + m)
      return 2
    }
  }
  if agents.length() == 0 {
    upgrade_report(opts, [], "no-agents", true, true)
    return 0
  }
  let preview = opts.dry_run || !opts.yes
  let results : Array[UpgradeAgentResult] = []
  for agent in agents {
    let result = match agent {
      "claude-code" => upgrade_claude(preview)
      "codex" => upgrade_codex(preview)
      "dsh" =>
        match opts.profile {
          Some(profile) => upgrade_dsh(profile, preview)
          None =>
            {
              id: "dsh",
              ok: false,
              outcome: "failed",
              steps: [],
              error: "--agents dsh requires --profile <name>",
            }
        }
      _ =>
        {
          id: agent,
          ok: false,
          outcome: "failed",
          steps: [],
          error: "unsupported agent",
        }
    }
    results.push(result)
  }
  let mut all_ok = true
  for result in results {
    if !result.ok {
      all_ok = false
    }
  }
  let outcome = if preview {
    "preview"
  } else if all_ok {
    "upgraded"
  } else {
    "failed"
  }
  upgrade_report(opts, results, outcome, all_ok, preview)
  if !preview && !all_ok {
    return 1
  }
  if !opts.dry_run && !opts.yes {
    eprintln("upgrade: rerun with --yes to apply")
    return 2
  }
  0
}
