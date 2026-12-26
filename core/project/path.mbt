// Pure path helpers. Paths travel as UTF-8 bytes so slicing at ASCII separators
// never splits a multi-byte character; strings are UTF-16 in MoonBit.

///|
fn is_sep_byte(b : Byte, windows : Bool) -> Bool {
  let v = b.to_int()
  v == 47 || (windows && v == 92)
}

///|
fn is_ascii_alpha_byte(b : Byte) -> Bool {
  let v = b.to_int()
  (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
}

///|
fn lower_ascii_byte(b : Byte) -> Int32 {
  let v = b.to_int()
  if v >= 65 && v <= 90 {
    v + 32
  } else {
    v
  }
}

///|
fn bytes_slice_str(b : Bytes, start : Int32, end : Int32) -> String {
  if end <= start {
    ""
  } else {
    @utf8.decode_lossy(b.clamped_view(start~, end~))
  }
}

///|
/// `path.isAbsolute` semantics (win32: drive-rooted, rootless-rooted, UNC; posix: leading `/`).
fn is_absolute(path : String, windows : Bool) -> Bool {
  let b = @utf8.encode(path)
  let n = b.length()
  if n == 0 {
    false
  } else if windows {
    if n >= 3 &&
      is_ascii_alpha_byte(b.at(0)) &&
      b.at(1).to_int() == 58 &&
      is_sep_byte(b.at(2), true) {
      true
    } else {
      b.at(0).to_int() == 92 || b.at(0).to_int() == 47
    }
  } else {
    b.at(0).to_int() == 47
  }
}

///|
/// Root of an absolute path: `E:\` for drive paths, `\\server\share` for UNC,
/// `/` on POSIX. Returns None for malformed input.
fn root_of(path : String, windows : Bool) -> String? {
  let b = @utf8.encode(path)
  let n = b.length()
  if windows {
    if n >= 2 && is_sep_byte(b.at(0), true) && is_sep_byte(b.at(1), true) {
      let mut i = 2
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      let server_start = i
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      if i <= server_start || i >= n {
        return None
      }
      let server_end = i
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      let share_start = i
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      if i <= share_start {
        return None
      }
      let share_end = i
      Some(
        "\\\\" +
        bytes_slice_str(b, server_start, server_end) +
        "\\" +
        bytes_slice_str(b, share_start, share_end),
      )
    } else if n >= 2 && is_ascii_alpha_byte(b.at(0)) && b.at(1).to_int() == 58 {
      Some(bytes_slice_str(b, 0, 2) + "\\")
    } else {
      None
    }
  } else if n >= 1 && b.at(0).to_int() == 47 {
    Some("/")
  } else {
    None
  }
}

///|
/// Lexically normalize an absolute path (`path.resolve` semantics, without cwd).
fn normalize_abs(path : String, windows : Bool) -> String raise ProjectError {
  let b = @utf8.encode(path)
  let n = b.length()
  if n == 0 {
    raise ProjectError("empty path is not absolute")
  }
  if windows &&
    n >= 4 &&
    b.at(0).to_int() == 92 &&
    b.at(1).to_int() == 92 &&
    b.at(2).to_int() == 63 &&
    b.at(3).to_int() == 92 {
    // \\?\ namespace prefix: strip it (UNC form first).
    if n >= 8 &&
      b.at(4).to_int() == 85 &&
      b.at(5).to_int() == 78 &&
      b.at(6).to_int() == 67 &&
      b.at(7).to_int() == 92 {
      return normalize_abs("\\\\" + bytes_slice_str(b, 8, n), true)
    }
    return normalize_abs(bytes_slice_str(b, 4, n), true)
  }
  let root_and_start : (String, Int32) = if windows {
    if n >= 2 && is_sep_byte(b.at(0), true) && is_sep_byte(b.at(1), true) {
      let mut i = 2
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      let server_start = i
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      if i <= server_start || i >= n {
        raise ProjectError("invalid UNC path: " + path)
      }
      let server_end = i
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      let share_start = i
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      if i <= share_start {
        raise ProjectError("invalid UNC path: " + path)
      }
      let share_end = i
      let root = "\\\\" +
        bytes_slice_str(b, server_start, server_end) +
        "\\" +
        bytes_slice_str(b, share_start, share_end)
      (root, share_end)
    } else if n >= 3 &&
      is_ascii_alpha_byte(b.at(0)) &&
      b.at(1).to_int() == 58 &&
      is_sep_byte(b.at(2), true) {
      (bytes_slice_str(b, 0, 2) + "\\", 3)
    } else {
      raise ProjectError("not an absolute path: " + path)
    }
  } else if n >= 1 && b.at(0).to_int() == 47 {
    ("/", 1)
  } else {
    raise ProjectError("not an absolute path: " + path)
  }
  let (root, start) = root_and_start
  let comps : Array[String] = Array(capacity=8)
  let mut count = 0
  let mut i = start
  while i < n {
    while i < n && is_sep_byte(b.at(i), windows) {
      i += 1
    }
    if i >= n {
      break
    }
    let cs = i
    while i < n && !is_sep_byte(b.at(i), windows) {
      i += 1
    }
    let comp = bytes_slice_str(b, cs, i)
    if comp == "." {
      ()
    } else if comp == ".." {
      if count > 0 {
        count -= 1
      }
    } else {
      if count < comps.length() {
        comps[count] = comp
      } else {
        comps.push(comp)
      }
      count += 1
    }
  }
  let sb = StringBuilder()
  sb.write_string(root)
  for j in 0..<count {
    let need_sep = if windows {
      if j == 0 {
        !root.has_suffix("\\")
      } else {
        true
      }
    } else if j == 0 {
      !root.has_suffix("/")
    } else {
      true
    }
    if need_sep {
      sb.write_char(if windows { '\\' } else { '/' })
    }
    sb.write_string(comps[j])
  }
  sb.to_string()
}

///|
fn concat_path(base : String, child : String, windows : Bool) -> String {
  if child == "" {
    return base
  }
  if base == "" {
    return child
  }
  let b = @utf8.encode(base)
  let ends = b.length() > 0 && is_sep_byte(b.at(b.length() - 1), windows)
  if ends {
    base + child
  } else if windows {
    base + "\\" + child
  } else {
    base + "/" + child
  }
}

///|
/// Resolve `path` against an absolute `base` directory (`path.resolve(base, path)`).
fn resolve_against(
  base : String,
  path : String,
  windows : Bool,
) -> String raise ProjectError {
  if path == "" {
    return normalize_abs(base, windows)
  }
  if windows {
    let pb = @utf8.encode(path)
    let pn = pb.length()
    if pn >= 2 && is_ascii_alpha_byte(pb.at(0)) && pb.at(1).to_int() == 58 {
      if pn >= 3 && is_sep_byte(pb.at(2), true) {
        // Drive-absolute path.
        return normalize_abs(path, windows)
      }
      // Drive-relative X:rest. Use base when it is on the same drive,
      // otherwise the root of the named drive.
      let bb = @utf8.encode(base)
      let same = bb.length() >= 2 &&
        is_ascii_alpha_byte(bb.at(0)) &&
        bb.at(1).to_int() == 58 &&
        lower_ascii_byte(bb.at(0)) == lower_ascii_byte(pb.at(0))
      let rest = bytes_slice_str(pb, 2, pn)
      let root_base = if same {
        base
      } else {
        bytes_slice_str(pb, 0, 1) + ":\\"
      }
      return normalize_abs(concat_path(root_base, rest, windows), windows)
    }
    if is_sep_byte(pb.at(0), true) {
      // Namespaced paths are absolute as-is.
      if pn >= 4 &&
        pb.at(0).to_int() == 92 &&
        pb.at(1).to_int() == 92 &&
        pb.at(2).to_int() == 63 &&
        pb.at(3).to_int() == 92 {
        return normalize_abs(path, windows)
      }
      // A full UNC path is absolute; root-relative forms use the root of base.
      match root_of(path, true) {
        Some(_) => return normalize_abs(path, windows)
        None =>
          match root_of(base, true) {
            Some(root) => {
              let root_str = if root.has_suffix("\\") {
                root
              } else {
                root + "\\"
              }
              return normalize_abs(root_str + path, true)
            }
            None => return normalize_abs(path, true)
          }
      }
    }
  } else if is_absolute(path, windows) {
    return normalize_abs(path, windows)
  }
  normalize_abs(concat_path(base, path, windows), windows)
}

///|
/// Parent directory of a normalized absolute path, or None at a root.
fn parent_dir(path : String, windows : Bool) -> String? {
  let b = @utf8.encode(path)
  let n = b.length()
  if windows {
    if n >= 2 && b.at(0).to_int() == 92 && b.at(1).to_int() == 92 {
      match root_of(path, true) {
        None => return None
        Some(_) => ()
      }
      // Find the end of the UNC root (`\\server\share`).
      let mut i = 2
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      while i < n && is_sep_byte(b.at(i), true) {
        i += 1
      }
      let share_start = i
      while i < n && !is_sep_byte(b.at(i), true) {
        i += 1
      }
      if i <= share_start {
        return None
      }
      let root_end = i
      if root_end >= n {
        return None
      }
      let mut last = root_end
      let mut k = root_end
      while k < n {
        if is_sep_byte(b.at(k), true) {
          last = k
        }
        k += 1
      }
      if last <= root_end {
        Some(bytes_slice_str(b, 0, root_end))
      } else {
        Some(bytes_slice_str(b, 0, last))
      }
    } else if n <= 3 {
      None
    } else {
      let mut last = -1
      let mut k = 0
      while k < n {
        if is_sep_byte(b.at(k), true) {
          last = k
        }
        k += 1
      }
      if last <= 2 {
        Some(bytes_slice_str(b, 0, 3))
      } else {
        Some(bytes_slice_str(b, 0, last))
      }
    }
  } else {
    if n <= 1 || path == "/" {
      return None
    }
    let mut last = -1
    let mut k = 0
    while k < n {
      if b.at(k).to_int() == 47 {
        last = k
      }
      k += 1
    }
    if last <= 0 {
      Some("/")
    } else {
      Some(bytes_slice_str(b, 0, last))
    }
  }
}

///|
fn is_trim_ws(c : Char) -> Bool {
  let v = c.to_int()
  v == 32 || (v >= 9 && v <= 13) || v == 0xFEFF || v == 0x00A0
}

///|
/// First line of a text file, trimmed; None when the file is empty or the line is blank.
/// Mirrors upstream's `firstLine`: split at `\n`, then `String.prototype.trim()`.
fn first_line(text : String) -> String? {
  let sb = StringBuilder()
  for c in text {
    if c == '\n' {
      break
    }
    sb.write_char(c)
  }
  let chars = sb.to_string().to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_trim_ws(chars[start]) {
    start += 1
  }
  while end > start && is_trim_ws(chars[end - 1]) {
    end -= 1
  }
  if start >= end {
    return None
  }
  let out = StringBuilder()
  for i in start..<end {
    out.write_char(chars[i])
  }
  Some(out.to_string())
}
