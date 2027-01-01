// Server side: listener + connection line transport.

///|
pub struct Listener {
  priv mut handle : Int64
}

///|
pub struct Conn {
  priv mut handle : Int64
  priv mut pending : Bytes
  priv mut pending_pos : Int32
  priv mut eof : Bool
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
  { handle: rc, pending: Bytes::from_array([]), pending_pos: 0, eof: false, }
}

///|
fn append_bytes_range(
  dst : Array[Byte],
  src : Bytes,
  start : Int32,
  end : Int32,
) -> Unit {
  let mut i = start
  while i < end {
    dst.push(src.at(i))
    i += 1
  }
}

///|
fn bytes_from_prefix(src : Array[Byte], len : Int32) -> Bytes {
  let out : Array[Byte] = []
  let mut i = 0
  while i < len {
    out.push(src[i])
    i += 1
  }
  Bytes::from_array(out)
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
  let max_bytes = max_line_bytes()
  let line : Array[Byte] = []
  let mut overflow = false
  let mut have_any = false
  while true {
    let pending = conn.pending
    let start = conn.pending_pos
    let mut nl = -1
    let mut i = start
    while i < pending.length() {
      if pending.at(i) == b'\n' {
        nl = i
        break
      }
      i += 1
    }
    if nl >= 0 {
      let take = nl - start
      if take > 0 {
        have_any = true
        if !overflow {
          if line.length() + take > max_bytes {
            overflow = true
          } else {
            append_bytes_range(line, pending, start, nl)
          }
        }
      }
      conn.pending_pos = nl + 1
      if overflow {
        raise IpcError(
          "ipc read_line failed: line exceeds " +
          max_bytes.to_string() +
          " bytes; the rest of the line was drained",
        )
      }
      let mut end = line.length()
      if end > 0 && line[end - 1] == b'\r' {
        end -= 1
      }
      return Some(@utf8.decode_lossy(bytes_from_prefix(line, end)))
    }
    let rem = pending.length() - start
    if rem > 0 {
      have_any = true
      if !overflow {
        if line.length() + rem > max_bytes {
          overflow = true
        } else {
          append_bytes_range(line, pending, start, pending.length())
        }
      }
    }
    conn.pending = Bytes::from_array([])
    conn.pending_pos = 0
    if conn.eof {
      if !have_any && !overflow {
        return None
      }
      if overflow {
        raise IpcError(
          "ipc read_line failed: line exceeds " +
          max_bytes.to_string() +
          " bytes; the rest of the line was drained",
        )
      }
      let mut end = line.length()
      if end > 0 && line[end - 1] == b'\r' {
        end -= 1
      }
      return Some(@utf8.decode_lossy(bytes_from_prefix(line, end)))
    }
    let chunk = cm_ipc_read_chunk_raw(conn.handle)
    if chunk.length() > 0 {
      conn.pending = chunk
      conn.pending_pos = 0
    } else {
      let code = cm_ipc_read_error_raw(conn.handle)
      if code != 0 {
        raise IpcError(error_message("read_line", code))
      }
      conn.eof = true
    }
  }
  None
}

///|
/// Write `line` as one UTF-8 frame: the line bytes plus LF. The line must not
/// contain LF or exceed `max_line_bytes()` (both raise without writing).
/// Blocks while the peer's pipe buffer is full; there is no write timeout.
pub fn write_line(conn : Conn, line : String) -> Unit raise IpcError {
  guard conn.handle != 0 else {
    raise IpcError("ipc write_line failed: connection is closed")
  }
  let data = @utf8.encode(line)
  let max_bytes = max_line_bytes()
  if data.length() > max_bytes {
    raise IpcError(
      "ipc write_line failed: line exceeds " + max_bytes.to_string() + " bytes",
    )
  }
  let mut i = 0
  while i < data.length() {
    if data.at(i) == b'\n' {
      raise IpcError(
        "ipc write_line failed: line contains a newline; send one line per call",
      )
    }
    i += 1
  }
  let out : Array[Byte] = []
  for byte in data {
    out.push(byte)
  }
  out.push(b'\n')
  let rc = cm_ipc_write_all_raw(conn.handle, Bytes::from_array(out))
  if rc != 0 {
    raise IpcError(error_message("write_line", rc))
  }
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
