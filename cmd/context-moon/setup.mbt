///|
#borrow(path)
extern "c" fn cm_cli_read_file_raw(path : Bytes) -> Bytes = "cm_cli_read_file"

///|
#borrow(path)
extern "c" fn cm_cli_list_dir_raw(path : Bytes) -> Bytes = "cm_cli_list_dir"

///|
pub suberror SetupError {
  SetupError(String)
}

///|
priv struct HostConfig {
  path : String
  current : Bool
  legacy : Bool
  mentions : Bool
}

///|
priv struct HostInfo {
  id : String
  hooks : String
  install_mode : String
  detected : Bool
  current : Bool
  legacy : Bool
  configs : Array[HostConfig]
}

///|
priv struct HostSpec {
  id : String
  hooks : String
  install_mode : String
  detect_dir : String
  paths : Array[String]
}

///|
priv struct SetupOptions {
  list : Bool
  dry_run : Bool
  repair : Bool
  remove : Bool
  yes : Bool
  json : Bool
  help : Bool
  agents : Array[String]?
  profile : String?
  print_agent : String?
}

///|
fn setup_home() -> String {
  match @env.get_env_var("CONTEXT_MOON_SETUP_HOME") {
    Some(v) if v != "" => return v
    _ => ()
  }
  match @env.get_env_var("USERPROFILE") {
    Some(v) if v != "" => return v
    _ => ()
  }
  match @env.get_env_var("HOME") {
    Some(v) if v != "" => return v
    _ => ()
  }
  "."
}

///|
fn setup_claude_config_dir() -> String {
  match @env.get_env_var("CLAUDE_CONFIG_DIR") {
    Some(v) if v != "" => v
    _ => setup_home() + "/.claude"
  }
}

///|
fn setup_codex_home() -> String {
  match @env.get_env_var("CODEX_HOME") {
    Some(v) if v != "" => v
    _ => setup_home() + "/.codex"
  }
}

///|
fn setup_dsh_home() -> String {
  match @env.get_env_var("DSH_HOME") {
    Some(v) if v != "" => v
    _ => setup_home() + "/.dsh"
  }
}

///|
fn setup_valid_profile_name(name : String) -> Bool {
  name != "" &&
  name != "." &&
  name != ".." &&
  !name.contains("/") &&
  !name.contains("\\") &&
  !name.contains(":") &&
  !name.contains("..")
}

///|
fn setup_known_ids() -> Array[String] {
  ["claude-code", "codex", "pi", "dsh"]
}

///|
fn setup_list_dir(path : String) -> Array[String] {
  let out : Array[String] = []
  for
    line in @utf8.decode_lossy(cm_cli_list_dir_raw(@utf8.encode(path))).split(
      "\n",
    ) {
    let name = line.trim().to_owned()
    if name != "" {
      out.push(name)
    }
  }
  out
}

///|
fn setup_specs(home : String) -> Array[HostSpec] {
  let claude_dir = setup_claude_config_dir()
  let custom_claude_dir = match @env.get_env_var("CLAUDE_CONFIG_DIR") {
    Some(v) if v != "" => true
    _ => false
  }
  let claude : Array[String] = if custom_claude_dir {
    [
      claude_dir + "/.claude.json",
      claude_dir + "/settings.json",
      claude_dir + "/plugins/installed_plugins.json",
    ]
  } else {
    [
      home + "/.claude.json",
      home + "/.claude/settings.json",
      home + "/.claude/plugins/installed_plugins.json",
    ]
  }
  let codex_dir = setup_codex_home()
  let codex : Array[String] = [
    codex_dir + "/config.toml",
    codex_dir + "/hooks.json",
    codex_dir + "/plugins/installed_plugins.json",
  ]
  let pi : Array[String] = [
    home + "/.pi/agent/settings.json",
    home + "/.pi/settings.json",
    home + "/.pi/agent/packages.json",
    home + "/.pi/agent/packages/context-mode/package.json",
    home + "/.pi/agent/packages/context-moon/package.json",
  ]
  let dsh_home = setup_dsh_home()
  let dsh : Array[String] = []
  let profiles = dsh_home + "/profiles"
  for name in setup_list_dir(profiles) {
    let base = profiles + "/" + name
    dsh.push(base + "/package.json")
    dsh.push(base + "/cordis.patch.yml")
    dsh.push(base + "/cordis.yml")
  }
  [
    {
      id: "claude-code",
      hooks: "package",
      install_mode: "marketplace",
      detect_dir: claude_dir,
      paths: claude,
    },
    {
      id: "codex",
      hooks: "home-file",
      install_mode: "config-mcp",
      detect_dir: codex_dir,
      paths: codex,
    },
    {
      id: "pi",
      hooks: "in-process",
      install_mode: "in-process",
      detect_dir: home + "/.pi",
      paths: pi,
    },
    {
      id: "dsh",
      hooks: "bundle",
      install_mode: "dsh-bundle",
      detect_dir: dsh_home,
      paths: dsh,
    },
  ]
}

///|
fn setup_scan_host(spec : HostSpec) -> HostInfo {
  let configs : Array[HostConfig] = []
  let mut current = false
  let mut legacy = false
  for path in spec.paths {
    if cm_cli_file_exists_raw(@utf8.encode(path)) != 0 {
      let text = @utf8.decode_lossy(cm_cli_read_file_raw(@utf8.encode(path))).to_lower()
      let has_current = text.contains("context-moon")
      let mentions = text.contains("context-mode")
      let has_legacy = mentions && !has_current
      if has_current {
        current = true
      }
      if has_legacy {
        legacy = true
      }
      configs.push({ path, current: has_current, legacy: has_legacy, mentions, })
    }
  }
  let detected = configs.length() > 0 ||
    (spec.detect_dir != "" && @exec.path_exists(spec.detect_dir))
  {
    id: spec.id,
    hooks: spec.hooks,
    install_mode: spec.install_mode,
    detected,
    current,
    legacy,
    configs,
  }
}

///|
fn setup_detect(agents : Array[String]?) -> Array[HostInfo] {
  let home = setup_home()
  let specs = setup_specs(home)
  let out : Array[HostInfo] = []
  for spec in specs {
    let selected = match agents {
      None => true
      Some(ids) => ids.contains(spec.id)
    }
    if selected {
      out.push(setup_scan_host(spec))
    }
  }
  out
}

///|
fn setup_pad(text : String, width : Int32) -> String {
  let mut out = text
  while out.length() < width {
    out += " "
  }
  out
}

///|
fn setup_yes_no(value : Bool) -> String {
  if value {
    "yes"
  } else {
    "no"
  }
}

///|
fn setup_print_hosts(infos : Array[HostInfo], show_configs : Bool) -> Unit {
  println(
    setup_pad("AGENT", 14) +
    setup_pad("HOOKS", 12) +
    setup_pad("FOUND", 11) +
    setup_pad("CURRENT", 10) +
    setup_pad("LEGACY", 9) +
    "INSTALL",
  )
  for info in infos {
    println(
      setup_pad(info.id, 14) +
      setup_pad(info.hooks, 12) +
      setup_pad(if info.detected { "detected" } else { "-" }, 11) +
      setup_pad(setup_yes_no(info.current), 10) +
      setup_pad(setup_yes_no(info.legacy), 9) +
      info.install_mode,
    )
    if show_configs {
      if info.configs.length() == 0 {
        println("    (no config files)")
      }
      for c in info.configs {
        println(
          "    " +
          c.path +
          " current=" +
          setup_yes_no(c.current) +
          " legacy=" +
          setup_yes_no(c.legacy) +
          " mentions=" +
          setup_yes_no(c.mentions),
        )
      }
    }
  }
}

///|
fn setup_list_json(infos : Array[HostInfo]) -> Json {
  let agents : Array[Json] = []
  for info in infos {
    agents.push(
      json_obj([
        ("id", Json::string(info.id)),
        ("hooks", Json::string(info.hooks)),
        ("installMode", Json::string(info.install_mode)),
        ("detected", Json::boolean(info.detected)),
      ]),
    )
  }
  json_obj([("agents", Json::array(agents))])
}

///|
fn setup_dry_run_json(infos : Array[HostInfo]) -> Json {
  let agents : Array[Json] = []
  for info in infos {
    let configs : Array[Json] = []
    for c in info.configs {
      configs.push(
        json_obj([
          ("path", Json::string(c.path)),
          ("current", Json::boolean(c.current)),
          ("legacy", Json::boolean(c.legacy)),
          ("mentionsContextMode", Json::boolean(c.mentions)),
        ]),
      )
    }
    let planned = if info.legacy {
      "inspect and replace old context-mode entries (apply not implemented)"
    } else if info.current {
      "context-moon entries present; no change"
    } else if info.detected {
      "no context-mode entry detected; no change"
    } else {
      "not detected; no change"
    }
    agents.push(
      json_obj([
        ("id", Json::string(info.id)),
        ("hooks", Json::string(info.hooks)),
        ("installMode", Json::string(info.install_mode)),
        ("detected", Json::boolean(info.detected)),
        ("current", Json::boolean(info.current)),
        ("legacy", Json::boolean(info.legacy)),
        ("planned", Json::string(planned)),
        ("configs", Json::array(configs)),
      ]),
    )
  }
  let changes : Array[Json] = []
  json_obj([
    ("command", Json::string("setup")),
    ("dryRun", Json::boolean(true)),
    ("readOnly", Json::boolean(true)),
    ("exitCode", Json::number(0.0)),
    ("agents", Json::array(agents)),
    ("changes", Json::array(changes)),
  ])
}

///|
fn setup_usage() -> String {
  [
    "usage: context-moon setup --list [--json] [--agents <ids>]", "       context-moon setup --dry-run [--json] [--agents <ids>]",
    "       context-moon setup --repair --agents claude-code --yes [--json]", "       context-moon setup --repair --agents codex --yes [--json]",
    "       context-moon setup --repair --agents dsh --profile <name> --yes [--json]",
    "       context-moon setup --remove --agents claude-code --yes [--json]", "       context-moon setup --remove --agents codex --yes [--json]",
    "       context-moon setup --remove --agents dsh --profile <name> --yes [--json]",
    "", "Read-only host detection:", "  --list        list the first-class hosts and whether each is detected",
    "  --dry-run     scan host config files and report context-moon/context-mode entries",
    "  --json        emit machine-readable JSON", "  --agents <ids> claude-code, codex, pi, dsh (comma-separated)",
    "  --profile <name> target DSH profile (required for DSH apply/remove)", "  --print <id>  print manual setup for one agent; change nothing",
    "", "Apply/remove (run from the repository root):", "  --repair      install the local plugin/bundle for the selected agent",
    "  --remove      remove the local plugin/bundle for the selected agent", "  --yes         confirm apply/remove (required in this build)",
    "", "Claude Code and Codex use the local marketplace/plugin route; DSH installs the",
    "local @context-moon/dsh-plugin bundle into an existing --profile. Pi remains read-only.",
  ].join("\n")
}

///|
fn setup_parse_args(args : Array[String]) -> SetupOptions raise SetupError {
  let mut list = false
  let mut dry_run = false
  let mut repair = false
  let mut remove = false
  let mut yes = false
  let mut json = false
  let mut help = false
  let mut agents : Array[String]? = None
  let mut profile : String? = None
  let mut print_agent : String? = None
  let mut i = 2
  while i < args.length() {
    let arg = args[i]
    if arg == "--list" {
      list = true
    } else if arg == "--dry-run" {
      dry_run = true
    } else if arg == "--repair" || arg == "--apply" {
      repair = true
    } else if arg == "--remove" {
      remove = true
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
    } else if arg == "--print" {
      if i + 1 >= args.length() {
        raise SetupError("--print requires an agent id")
      }
      i += 1
      let id = args[i].trim().to_owned()
      if !setup_known_ids().contains(id) {
        raise SetupError("unknown agent: " + id)
      }
      print_agent = Some(id)
    } else if arg.has_prefix("--print=") {
      let id = arg.substring(start=8).trim().to_owned()
      if !setup_known_ids().contains(id) {
        raise SetupError("unknown agent: " + id)
      }
      print_agent = Some(id)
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
    return {
      list,
      dry_run,
      repair,
      remove,
      yes,
      json,
      help,
      agents,
      profile,
      print_agent,
    }
  }
  let mode_count = (if list { 1 } else { 0 }) +
    (if dry_run { 1 } else { 0 }) +
    (if repair { 1 } else { 0 }) +
    (if remove { 1 } else { 0 }) +
    (if print_agent is Some(_) { 1 } else { 0 })
  if mode_count > 1 {
    raise SetupError(
      "choose exactly one of --list, --dry-run, --repair, --remove or --print",
    )
  }
  if mode_count == 0 {
    raise SetupError("use --list, --dry-run, --repair, --remove or --print")
  }
  if print_agent is Some(id) {
    if agents is Some(_) {
      raise SetupError("--print cannot be used with --agents")
    }
    if profile is Some(_) && id != "dsh" {
      raise SetupError("--profile is only valid with --print dsh")
    }
    return {
      list,
      dry_run,
      repair,
      remove,
      yes,
      json,
      help,
      agents,
      profile,
      print_agent,
    }
  }
  if repair || remove {
    if !yes {
      raise SetupError("setup apply/remove requires --yes in this build")
    }
    let selected = match agents {
      Some(ids) => ids
      None =>
        raise SetupError(
          "setup apply/remove requires --agents claude-code, codex or dsh",
        )
    }
    if selected.length() != 1 {
      raise SetupError("setup apply/remove requires exactly one agent")
    }
    let agent = selected[0]
    if agent != "claude-code" && agent != "codex" && agent != "dsh" {
      raise SetupError(
        "setup apply/remove currently supports only claude-code, codex or dsh",
      )
    }
    if agent == "dsh" && profile is None {
      raise SetupError("setup --agents dsh requires --profile <name>")
    }
    if agent != "dsh" && profile is Some(_) {
      raise SetupError("--profile is only valid with --agents dsh")
    }
  }
  {
    list,
    dry_run,
    repair,
    remove,
    yes,
    json,
    help,
    agents,
    profile,
    print_agent,
  }
}

///|
pub fn run_setup(args : Array[String]) -> Int32 {
  let opts = setup_parse_args(args) catch {
    SetupError(m) => {
      eprintln("setup: " + m)
      eprintln(setup_usage())
      return 2
    }
  }
  if opts.help {
    println(setup_usage())
    return 0
  }
  if opts.print_agent is Some(agent) {
    return setup_print_manual(agent, opts.profile, opts.json)
  }
  if opts.repair {
    let agent = setup_single_agent(opts.agents)
    return match agent {
      "claude-code" => setup_claude_apply(opts.json)
      "codex" => setup_codex_apply(opts.json)
      "dsh" =>
        match opts.profile {
          Some(profile) => setup_dsh_apply(profile, opts.json)
          None => {
            eprintln("setup: --agents dsh requires --profile <name>")
            2
          }
        }
      _ => 2
    }
  }
  if opts.remove {
    let agent = setup_single_agent(opts.agents)
    return match agent {
      "claude-code" => setup_claude_remove(opts.json)
      "codex" => setup_codex_remove(opts.json)
      "dsh" =>
        match opts.profile {
          Some(profile) => setup_dsh_remove(profile, opts.json)
          None => {
            eprintln("setup: --agents dsh requires --profile <name>")
            2
          }
        }
      _ => 2
    }
  }
  let infos = setup_detect(opts.agents)
  if opts.list {
    if opts.json {
      println(setup_list_json(infos).stringify())
    } else {
      setup_print_hosts(infos, false)
    }
    return 0
  }
  if opts.dry_run {
    if opts.json {
      println(setup_dry_run_json(infos).stringify())
    } else {
      println("setup dry-run (read-only; no files will be changed)")
      setup_print_hosts(infos, true)
      println("changes: none (read-only)")
    }
    return 0
  }
  eprintln("setup: unsupported mode")
  2
}

///|
fn setup_single_agent(agents : Array[String]?) -> String {
  match agents {
    Some(ids) if ids.length() == 1 => ids[0]
    _ => ""
  }
}
