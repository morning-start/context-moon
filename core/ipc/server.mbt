// Server side: listener + connection line transport.

///|
pub struct Listener {
  priv mut handle : Int64
}

///|
pub struct Conn {
  priv mut handle : Int64
}

///|
/// Create the first pipe instance for `pipe_name` (ownership-checked with
/// `FILE_FLAG_FIRST_PIPE_INSTANCE` and a current-user-only DACL).
pub fn listen(pipe_name : String) -> Listener raise IpcError {
  let rc = cm_ipc_listen_raw(@utf8.encode(pipe_name))
  guard rc > 0 else { raise IpcError(error_message("listen", (-rc).to_int())) }
  { handle: rc, }
}

///|
/// Block until a client connects, then return its connection. The next pipe
/// instance is created before returning, so another client may connect and
/// wait while this connection is being served.
pub fn accept(listener : Listener) -> Conn raise IpcError {
  guard listener.handle != 0 else {
    raise IpcError("ipc accept failed: listener is closed")
  }
  let rc = cm_ipc_accept_raw(listener.handle)
  guard rc > 0 else { raise IpcError(error_message("accept", (-rc).to_int())) }
  { handle: rc, }
}

///|
/// Read one line as UTF-8, without the trailing LF (and without a CR that
/// immediately precedes the LF). Returns `None` at EOF. A final unterminated
/// line is returned as `Some(line)`; only the following call returns `None`.
/// An empty line is `Some("")`. Invalid UTF-8 is decoded lossily.
/// Blocks until a line is complete; there is no read timeout.
///
/// Lines longer than `max_line_bytes()` raise `IpcError` after the remainder
/// of the line has been consumed, so the stream stays in sync.
pub fn read_line(conn : Conn) -> String? raise IpcError {
  guard conn.handle != 0 else {
    raise IpcError("ipc read_line failed: connection is closed")
  }
  let blob = cm_ipc_read_line_raw(conn.handle)
  let status = cm_ipc_blob_status_raw(blob)
  if status == 0 {
    Some(@utf8.decode_lossy(cm_ipc_blob_payload_raw(blob)))
  } else if status == 1 {
    None
  } else {
    let code = -status
    if code == cm_ipc_err_line_too_long_raw() {
      raise IpcError(
        "ipc read_line failed: line exceeds " +
        max_line_bytes().to_string() +
        " bytes; the rest of the line was drained",
      )
    }
    raise IpcError(error_message("read_line", code))
  }
}

///|
/// Write `line` as one UTF-8 frame: the line bytes plus LF. The line must not
/// contain LF or exceed `max_line_bytes()` (both raise without writing).
/// Blocks while the peer's pipe buffer is full; there is no write timeout.
pub fn write_line(conn : Conn, line : String) -> Unit raise IpcError {
  guard conn.handle != 0 else {
    raise IpcError("ipc write_line failed: connection is closed")
  }
  let rc = cm_ipc_write_line_raw(conn.handle, @utf8.encode(line))
  if rc == 0 {
    return
  }
  if rc == cm_ipc_err_line_too_long_raw() {
    raise IpcError(
      "ipc write_line failed: line exceeds " +
      max_line_bytes().to_string() +
      " bytes",
    )
  }
  if rc == cm_ipc_err_embedded_newline_raw() {
    raise IpcError(
      "ipc write_line failed: line contains a newline; send one line per call",
    )
  }
  raise IpcError(error_message("write_line", rc))
}

///|
/// End this connection and release its OS resources. Idempotent. Works for
/// both server-side and client-side connections.
pub fn disconnect(conn : Conn) -> Unit {
  close(conn)
}

///|
/// Close the connection and free its buffers. Idempotent.
pub fn close(conn : Conn) -> Unit {
  if conn.handle != 0 {
    cm_ipc_conn_close_raw(conn.handle)
    conn.handle = 0
  }
}

///|
/// Opaque OS handle of this connection. Used internally to hand a client pipe
/// to a short-lived worker process (the worker writes the response directly).
pub fn raw_handle(conn : Conn) -> Int64 {
  cm_ipc_conn_pipe_raw(conn.handle)
}

///|
/// Close this process's connection handle without disconnecting the pipe, so a
/// duplicated handle in a worker process can keep writing the response.
pub fn detach(conn : Conn) -> Unit {
  if conn.handle != 0 {
    cm_ipc_conn_detach_raw(conn.handle)
    conn.handle = 0
  }
}

///|
/// Close the listening pipe. Clients waiting on the queued instance lose the
/// endpoint. Idempotent. Do not call while another thread is blocked in
/// `accept` on the same listener.
pub fn close_listener(listener : Listener) -> Unit {
  if listener.handle != 0 {
    cm_ipc_listener_close_raw(listener.handle)
    listener.handle = 0
  }
}
