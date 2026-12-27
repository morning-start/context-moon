///|
/// Version reported by `--version`, `-v`, and `version`.
/// M0 keeps the project version (see moon.mod) as a local constant; a shared
/// version source arrives with the real CLI package.
const VERSION : String = "0.1.0"

///|
/// Canonical name used in help/version text. `context-mode` intentionally
/// prints the same text so both executable names behave identically.
const PROGRAM_NAME : String = "context-moon"

///|
/// Exit codes follow docs/CONTRACTS.md: 0 success, 2 usage error.
const EXIT_OK : Int32 = 0

///|
const EXIT_USAGE : Int32 = 2

///|
enum Command {
  Help
  Version
  InvokedName
  Unknown(String)
}

///|
struct Outcome {
  code : Int32
  stdout : String
  stderr : String
}

///|
/// Parse argv (including argv[0]). Today the CLI accepts at most one
/// argument; a known flag followed by anything else is a usage error.
fn parse_args(args : Array[String]) -> Command {
  if args.length() <= 1 {
    return Help
  }
  let first = args[1]
  let extra = if args.length() > 2 { Some(args[2]) } else { None }
  match first {
    "-h" | "--help" | "help" =>
      match extra {
        None => Help
        Some(arg) => Unknown(arg)
      }
    "-v" | "--version" | "version" =>
      match extra {
        None => Version
        Some(arg) => Unknown(arg)
      }
    "--invoked-name" =>
      match extra {
        None => InvokedName
        Some(arg) => Unknown(arg)
      }
    _ => Unknown(first)
  }
}

///|
fn help_text() -> String {
  [
    PROGRAM_NAME + " " + VERSION + " - Context Mode-compatible CLI (M0 entry)",
    "",
    "usage: " + PROGRAM_NAME + " [command | option]",
    "",
    "commands:",
    "  help              show this help and exit",
    "  version           print the version and exit",
    "  setup             read-only host detection (see setup --help)",
    "  migrate           explicitly replace an old context-mode install (see migrate --help)",
    "  upgrade           refresh this project's host install from local source (see upgrade --help)",
    "",
    "options:",
    "  -h, --help        show this help and exit",
    "  -v, --version     print the version and exit",
    "  --invoked-name    print the name this executable was invoked as (diagnostic)",
    "",
    "Both `context-moon` and `context-mode` run this same program.",
  ].join("\n")
}

///|
fn version_text() -> String {
  PROGRAM_NAME + " " + VERSION
}

///|
fn error_text(arg : String) -> String {
  "error: unknown argument '" + arg + "'\n\n" + help_text()
}

///|
/// Basename of argv[0] with a trailing `.exe` removed, so the diagnostic
/// shows `context-moon` / `context-mode` regardless of the current directory.
fn executable_name(argv0 : String) -> String {
  let normalized = argv0.replace_all(old="\\", new="/")
  let mut base = ""
  for part in normalized.split("/") {
    base = part.to_owned()
  }
  if base.to_lower().has_suffix(".exe") && base.length() > 4 {
    match base.get_view(end=base.length() - 4) {
      Some(stem) => stem.to_owned()
      None => base
    }
  } else {
    base
  }
}

///|
fn invoked_name_text(args : Array[String]) -> String {
  let argv0 = if args.length() > 0 { args[0] } else { "" }
  "invoked-path: " + argv0 + "\ninvoked-name: " + executable_name(argv0)
}

///|
/// Pure command evaluation: turns argv into exit code + output streams.
/// Keeping I/O in main makes the CLI logic directly testable.
fn evaluate(args : Array[String]) -> Outcome {
  match parse_args(args) {
    Help => { code: EXIT_OK, stdout: help_text(), stderr: "", }
    Version => { code: EXIT_OK, stdout: version_text(), stderr: "", }
    InvokedName =>
      { code: EXIT_OK, stdout: invoked_name_text(args), stderr: "", }
    Unknown(arg) => { code: EXIT_USAGE, stdout: "", stderr: error_text(arg), }
  }
}
