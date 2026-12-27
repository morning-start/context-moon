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
#borrow(program)
extern "c" fn cm_exec_which_raw(program : Bytes) -> Bytes = "cm_exec_which"

///|
extern "c" fn cm_exec_os_raw() -> Bytes = "cm_exec_os"

///|
#borrow(path)
extern "c" fn cm_exec_path_exists_raw(path : Bytes) -> Int32 = "cm_exec_path_exists"

///|
extern "c" fn cm_exec_git_bash_raw() -> Bytes = "cm_exec_git_bash"

///|
#borrow(ext_blob, content_blob)
extern "c" fn cm_exec_write_temp_raw(
  ext_blob : Bytes,
  content_blob : Bytes,
) -> Bytes = "cm_exec_write_temp"

///|
#borrow(path_blob)
extern "c" fn cm_exec_remove_raw(path_blob : Bytes) -> Unit = "cm_exec_remove"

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
    output: @utf8.decode_lossy(cm_exec_output_raw(handle)),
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
pub fn which(program : String) -> String {
  @utf8.decode_lossy(cm_exec_which_raw(@utf8.encode(program)))
}

///|
pub fn os_name() -> String {
  @utf8.decode_lossy(cm_exec_os_raw())
}

///|
pub fn path_exists(path : String) -> Bool {
  cm_exec_path_exists_raw(@utf8.encode(path)) != 0
}

///|
pub fn git_bash() -> String {
  @utf8.decode_lossy(cm_exec_git_bash_raw())
}

///|
pub fn write_temp(ext : String, content : String) -> String {
  @utf8.decode_lossy(
    cm_exec_write_temp_raw(@utf8.encode(ext), @utf8.encode(content)),
  )
}

///|
pub fn remove_file(path : String) -> Unit {
  cm_exec_remove_raw(@utf8.encode(path))
}

///|
pub fn reap_and_remove(pid : Int32, path : String) -> Unit {
  cm_exec_reap_raw(pid, @utf8.encode(path))
}
