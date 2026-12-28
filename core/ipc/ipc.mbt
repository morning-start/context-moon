// core/ipc: local IPC transport for context-moon (Windows named pipes, POSIX
// Unix-domain sockets).
//
// Public surface (see README.md for the authoritative contract):
//   names(key?) / user_id() / process_id()
//   listen / accept / read_line / write_line / disconnect / close / close_listener
//   connect(pipe_name, timeout_ms?)
//   lock_acquire / lock_release
//   spawn_detached / quote_arg
//   ensure_dir

///|
#borrow(pipe_name)
extern "c" fn cm_ipc_listen_raw(pipe_name : Bytes) -> Int64 = "cm_ipc_listen"

///|
extern "c" fn cm_ipc_accept_raw(listener : Int64) -> Int64 = "cm_ipc_accept"

///|
extern "c" fn cm_ipc_listener_close_raw(listener : Int64) -> Unit = "cm_ipc_listener_close"

///|
#borrow(pipe_name)
extern "c" fn cm_ipc_connect_raw(
  pipe_name : Bytes,
  timeout_ms : Int32,
) -> Int64 = "cm_ipc_connect"

///|
extern "c" fn cm_ipc_read_line_raw(handle : Int64) -> Bytes = "cm_ipc_read_line"

///|
#borrow(blob)
extern "c" fn cm_ipc_blob_status_raw(blob : Bytes) -> Int32 = "cm_ipc_blob_status"

///|
#borrow(blob)
extern "c" fn cm_ipc_blob_payload_raw(blob : Bytes) -> Bytes = "cm_ipc_blob_payload"

///|
#borrow(line)
extern "c" fn cm_ipc_write_line_raw(handle : Int64, line : Bytes) -> Int32 = "cm_ipc_write_line"

///|
extern "c" fn cm_ipc_conn_close_raw(handle : Int64) -> Unit = "cm_ipc_conn_close"

///|
extern "c" fn cm_ipc_conn_pipe_raw(handle : Int64) -> Int64 = "cm_ipc_conn_pipe"

///|
extern "c" fn cm_ipc_conn_detach_raw(handle : Int64) -> Unit = "cm_ipc_conn_detach"

///|
#borrow(mutex_name)
extern "c" fn cm_ipc_lock_acquire_raw(mutex_name : Bytes) -> Int32 = "cm_ipc_lock_acquire"

///|
extern "c" fn cm_ipc_lock_release_raw() -> Unit = "cm_ipc_lock_release"

///|
extern "c" fn cm_ipc_user_id_raw() -> Bytes = "cm_ipc_user_id"

///|
extern "c" fn cm_ipc_error_text_raw(code : Int32) -> Bytes = "cm_ipc_error_text"

///|
extern "c" fn cm_ipc_process_id_raw() -> Int32 = "cm_ipc_process_id"

///|
#borrow(path)
extern "c" fn cm_ipc_ensure_dir_raw(path : Bytes) -> Int32 = "cm_ipc_ensure_dir"

///|
#borrow(exe_path, suffix)
extern "c" fn cm_ipc_spawn_detached_raw(
  exe_path : Bytes,
  suffix : Bytes,
) -> Int32 = "cm_ipc_spawn_detached"

///|
/// Error raised by the IPC transport. Messages start with `ipc <operation>`
/// and include the platform error code and its system text when available.
pub suberror IpcError {
  IpcError(String)
}

///|
/// Maximum size in bytes of one line (not counting the trailing LF).
/// `read_line` and `write_line` reject larger lines instead of truncating.
pub fn max_line_bytes() -> Int32 {
  16 * 1024 * 1024
}

///|
/// Default timeout for `connect` when `timeout_ms` is omitted.
pub fn default_connect_timeout_ms() -> Int32 {
  5000
}

///|
/// System message for a positive platform error code (empty when unavailable).
pub fn error_text(code : Int32) -> String {
  if code <= 0 {
    return ""
  }
  @utf8.decode_lossy(cm_ipc_error_text_raw(code))
}

///|
/// Backwards-compatible alias for `error_text` (the name predates POSIX
/// support). On Windows the code is a Win32 error code; on POSIX it is errno.
pub fn win32_error_text(code : Int32) -> String {
  error_text(code)
}

///|
fn host_is_windows() -> Bool {
  is_windows_host()
}

///|
#cfg(platform="windows")
fn is_windows_host() -> Bool {
  true
}

///|
#cfg(not(platform="windows"))
fn is_windows_host() -> Bool {
  false
}

///|
pub fn is_windows() -> Bool {
  host_is_windows()
}

///|
fn error_detail(code : Int32) -> String {
  let text = error_text(code)
  let kind = if is_windows() { "win32 error" } else { "system error" }
  if text == "" {
    kind + " " + code.to_string()
  } else {
    kind + " " + code.to_string() + ": " + text
  }
}

///|
fn error_message(op : String, code : Int32) -> String {
  "ipc " + op + " failed: " + error_detail(code)
}

///|
/// On Windows: the current user's security identifier (SID) as `S-1-...`.
/// On POSIX: the effective user id as a decimal string.
/// Endpoint names are derived from this value, never from the (possibly
/// non-ASCII) login name.
pub fn user_id() -> String {
  @utf8.decode_lossy(cm_ipc_user_id_raw())
}

///|
/// Current process id (for logs and unique test keys).
pub fn process_id() -> Int32 {
  cm_ipc_process_id_raw()
}

///|
/// Endpoint names derived from the current user identity and an isolation key.
/// `key` defaults to `CONTEXT_MOON_IPC_KEY` (empty/unset means `default`).
/// The key is sanitized: bytes outside `[A-Za-z0-9_-]` become `_` and the
/// result is capped at 64 chars. `Names.key` is that effective key.
pub struct Names {
  key : String
  pipe : String
  mutex : String
}

///|
let err_line_too_long : Int32 = 0x20000001

///|
let err_embedded_newline : Int32 = 0x20000002

///|
let err_timeout : Int32 = 0x20000003

///|
fn sanitize_key(raw : String) -> String {
  let bytes = @utf8.encode(raw)
  let out : Array[Byte] = []
  let limit = if bytes.length() > 64 { 64 } else { bytes.length() }
  let mut i = 0
  while i < limit {
    let b = bytes.at(i)
    let v = b.to_int()
    let keep = (v >= 65 && v <= 90) ||
      (v >= 97 && v <= 122) ||
      (v >= 48 && v <= 57) ||
      v == 45 ||
      v == 95
    out.push(if keep { b } else { b'_' })
    i += 1
  }
  if out.length() == 0 {
    "default"
  } else {
    @utf8.decode_lossy(Bytes::from_array(out))
  }
}

///|
fn ipc_run_dir(uid : String) -> String {
  match @env.get_env_var("CONTEXT_MODE_DATA_DIR") {
    Some(data) if data != "" => data + "/context-moon/run"
    _ =>
      match @env.get_env_var("HOME") {
        Some(home) if home != "" => home + "/.context-mode/context-moon/run"
        _ => "/tmp/context-moon-" + uid + "/run"
      }
  }
}

///|
/// Derive the endpoint and lock names for this user.
///
/// - Windows: pipe `\\.\pipe\context-moon-<sid>-<key>`, mutex
///   `Local\context-moon-<sid>-<key>-singleton`
/// - POSIX: socket `<run>/context-moon-<uid>-<key>.sock`, lock file
///   `<run>/context-moon-<uid>-<key>.lock`, where `<run>` is
///   `$CONTEXT_MODE_DATA_DIR/context-moon/run` or
///   `$HOME/.context-mode/context-moon/run`.
pub fn names(key? : String) -> Names {
  let raw = match key {
    Some(k) => k
    None =>
      match @env.get_env_var("CONTEXT_MOON_IPC_KEY") {
        Some(k) => k
        None => "default"
      }
  }
  let name = sanitize_key(raw)
  let uid = user_id()
  let windows = is_windows()
  let run = if windows { "" } else { ipc_run_dir(uid) }
  let pipe = if windows {
    "\\\\.\\pipe\\context-moon-" + uid + "-" + name
  } else {
    run + "/context-moon-" + uid + "-" + name + ".sock"
  }
  let mutex = if windows {
    "Local\\context-moon-" + uid + "-" + name + "-singleton"
  } else {
    run + "/context-moon-" + uid + "-" + name + ".lock"
  }
  { key: name, pipe, mutex, }
}
