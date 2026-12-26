// Client side: connect with retry/timeout.

///|
/// Connect to an existing named pipe, retrying `CreateFile`/`WaitNamedPipe`
/// until `timeout_ms` (default `default_connect_timeout_ms()`) elapses.
/// `ERROR_PIPE_BUSY` and `ERROR_FILE_NOT_FOUND` are retried; other errors
/// fail immediately. A negative timeout is treated as zero.
pub fn connect(pipe_name : String, timeout_ms? : Int32) -> Conn raise IpcError {
  let timeout = match timeout_ms {
    Some(t) => t
    None => default_connect_timeout_ms()
  }
  let rc = cm_ipc_connect_raw(@utf8.encode(pipe_name), timeout)
  guard rc > 0 else {
    let code = (-rc).to_int()
    if code == 121 {
      raise IpcError(
        "ipc connect to '" +
        pipe_name +
        "' timed out after " +
        timeout.to_string() +
        " ms (win32 error 121)",
      )
    }
    raise IpcError(
      "ipc connect to '" + pipe_name + "' failed: " + win32_detail(code),
    )
  }
  { handle: rc, }
}
