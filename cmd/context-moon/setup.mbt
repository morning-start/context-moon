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
  let codex : Array[String] = [
    home + "/.codex/config.toml",
    home + "/.codex/hooks.json",
    home + "/.codex/plugins/installed_plugins.json",
  ]
  let pi : Array[String] = [
    home + "/.pi/agent/settings.json",
    home + "/.pi/settings.json",
    home + "/.pi/agent/packages.json",
    home + "/.pi/agent/packages/context-mode/package.json",
    home + "/.pi/agent/packages/context-moon/package.json",
  ]
  let dsh : Array[String] = []
  let profiles = home + "/.dsh/profiles"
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
      detect_dir: home + "/.codex",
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
      detect_dir: home + "/.dsh",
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
    "usage: context-moon setup --list [--json] [--agents <ids>]",
    "       context-moon setup --dry-run [--json] [--agents <ids>]",
    "       context-moon setup --repair --agents claude-code --yes [--json]",
    "       context-moon setup --remove --agents claude-code --yes [--json]",
    "",
    "Read-only host detection:",
    "  --list        list the first-class hosts and whether each is detected",
    "  --dry-run     scan host config files and report context-moon/context-mode entries",
    "  --json        emit machine-readable JSON",
    "  --agents <ids> claude-code, codex, pi, dsh (comma-separated)",
    "",
    "Claude Code apply (run from the repository root):",
    "  --repair      install context-mode@context-mode from the local marketplace",
    "  --remove      uninstall context-mode and remove the local marketplace",
    "  --yes         confirm apply/remove (required in this build)",
    "",
    "Only Claude Code apply/remove is implemented; other hosts support --list/--dry-run.",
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
    return { list, dry_run, repair, remove, yes, json, help, agents, }
  }
  let mode_count = (if list { 1 } else { 0 }) +
    (if dry_run { 1 } else { 0 }) +
    (if repair { 1 } else { 0 }) +
    (if remove { 1 } else { 0 })
  if mode_count > 1 {
    raise SetupError(
      "choose exactly one of --list, --dry-run, --repair or --remove",
    )
  }
  if mode_count == 0 {
    raise SetupError("use --list, --dry-run, --repair or --remove")
  }
  if repair || remove {
    if !yes {
      raise SetupError("setup apply/remove requires --yes in this build")
    }
    let selected = match agents {
      Some(ids) => ids
      None =>
        raise SetupError(
          "setup apply/remove requires --agents claude-code",
        )
    }
    if selected.length() != 1 || selected[0] != "claude-code" {
      raise SetupError(
        "setup apply/remove currently supports only --agents claude-code",
      )
    }
  }
  { list, dry_run, repair, remove, yes, json, help, agents, }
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
  if opts.repair {
    return setup_claude_apply(opts.json)
  }
  if opts.remove {
    return setup_claude_remove(opts.json)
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
