///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
/// Entry point shared by both executable names (`context-moon.exe` and the
/// `context-mode.exe` copy); behavior does not depend on the file name.
async fn main {
  let args = @env.args()
  if args.length() <= 1 && !stdin_is_tty() {
    let code = run_mcp(args)
    if code != 0 {
      exit(code)
    }
    return
  }
  if args.length() > 1 {
    match args[1] {
      "daemon"
      | "server"
      | "mcp"
      | "hook"
      | "doctor"
      | "setup"
      | "migrate"
      | "upgrade"
      | "tool"
      | "tools"
      | "__exec-worker"
      | "__exec-reaper" => {
        let code = run_extra(args)
        if code != 0 {
          exit(code)
        }
        return
      }
      _ => ()
    }
  }
  let outcome = evaluate(args)
  if outcome.stdout != "" {
    println(outcome.stdout)
  }
  if outcome.stderr != "" {
    eprintln(outcome.stderr)
  }
  if outcome.code != 0 {
    exit(outcome.code)
  }
}
