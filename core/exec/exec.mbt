///|
pub const EXEC_TIMEOUT_MS : Int64 = 600000L

///|
pub const EXEC_OUTPUT_CAP : Int64 = 16384L

///|
/// Hard cap for captured stdout+stderr. Output beyond this is reported as
/// truncated instead of being silently dropped.
pub const EXEC_CAPTURE_CAP : Int64 = 16777216L

///|
/// Environment variables removed from child processes before execution.
/// `NODE_*_OPTIONS` names not listed here are also removed by the native stub.
pub let exec_env_unset : Array[String] = [
  "NODE_OPTIONS", "NODE_REPL_EXTERNAL_MODULE", "NODE_V8_COVERAGE", "BUN_OPTIONS",
  "DENO_OPTIONS",
]

///|
pub(all) suberror ExecError {
  ExecError(String)
}

///|
pub struct ExecResult {
  status : Int32
  exit_code : Int32
  pid : Int32
  output : String
  error : String
  truncated : Bool
  background : Bool
}

///|
#borrow(program, args_blob, cwd, env_set_blob, env_unset_blob, cleanup_path)
extern "c" fn cm_exec_run_raw(
  program : Bytes,
  args_blob : Bytes,
  cwd : Bytes,
  env_set_blob : Bytes,
  env_unset_blob : Bytes,
  timeout_ms : Int32,
  background : Int32,
  cleanup_path : Bytes,
) -> Int64 = "cm_exec_run"

///|
extern "c" fn cm_exec_status_raw(handle : Int64) -> Int32 = "cm_exec_status"

///|
extern "c" fn cm_exec_exit_raw(handle : Int64) -> Int32 = "cm_exec_exit"

///|
extern "c" fn cm_exec_pid_raw(handle : Int64) -> Int32 = "cm_exec_pid"

///|
extern "c" fn cm_exec_truncated_raw(handle : Int64) -> Int32 = "cm_exec_truncated"

///|
extern "c" fn cm_exec_output_raw(handle : Int64) -> Bytes = "cm_exec_output"

///|
extern "c" fn cm_exec_error_raw(handle : Int64) -> Bytes = "cm_exec_error"

///|
extern "c" fn cm_exec_free_raw(handle : Int64) -> Unit = "cm_exec_free"

///|
#cfg(platform="windows")
#borrow(program)
extern "c" fn cm_exec_which_raw(program : Bytes) -> Bytes = "cm_exec_which"

///|
#cfg(platform="windows")
extern "c" fn cm_exec_git_bash_raw() -> Bytes = "cm_exec_git_bash"

///|
#borrow(path_blob)
extern "c" fn cm_exec_reap_raw(pid : Int32, path_blob : Bytes) -> Unit = "cm_exec_reap"

///|
fn join_nul(parts : Array[String]) -> Bytes {
  let out : Array[Byte] = []
  for part in parts {
    for b in @utf8.encode(part) {
      out.push(b)
    }
    out.push(b'\x00')
  }
  Bytes::from_array(out)
}

///|
fn env_blob(entries : Array[(String, String)]) -> Bytes {
  let parts : Array[String] = []
  for entry in entries {
    parts.push(entry.0 + "=" + entry.1)
  }
  join_nul(parts)
}

///|
fn append_utf8_codepoint(out : Array[Byte], cp : Int32) -> Unit {
  if cp < 0x80 {
    out.push(cp.to_byte())
  } else if cp < 0x800 {
    out.push((0xc0 | (cp >> 6)).to_byte())
    out.push((0x80 | (cp & 0x3f)).to_byte())
  } else if cp < 0x10000 {
    out.push((0xe0 | (cp >> 12)).to_byte())
    out.push((0x80 | ((cp >> 6) & 0x3f)).to_byte())
    out.push((0x80 | (cp & 0x3f)).to_byte())
  } else {
    out.push((0xf0 | (cp >> 18)).to_byte())
    out.push((0x80 | ((cp >> 12) & 0x3f)).to_byte())
    out.push((0x80 | ((cp >> 6) & 0x3f)).to_byte())
    out.push((0x80 | (cp & 0x3f)).to_byte())
  }
}

///|
fn decode_utf16_bom(raw : Bytes, little_endian : Bool) -> String {
  let units = (raw.length() - 2) / 2
  let out : Array[Byte] = []
  let mut i = 0
  while i < units {
    let b0 = raw.at(2 + i * 2).to_int()
    let b1 = raw.at(2 + i * 2 + 1).to_int()
    let mut cp = if little_endian { b0 | (b1 << 8) } else { (b0 << 8) | b1 }
    if cp == 0 {
      i += 1
      continue
    }
    if cp >= 0xd800 && cp <= 0xdbff && i + 1 < units {
      let nb0 = raw.at(2 + (i + 1) * 2).to_int()
      let nb1 = raw.at(2 + (i + 1) * 2 + 1).to_int()
      let next = if little_endian { nb0 | (nb1 << 8) } else { (nb0 << 8) | nb1 }
      if next >= 0xdc00 && next <= 0xdfff {
        cp = 0x10000 + ((cp - 0xd800) << 10) + (next - 0xdc00)
        i += 1
      } else {
        cp = 0xfffd
      }
    } else if cp >= 0xd800 && cp <= 0xdfff {
      cp = 0xfffd
    }
    append_utf8_codepoint(out, cp)
    i += 1
  }
  @utf8.decode_lossy(Bytes::from_array(out))
}

///|
/// Normalize captured child output: decode UTF-16 LE/BE when a UTF-16 BOM is
/// present and strip a UTF-8 BOM otherwise.
fn normalize_captured_output(raw : Bytes) -> String {
  let n = raw.length()
  if n >= 2 && raw.at(0) == b'\xff' && raw.at(1) == b'\xfe' {
    return decode_utf16_bom(raw, true)
  }
  if n >= 2 && raw.at(0) == b'\xfe' && raw.at(1) == b'\xff' {
    return decode_utf16_bom(raw, false)
  }
  let start = if n >= 3 &&
    raw.at(0) == b'\xef' &&
    raw.at(1) == b'\xbb' &&
    raw.at(2) == b'\xbf' {
    3
  } else {
    0
  }
  let out : Array[Byte] = []
  let mut i = start
  while i < n {
    out.push(raw.at(i))
    i += 1
  }
  @utf8.decode_lossy(Bytes::from_array(out))
}

///|
pub fn run_raw(
  program : String,
  args : Array[String],
  cwd : String,
  env_set : Array[(String, String)],
  env_unset : Array[String],
  timeout_ms : Int64,
  background : Bool,
  cleanup_path : String,
) -> ExecResult {
  let timeout_i32 : Int32 = if timeout_ms < 0L {
    0L.to_int()
  } else if timeout_ms > 2147483647L {
    2147483647L.to_int()
  } else {
    timeout_ms.to_int()
  }
  let handle = cm_exec_run_raw(
    @utf8.encode(program),
    join_nul(args),
    @utf8.encode(cwd),
    env_blob(env_set),
    join_nul(env_unset),
    timeout_i32,
    if background {
      1
    } else {
      0
    },
    @utf8.encode(cleanup_path),
  )
  if handle == 0L {
    return {
      status: 2,
      exit_code: 0,
      pid: 0,
      output: "",
      error: "native exec allocator failed",
      truncated: false,
      background: false,
    }
  }
  let status = cm_exec_status_raw(handle)
  let result = {
    status,
    exit_code: cm_exec_exit_raw(handle),
    pid: cm_exec_pid_raw(handle),
    output: normalize_captured_output(cm_exec_output_raw(handle)),
    error: @utf8.decode_lossy(cm_exec_error_raw(handle)),
    truncated: cm_exec_truncated_raw(handle) != 0,
    background: status == 3,
  }
  cm_exec_free_raw(handle)
  result
}

///|
pub fn run(
  program : String,
  args : Array[String],
  cwd : String,
  env_set : Array[(String, String)],
  timeout_ms : Int64,
  background : Bool,
) -> ExecResult {
  run_raw(
    program, args, cwd, env_set, exec_env_unset, timeout_ms, background, "",
  )
}

///|
#cfg(platform="windows")
fn which_impl(program : String) -> String {
  @utf8.decode_lossy(cm_exec_which_raw(@utf8.encode(program)))
}

///|
#cfg(not(platform="windows"))
async fn is_executable_file(path : String) -> Bool noraise {
  let kind = @fs.kind(path) catch { _ => return false }
  guard kind is Regular else { return false }
  @fs.can_execute(path) catch {
    _ => false
  }
}

///|
#cfg(not(platform="windows"))
async fn which_impl(program : String) -> String noraise {
  if program == "" {
    return ""
  }
  if program.contains("/") {
    return if is_executable_file(program) { program } else { "" }
  }
  let path = match @env.get_env_var("PATH") {
    Some(value) => value
    None => "/usr/bin:/bin"
  }
  for dir in path.split(":") {
    if dir == "" {
      continue
    }
    let dir_owned = dir.to_owned()
    let candidate = if dir_owned.has_suffix("/") {
      dir_owned + program
    } else {
      dir_owned + "/" + program
    }
    if is_executable_file(candidate) {
      return candidate
    }
  }
  ""
}

///|
pub async fn which(program : String) -> String noraise {
  which_impl(program)
}

///|
#cfg(platform="windows")
fn os_name_impl() -> String {
  "windows"
}

///|
#cfg(platform="macos")
fn os_name_impl() -> String {
  "darwin"
}

///|
#cfg(not(any(platform="windows", platform="macos")))
fn os_name_impl() -> String {
  "linux"
}

///|
pub fn os_name() -> String {
  os_name_impl()
}

///|
pub async fn path_exists(path : String) -> Bool noraise {
  @fs.exists(path) catch {
    _ => false
  }
}

///|
#cfg(platform="windows")
fn git_bash_impl() -> String {
  @utf8.decode_lossy(cm_exec_git_bash_raw())
}

///|
#cfg(not(platform="windows"))
fn git_bash_impl() -> String {
  ""
}

///|
pub fn git_bash() -> String {
  git_bash_impl()
}

///|
fn sanitize_temp_ext(ext : String) -> String {
  let out : Array[Byte] = []
  for byte in @utf8.encode(ext) {
    let v = byte.to_int()
    let keep = (v >= 48 && v <= 57) ||
      (v >= 65 && v <= 90) ||
      (v >= 97 && v <= 122)
    if !keep {
      break
    }
    out.push(byte)
  }
  @utf8.decode_lossy(Bytes::from_array(out))
}

///|
fn temp_dir() -> String {
  for key in ["TMPDIR", "TEMP", "TMP"] {
    match @env.get_env_var(key) {
      Some(value) if value != "" => return value
      _ => ()
    }
  }
  if os_name() == "windows" {
    "."
  } else {
    "/tmp"
  }
}

///|
fn trim_trailing_slashes(path : String) -> String {
  let mut out = path
  while out.length() > 1 && (out.has_suffix("/") || out.has_suffix("\\")) {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
fn ps1_payload(content_bytes : Bytes) -> Bytes {
  let out : Array[Byte] = [b'\xef', b'\xbb', b'\xbf']
  for byte in content_bytes {
    out.push(byte)
  }
  Bytes::from_array(out)
}

///|
/// Write a temporary script file and return its path (UTF-8). Returns empty on
/// failure. `ext` is sanitized to ASCII letters/digits. PowerShell scripts get
/// a UTF-8 BOM so Windows PowerShell 5.1 decodes non-ASCII source correctly.
pub async fn write_temp(ext : String, content : String) -> String noraise {
  let clean_ext = sanitize_temp_ext(ext)
  let dir = trim_trailing_slashes(temp_dir())
  let content_bytes = @utf8.encode(content)
  let payload = if clean_ext == "ps1" {
    ps1_payload(content_bytes)
  } else {
    content_bytes
  }
  let ext_part = if clean_ext == "" { "" } else { "." + clean_ext }
  let stamp = @env.now().to_string()
  for attempt in 0..<64 {
    let path = dir + "/cm-exec-" + stamp + "-" + attempt.to_string() + ext_part
    let ok = try {
      @fs.write_file(path, payload, create_mode=CreateNew, permission=0o600)
      true
    } catch {
      _ => false
    }
    if ok {
      return path
    }
  }
  ""
}

///|
pub async fn remove_file(path : String) -> Unit noraise {
  @fs.remove(path) catch {
    _ => ()
  }
}

///|
pub fn reap_and_remove(pid : Int32, path : String) -> Unit {
  cm_exec_reap_raw(pid, @utf8.encode(path))
}
