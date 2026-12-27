///|
fn setup_print_quote(value : String) -> String {
  if value == "" ||
    value.contains(" ") ||
    value.contains("\t") ||
    value.contains("\"") {
    "\"" + value.replace_all(old="\"", new="\\\"") + "\""
  } else {
    value
  }
}

///|
fn setup_print_manual(
  agent : String,
  profile : String?,
  as_json : Bool,
) -> Int32 {
  let cwd = current_dir()
  let steps : Array[Array[String]] = []
  match agent {
    "claude-code" => {
      steps.push(["claude", "plugin", "marketplace", "add", cwd])
      steps.push(["claude", "plugin", "install", "context-mode@context-mode"])
    }
    "codex" => {
      steps.push(["codex", "plugin", "marketplace", "add", cwd])
      steps.push(["codex", "plugin", "add", "context-mode@context-mode"])
    }
    "dsh" => {
      let name = match profile {
        Some(value) => value
        None => "<profile>"
      }
      steps.push(["dsh", "plugin", "--profile", name, "add", cwd + "/hosts/dsh"])
    }
    "pi" => steps.push(["pi", "install", cwd + "/hosts/pi"])
    _ => {
      if as_json {
        println(
          json_obj([
            ("command", Json::string("setup")),
            ("print", Json::null()),
            ("error", Json::string("unknown agent: " + agent)),
          ]).stringify(),
        )
      } else {
        eprintln("setup --print: unknown agent: " + agent)
      }
      return 2
    }
  }
  let verify = "context-moon setup --dry-run --agents " + agent
  if as_json {
    let step_json : Array[Json] = []
    for argv in steps {
      let args_json : Array[Json] = []
      for arg in argv {
        args_json.push(Json::string(arg))
      }
      step_json.push(
        json_obj([
          ("kind", Json::string("run")),
          ("argv", Json::array(args_json)),
        ]),
      )
    }
    println(
      json_obj([
        ("command", Json::string("setup")),
        (
          "print",
          json_obj([
            ("agent", Json::string(agent)),
            ("steps", Json::array(step_json)),
            ("verify", Json::string(verify)),
          ]),
        ),
      ]).stringify(),
    )
  } else {
    println("Manual setup for " + agent + ". Run:")
    println("")
    for argv in steps {
      let parts : Array[String] = []
      for arg in argv {
        parts.push(setup_print_quote(arg))
      }
      println(parts.join(" "))
    }
    println("")
    if agent == "dsh" && profile is None {
      println("Replace <profile> with an existing DSH profile name.")
    }
    println("Then restart the agent and check it: " + verify)
  }
  0
}
