// Client side: connect with retry/timeout.

///|
/// Connect to an existing local endpoint, retrying until `timeout_ms`
/// (default `default_connect_timeout_ms()`) elapses. A missing endpoint and a
/// temporarily busy one are retried; other errors fail immediately. A negative
/// timeout is treated as zero.
pub fn connect(pipe_name : String, timeout_ms? : Int32) -> Conn raise IpcError {
  let timeout = match timeout_ms {
    Some(t) => t
    None => default_connect_timeout_ms()
  }
  let rc = cm_ipc_connect_raw(@utf8.encode(pipe_name), timeout)
  guard rc > 0 else {
    let code = (-rc).to_int()
    if code == err_timeout {
      raise IpcError(
        "ipc connect to '" +
        pipe_name +
        "' timed out after " +
        timeout.to_string() +
        " ms",
      )
    }
    raise IpcError(
      "ipc connect to '" + pipe_name + "' failed: " + error_detail(code),
    )
  }
  { handle: rc, pending: Bytes::from_array([]), pending_pos: 0, eof: false, }
}
