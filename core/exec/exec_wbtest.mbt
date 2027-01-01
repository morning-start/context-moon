// Whitebox tests for the MoonBit-side exec helpers.

///|
#cfg(platform="windows")
test "os_name reports windows" {
  assert_eq(os_name(), "windows")
}

///|
#cfg(platform="macos")
test "os_name reports darwin" {
  assert_eq(os_name(), "darwin")
}

///|
#cfg(not(any(platform="windows", platform="macos")))
test "os_name reports linux" {
  assert_eq(os_name(), "linux")
}

///|
async test "path_exists reports files, directories, and missing paths" {
  let dir = @fs.tmpdir(prefix="cm_exec_exists_")
  defer (@fs.rmdir(dir, recursive=true) catch { _ => () })
  let file = dir + "/present.txt"
  @fs.write_file(file, "x")
  assert_true(path_exists(dir))
  assert_true(path_exists(file))
  assert_false(path_exists(dir + "/missing.txt"))
}

///|
async test "write_temp writes content and remove_file deletes it" {
  let path = write_temp("py", "print(1)\n")
  assert_true(path != "")
  assert_true(path.has_suffix(".py"))
  assert_true(path_exists(path))
  let data = @fs.read_file(path) catch { _ => return fail("read temp failed") }
  assert_eq(@utf8.decode_lossy(data.binary()), "print(1)\n")
  remove_file(path)
  assert_false(path_exists(path))
  remove_file(path)
}

///|
async test "write_temp adds a UTF-8 BOM for ps1 scripts" {
  let path = write_temp("ps1", "Write-Output 1\n")
  defer remove_file(path)
  assert_true(path.has_suffix(".ps1"))
  let data = @fs.read_file(path) catch { _ => return fail("read temp failed") }
  let bytes = data.binary()
  assert_true(bytes.length() >= 3)
  assert_eq(bytes.at(0).to_int(), 0xef)
  assert_eq(bytes.at(1).to_int(), 0xbb)
  assert_eq(bytes.at(2).to_int(), 0xbf)
  let body : Array[Byte] = []
  let mut i = 3
  while i < bytes.length() {
    body.push(bytes.at(i))
    i += 1
  }
  assert_eq(@utf8.decode_lossy(Bytes::from_array(body)), "Write-Output 1\n")
}

///|
async test "write_temp sanitizes the extension to alphanumerics" {
  let path = write_temp("j s/x", "1")
  defer remove_file(path)
  assert_true(path.has_suffix(".j"))
}

///|
async test "which returns an empty string for a missing program" {
  assert_eq(which("cm-no-such-program-xyz"), "")
  assert_eq(which(""), "")
}

///|
#cfg(not(platform="windows"))
async test "which resolves an executable absolute path" {
  let dir = @fs.tmpdir(prefix="cm_exec_which_")
  defer (@fs.rmdir(dir, recursive=true) catch { _ => () })
  let path = dir + "/tool.sh"
  @fs.write_file(
    path,
    "#!/bin/sh\nexit 0\n",
    create_mode=CreateNew,
    permission=0o755,
  )
  assert_eq(which(path), path)
  let not_exec = dir + "/plain.txt"
  @fs.write_file(not_exec, "x")
  assert_eq(which(not_exec), "")
  assert_true(which("sh") != "")
}

///|
#cfg(not(platform="windows"))
test "git_bash is empty on POSIX" {
  assert_eq(git_bash(), "")
}

///|
fn test_bytes_of(values : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for value in values {
    out.push(value.to_byte())
  }
  Bytes::from_array(out)
}

///|
test "normalize_captured_output strips UTF-8 BOM and keeps plain UTF-8" {
  assert_eq(@utf8.decode_lossy(test_bytes_of([104, 105])), "hi")
  assert_eq(normalize_captured_output(test_bytes_of([104, 105])), "hi")
  assert_eq(
    normalize_captured_output(test_bytes_of([0xef, 0xbb, 0xbf, 104, 105])),
    "hi",
  )
}

///|
test "normalize_captured_output decodes UTF-16 LE and BE BOM" {
  assert_eq(
    normalize_captured_output(
      test_bytes_of([0xff, 0xfe, 104, 0, 105, 0, 10, 0]),
    ),
    "hi\n",
  )
  assert_eq(
    normalize_captured_output(
      test_bytes_of([0xfe, 0xff, 0x4e, 0x2d, 0x65, 0x87]),
    ),
    "中文",
  )
}

///|
test "normalize_captured_output handles surrogates, NUL units, and odd tails" {
  assert_eq(
    normalize_captured_output(
      test_bytes_of([0xff, 0xfe, 0x3d, 0xd8, 0x00, 0xde]),
    ),
    "😀",
  )
  assert_eq(
    normalize_captured_output(test_bytes_of([0xff, 0xfe, 97, 0, 0, 0, 98, 0])),
    "ab",
  )
  assert_eq(
    normalize_captured_output(test_bytes_of([0xff, 0xfe, 97, 0, 0x99])),
    "a",
  )
}

///|
test "normalize_captured_output replaces unpaired surrogates" {
  assert_eq(
    normalize_captured_output(test_bytes_of([0xff, 0xfe, 0x00, 0xd8])),
    "�",
  )
  assert_eq(
    normalize_captured_output(test_bytes_of([0xff, 0xfe, 0x00, 0xde])),
    "�",
  )
  assert_eq(
    normalize_captured_output(test_bytes_of([0xff, 0xfe, 0x3d, 0xd8, 97, 0])),
    "�a",
  )
}
