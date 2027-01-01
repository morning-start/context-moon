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
fn is_suffix_space(b : Byte) -> Bool {
  b == b' ' || b == b'\t' || b == b'\n' || b == b'\r'
}

///|
/// Split a command suffix using POSIX shell word rules for quoting and
/// backslash escapes. This is not a full shell: no expansion, globbing,
/// redirection, or operators are interpreted.
fn parse_command_line_suffix(suffix : String) -> Array[String] raise IpcError {
  let bytes = @utf8.encode(suffix)
  let n = bytes.length()
  let args : Array[String] = []
  let mut i = 0
  while i < n {
    while i < n && is_suffix_space(bytes.at(i)) {
      i += 1
    }
    if i >= n {
      break
    }
    let word : Array[Byte] = []
    let mut quote = 0
    while i < n {
      let c = bytes.at(i)
      if quote == 0 && is_suffix_space(c) {
        break
      }
      if quote == 0 {
        if c == b'\'' {
          quote = 1
          i += 1
        } else if c == b'"' {
          quote = 2
          i += 1
        } else if c == b'\\' && i + 1 < n {
          word.push(bytes.at(i + 1))
          i += 2
        } else {
          word.push(c)
          i += 1
        }
      } else if quote == 1 {
        if c == b'\'' {
          quote = 0
          i += 1
        } else {
          word.push(c)
          i += 1
        }
      } else if c == b'"' {
        quote = 0
        i += 1
      } else if c == b'\\' &&
        i + 1 < n &&
        (
          bytes.at(i + 1) == b'"' ||
          bytes.at(i + 1) == b'\\' ||
          bytes.at(i + 1) == b'$' ||
          bytes.at(i + 1) == b'`' ||
          bytes.at(i + 1) == b'\n'
        ) {
        word.push(bytes.at(i + 1))
        i += 2
      } else {
        word.push(c)
        i += 1
      }
    }
    if quote != 0 {
      raise IpcError("unterminated quote")
    }
    args.push(@utf8.decode_lossy(Bytes::from_array(word)))
  }
  args
}

///|
/// Encode arguments as consecutive NUL-terminated UTF-8 strings. Empty
/// arguments remain distinct because each argument contributes one NUL byte.
fn encode_args_blob(args : Array[String]) -> Bytes {
  let out : Array[Byte] = []
  for arg in args {
    for byte in @utf8.encode(arg) {
      out.push(byte)
    }
    out.push(b'\x00')
  }
  Bytes::from_array(out)
}

///|
/// Start `exe_path` as a detached child process and return immediately with 0.
///
/// On Windows this creates no console, inherits no standard handles, and uses a
/// new process group (`CreateProcessW`). On POSIX it double-forks, calls
/// `setsid`, redirects stdio to `/dev/null`, and executes without a shell.
///
/// `command_line_suffix` is parsed as arguments in MoonBit on POSIX; on Windows
/// it is passed verbatim to `CreateProcessW`. Build it with `quote_arg` for
/// every argument that can contain spaces or quotes. No shell expands the
/// suffix. The child inherits this process's environment. On failure raises
/// `IpcError`.
pub fn spawn_detached(
  exe_path : String,
  command_line_suffix : String,
) -> Int32 raise IpcError {
  let rc = if is_windows() {
    cm_ipc_spawn_detached_raw(
      @utf8.encode(exe_path),
      @utf8.encode(command_line_suffix),
    )
  } else {
    let args = parse_command_line_suffix(command_line_suffix) catch {
      IpcError(m) =>
        raise IpcError("ipc spawn_detached '" + exe_path + "' failed: " + m)
    }
    cm_ipc_spawn_detached_raw(@utf8.encode(exe_path), encode_args_blob(args))
  }
  guard rc == 0 else {
    raise IpcError(
      "ipc spawn_detached '" + exe_path + "' failed: " + error_detail(rc),
    )
  }
  0
}
