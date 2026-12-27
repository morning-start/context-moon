// Auto-start helpers: detached child process and platform argument quoting.

///|
/// Quote one argument for the current platform's suffix syntax. Used to build
/// `command_line_suffix` for `spawn_detached`.
pub fn quote_arg(arg : String) -> String {
  if is_windows() {
    windows_quote_arg(arg)
  } else {
    posix_quote_arg(arg)
  }
}

///|
fn windows_quote_arg(arg : String) -> String {
  if arg == "" {
    return "\"\""
  }
  if windows_arg_needs_quotes(arg) {
    let sb = StringBuilder()
    sb.write_char('"')
    let mut slashes = 0
    for ch in arg {
      if ch == '\\' {
        slashes += 1
      } else if ch == '"' {
        for _i in 0..<(slashes * 2 + 1) {
          sb.write_char('\\')
        }
        sb.write_char('"')
        slashes = 0
      } else {
        for _i in 0..<slashes {
          sb.write_char('\\')
        }
        sb.write_char(ch)
        slashes = 0
      }
    }
    for _i in 0..<(slashes * 2) {
      sb.write_char('\\')
    }
    sb.write_char('"')
    sb.to_string()
  } else {
    arg
  }
}

///|
fn windows_arg_needs_quotes(arg : String) -> Bool {
  for ch in arg {
    if ch == ' ' || ch == '\t' || ch == '"' || ch == '\n' || ch == '\r' {
      return true
    }
  }
  false
}

///|
/// POSIX shell-style single-quote escaping. `spawn_detached` parses this
/// without starting a shell; it does not expand variables or globs.
fn posix_quote_arg(arg : String) -> String {
  if arg == "" {
    return "''"
  }
  let mut needs_quotes = false
  for ch in arg {
    let c = ch.to_int()
    let safe = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c == 64 ||
      c == 37 ||
      c == 43 ||
      c == 61 ||
      c == 58 ||
      c == 44 ||
      c == 46 ||
      c == 47 ||
      c == 45
    if !safe {
      needs_quotes = true
      break
    }
  }
  if !needs_quotes {
    return arg
  }
  let sb = StringBuilder()
  sb.write_char('\'')
  for ch in arg {
    if ch == '\'' {
      sb.write_string("'\\''")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('\'')
  sb.to_string()
}

///|
/// Start `exe_path` as a detached child process and return immediately with 0.
///
/// On Windows this creates no console, inherits no standard handles, and uses a
/// new process group (`CreateProcessW`). On POSIX it double-forks, calls
/// `setsid`, redirects stdio to `/dev/null`, and executes without a shell.
///
/// `command_line_suffix` is parsed as arguments on both platforms. Build it
/// with `quote_arg` for every argument that can contain spaces or quotes. No
/// shell expands the suffix. The child inherits this process's environment.
/// On failure raises `IpcError`.
pub fn spawn_detached(
  exe_path : String,
  command_line_suffix : String,
) -> Int32 raise IpcError {
  let rc = cm_ipc_spawn_detached_raw(
    @utf8.encode(exe_path),
    @utf8.encode(command_line_suffix),
  )
  guard rc == 0 else {
    raise IpcError(
      "ipc spawn_detached '" + exe_path + "' failed: " + error_detail(rc),
    )
  }
  0
}
