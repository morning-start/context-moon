///|
test "no args prints help and exits 0" {
  let o = evaluate(["context-moon"])
  assert_eq(o.code, 0)
  assert_eq(o.stderr, "")
  assert_true(o.stdout.has_prefix("context-moon 0.1.0"))
  assert_true(o.stdout.contains("usage: context-moon [command | option]"))
}

///|
test "version forms are equivalent" {
  let expected = "context-moon 0.1.0"
  for
    argv in [
      ["context-moon", "--version"],
      ["context-moon", "-v"],
      ["context-moon", "version"],
    ] {
    let o = evaluate(argv)
    assert_eq(o.code, 0)
    assert_eq(o.stdout, expected)
    assert_eq(o.stderr, "")
  }
}

///|
test "help forms are equivalent" {
  let expected = help_text()
  for
    argv in [
      ["context-moon", "--help"],
      ["context-moon", "-h"],
      ["context-moon", "help"],
    ] {
    let o = evaluate(argv)
    assert_eq(o.code, 0)
    assert_eq(o.stdout, expected)
    assert_eq(o.stderr, "")
  }
}

///|
test "help and version text do not depend on argv[0]" {
  for
    argv in [
      [["context-mode", "--version"], ["context-moon", "--version"]],
      [
        ["C:\\bin\\context-mode.exe", "--help"],
        ["C:\\bin\\context-moon.exe", "--help"],
      ],
      [["context-mode"], ["context-moon"]],
    ] {
    let a = evaluate(argv[0])
    let b = evaluate(argv[1])
    assert_eq(a.code, b.code)
    assert_eq(a.stdout, b.stdout)
    assert_eq(a.stderr, b.stderr)
  }
}

///|
test "unknown argument prints usage to stderr and exits 2" {
  let o = evaluate(["context-moon", "--bogus"])
  assert_eq(o.code, 2)
  assert_eq(o.stdout, "")
  assert_true(o.stderr.contains("unknown argument '--bogus'"))
  assert_true(o.stderr.contains("usage: context-moon"))
}

///|
test "extra argument after a known flag is a usage error" {
  let o = evaluate(["context-moon", "--version", "extra"])
  assert_eq(o.code, 2)
  assert_true(o.stderr.contains("unknown argument 'extra'"))
  assert_true(o.stdout == "")
}

///|
test "--invoked-name reports argv[0] basename without .exe" {
  let o = evaluate([
    "C:\\Program Files\\context-moon\\context-mode.exe", "--invoked-name",
  ])
  assert_eq(o.code, 0)
  assert_eq(o.stderr, "")
  assert_true(
    o.stdout.contains(
      "invoked-path: C:\\Program Files\\context-moon\\context-mode.exe",
    ),
  )
  assert_true(o.stdout.contains("invoked-name: context-mode"))
}

///|
test "executable_name handles separators, case, and no extension" {
  assert_eq(executable_name("C:\\bin\\context-moon.exe"), "context-moon")
  assert_eq(executable_name("C:\\bin\\context-mode.EXE"), "context-mode")
  assert_eq(executable_name("/usr/local/bin/context-mode"), "context-mode")
  assert_eq(executable_name("context-moon.exe"), "context-moon")
  assert_eq(executable_name("context-mode"), "context-mode")
}
