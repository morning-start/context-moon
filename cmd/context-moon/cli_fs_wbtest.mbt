///|
async test "cli fs helpers round-trip" {
  let dir = @fs.tmpdir(prefix="cm_cli_fs_")
  let file = dir + "/sample.txt"
  let hidden = dir + "/.hidden"
  assert_false(file_exists(file))
  assert_true(write_file(file, "hello"))
  assert_true(file_exists(file))
  assert_eq(read_file(file), "hello")
  assert_true(write_file(file, "bye"))
  assert_eq(read_file(file), "bye")
  assert_true(write_file(file, ""))
  assert_eq(read_file(file), "")
  assert_true(write_file(hidden, "x"))
  let entries = list_dir(dir)
  assert_true(entries.contains("sample.txt"))
  assert_true(entries.contains(".hidden"))
  assert_false(file_exists(dir))
  assert_true(delete_file(file))
  assert_false(file_exists(file))
  assert_false(delete_file(file))
  @fs.rmdir(dir, recursive=true) catch {
    _ => ()
  }
}
