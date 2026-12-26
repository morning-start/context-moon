// Filesystem helper for daemon runtime directories.

///|
/// Recursively create `path` (UTF-8, `/` and `\` both accepted). Returns
/// normally when the directory already exists; raises `IpcError` when a path
/// component exists but is not a directory or creation fails.
pub fn ensure_dir(path : String) -> Unit raise IpcError {
  let rc = cm_ipc_ensure_dir_raw(@utf8.encode(path))
  guard rc == 0 else {
    raise IpcError("ipc ensure_dir '" + path + "' failed: " + win32_detail(rc))
  }
}
