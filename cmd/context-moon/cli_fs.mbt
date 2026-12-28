// Async file helpers for the CLI entry points. They replace the old
// cm_cli_* native-stub functions and preserve their caller-visible semantics.

///|
async fn file_exists(path : String) -> Bool noraise {
  let kind = @fs.kind(path) catch { _ => return false }
  if kind is Directory {
    false
  } else if kind is Unknown {
    false
  } else {
    true
  }
}

///|
async fn read_file(path : String) -> String noraise {
  let size = @fs.file_size(path) catch { _ => return "" }
  if size <= 0L || size > 16777216L {
    return ""
  }
  let data = @fs.read_file(path) catch { _ => return "" }
  @utf8.decode_lossy(data.binary())
}

///|
async fn read_file_bytes(path : String) -> Bytes noraise {
  let size = @fs.file_size(path) catch { _ => return @utf8.encode("") }
  if size <= 0L || size > 16777216L {
    return @utf8.encode("")
  }
  let data = @fs.read_file(path) catch { _ => return @utf8.encode("") }
  data.binary()
}

///|
async fn write_file(path : String, data : String) -> Bool noraise {
  @fs.write_file(path, data) catch {
    _ => return false
  }
  true
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Bool noraise {
  @fs.write_file(path, data) catch {
    _ => return false
  }
  true
}

///|
async fn delete_file(path : String) -> Bool noraise {
  @fs.remove(path) catch {
    _ => return false
  }
  true
}

///|
async fn list_dir(path : String) -> Array[String] noraise {
  @fs.readdir(path) catch {
    _ => return []
  }
}
