// Filesystem helper for daemon runtime directories.

///|
/// Recursively create `path` (UTF-8). Returns normally when the directory
/// already exists; raises `IpcError` when a path component exists but is not a
/// directory or creation fails. New directories are user-private (0700).
pub async fn ensure_dir(path : String) -> Unit raise IpcError {
  if path == "" {
    raise IpcError("ipc ensure_dir '' failed: empty path")
  }
  @fs.mkdir(path, recursive=true, permission=0o700, allow_exist=true) catch {
    err =>
      raise IpcError("ipc ensure_dir '" + path + "' failed: " + err.to_string())
  }
}
