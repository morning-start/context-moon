// Auto-start helpers: detached child process and Windows argument quoting.

///|
/// Quote one argument so the Microsoft C runtime parses it back as a single
/// argv element (used to build `command_line_suffix` for `spawn_detached`).
pub fn quote_arg(arg : String) -> String {
  if arg == "" {
    return "\"\""
  }
  if arg_needs_quotes(arg) {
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
fn arg_needs_quotes(arg : String) -> Bool {
  for ch in arg {
    if ch == ' ' || ch == '\t' || ch == '"' || ch == '\n' || ch == '\r' {
      return true
    }
  }
  false
}

///|
/// Start `exe_path` as a detached child process (no console, no inherited
/// standard handles, new process group) and return immediately with 0.
///
/// `command_line_suffix` is appended verbatim after the quoted executable
/// path and passed directly to `CreateProcessW` (no shell). Build it with
/// `quote_arg` for every argument that can contain spaces or quotes. The
/// child inherits this process's environment. On failure raises `IpcError`.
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
      "ipc spawn_detached '" + exe_path + "' failed: " + win32_detail(rc),
    )
  }
  0
}
