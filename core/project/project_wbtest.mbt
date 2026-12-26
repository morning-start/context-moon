// Whitebox tests for core/project: SHA-256 vectors, path helpers, and project
// resolution against temp directories / fake git layouts.

///|
#borrow(prefix)
extern "c" fn cm_project_make_temp_dir_raw(prefix : Bytes) -> Bytes = "cm_project_make_temp_dir"

///|
#borrow(path)
extern "c" fn cm_project_mkdir_raw(path : Bytes) -> Int32 = "cm_project_mkdir"

///|
#borrow(path, content)
extern "c" fn cm_project_write_file_raw(path : Bytes, content : Bytes) -> Int32 = "cm_project_write_file"

///|
#borrow(path)
extern "c" fn cm_project_remove_tree_raw(path : Bytes) -> Int32 = "cm_project_remove_tree"

///|
fn make_dir(path : String) -> Unit raise {
  if cm_project_mkdir_raw(@utf8.encode(path)) != 0 {
    fail("mkdir failed: " + path)
  }
}

///|
fn write_text(path : String, content : String) -> Unit raise {
  if cm_project_write_file_raw(@utf8.encode(path), @utf8.encode(content)) != 0 {
    fail("write failed: " + path)
  }
}

///|
fn new_temp_dir(prefix : String) -> String raise {
  let raw = cm_project_make_temp_dir_raw(@utf8.encode(prefix))
  if raw.length() == 0 {
    fail("cannot create temp dir")
  }
  @utf8.decode_lossy(raw)
}

///|
fn remove_tree(path : String) -> Unit {
  let _ = cm_project_remove_tree_raw(@utf8.encode(path))
}

///|
fn is_windows() -> Bool {
  cm_project_is_windows_raw() != 0
}

///|
fn sep() -> String {
  if is_windows() {
    "\\"
  } else {
    "/"
  }
}

///|
fn real_of(path : String) -> String raise {
  match realpath_opt(path) {
    Some(r) => r
    None => fail("realpath failed: " + path)
  }
}

///|
fn must_resolve(path : String) -> Project raise {
  resolve(path) catch {
    ProjectError(msg) => fail("resolve failed for " + path + ": " + msg)
  }
}

///|
fn norm(path : String, windows : Bool) -> String raise {
  normalize_abs(path, windows) catch {
    ProjectError(msg) => fail("normalize failed for " + path + ": " + msg)
  }
}

///|
fn resolve_with(base : String, path : String, windows : Bool) -> String raise {
  resolve_against(base, path, windows) catch {
    ProjectError(msg) => fail("resolve_against failed for " + path + ": " + msg)
  }
}

///|
fn key_of(path : String) -> String {
  sha256_hex(@utf8.encode(path))[:16].to_owned()
}

///|
test "sha256 known vectors" {
  assert_eq(
    sha256_hex(@utf8.encode("")),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    sha256_hex(@utf8.encode("abc")),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    sha256_hex(
      @utf8.encode("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
    ),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
  assert_eq(
    sha256_hex(@utf8.encode("The quick brown fox jumps over the lazy dog")),
    "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592",
  )
  assert_eq(
    sha256_hex(@utf8.encode("a".repeat(1000))),
    "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3",
  )
  assert_eq(
    sha256_hex(@utf8.encode("a".repeat(55))),
    "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318",
  )
  assert_eq(
    sha256_hex(@utf8.encode("a".repeat(56))),
    "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a",
  )
  assert_eq(
    sha256_hex(@utf8.encode("a".repeat(64))),
    "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb",
  )
}

///|
test "sha256 utf-8 multibyte input" {
  // sha256(UTF-8 bytes of the two Chinese characters) — verified with Node crypto.
  assert_eq(
    sha256_hex(@utf8.encode("中文")),
    "72726d8818f693066ceb69afa364218b692e62ea92b385782363780f47529c21",
  )
}

///|
test "windows absolute path normalization" {
  assert_eq(
    norm("E:\\Workplace\\AI\\context-moon", true),
    "E:\\Workplace\\AI\\context-moon",
  )
  assert_eq(
    norm("E:/Workplace/AI/context-moon/.", true),
    "E:\\Workplace\\AI\\context-moon",
  )
  assert_eq(norm("E:\\a\\b\\..\\c\\", true), "E:\\a\\c")
  assert_eq(norm("E:\\", true), "E:\\")
  assert_eq(norm("E:\\a\\..\\..\\b", true), "E:\\b")
  assert_eq(norm("\\\\?\\E:\\a\\b", true), "E:\\a\\b")
  assert_eq(
    norm("\\\\?\\UNC\\server\\share\\a\\..\\b", true),
    "\\\\server\\share\\b",
  )
  assert_eq(norm("\\\\server\\share\\x\\..\\y", true), "\\\\server\\share\\y")
  assert_eq(norm("\\\\server\\share", true), "\\\\server\\share")
}

///|
test "posix absolute path normalization" {
  assert_eq(norm("/a/b/../c/", false), "/a/c")
  assert_eq(norm("/", false), "/")
  assert_eq(norm("/..", false), "/")
  assert_eq(norm("/a/./b", false), "/a/b")
}

///|
test "is_absolute and root_of" {
  assert_true(is_absolute("E:\\a", true))
  assert_true(is_absolute("E:/a", true))
  assert_true(is_absolute("\\a", true))
  assert_true(is_absolute("/a", true))
  assert_true(is_absolute("\\\\server\\share", true))
  assert_false(is_absolute("E:a", true))
  assert_false(is_absolute("a\\b", true))
  assert_false(is_absolute("", true))
  assert_true(is_absolute("/a", false))
  assert_false(is_absolute("a", false))
  assert_false(is_absolute("E:\\a", false))
  assert_eq(root_of("E:\\a\\b", true), Some("E:\\"))
  assert_eq(root_of("\\\\server\\share\\a", true), Some("\\\\server\\share"))
  assert_eq(root_of("/a", false), Some("/"))
  assert_eq(root_of("relative", true), None)
}

///|
test "resolve_against follows path.resolve semantics" {
  assert_eq(resolve_with("E:\\a\\b", "..\\c", true), "E:\\a\\c")
  assert_eq(resolve_with("E:\\a\\b", "E:/x/./y", true), "E:\\x\\y")
  assert_eq(resolve_with("E:\\a\\b", "\\x", true), "E:\\x")
  assert_eq(resolve_with("E:\\a\\b", "E:rel", true), "E:\\a\\b\\rel")
  assert_eq(resolve_with("E:\\a\\b", "", true), "E:\\a\\b")
  assert_eq(resolve_with("/a/b", "../c", false), "/a/c")
  assert_eq(resolve_with("/a/b", "/x", false), "/x")
}

///|
test "parent_dir walks to drive, UNC, and POSIX roots" {
  assert_eq(parent_dir("E:\\a\\b", true), Some("E:\\a"))
  assert_eq(parent_dir("E:\\a", true), Some("E:\\"))
  assert_eq(parent_dir("E:\\", true), None)
  assert_eq(parent_dir("\\\\server\\share", true), None)
  assert_eq(parent_dir("\\\\server\\share\\a", true), Some("\\\\server\\share"))
  assert_eq(
    parent_dir("\\\\server\\share\\a\\b", true),
    Some("\\\\server\\share\\a"),
  )
  assert_eq(parent_dir("/a/b", false), Some("/a"))
  assert_eq(parent_dir("/a", false), Some("/"))
  assert_eq(parent_dir("/", false), None)
}

///|
test "first_line trims and splits like upstream" {
  assert_eq(first_line("abc\ndef\n"), Some("abc"))
  assert_eq(first_line("  abc  \r\nrest"), Some("abc"))
  assert_eq(
    first_line("gitdir: ../main/.git/worktrees/wt\r\n"),
    Some("gitdir: ../main/.git/worktrees/wt"),
  )
  assert_eq(first_line(""), None)
  assert_eq(first_line("\nfoo"), None)
  assert_eq(first_line("   \t\r\nfoo"), None)
}

///|
test "resolve non-git directory and missing descendants" {
  let t = new_temp_dir("cm_project_nogit_")
  let s = sep()
  let p = must_resolve(t)
  let real = real_of(t)
  assert_eq(p.root, real)
  assert_eq(p.worktree, real)
  assert_eq(p.common_dir, real)
  assert_eq(p.project_key, key_of(real))
  assert_eq(p.project_key.length(), 16)
  // Missing absolute descendants fall back to the nearest existing parent.
  let missing = t + s + "no_such_dir" + s + "deeper"
  let q = must_resolve(missing)
  assert_eq(q.root, real)
  assert_eq(q.worktree, real)
  assert_eq(q.common_dir, real)
  assert_eq(q.project_key, p.project_key)
  // Spellings that differ only by slash direction / dot segments / trailing sep.
  let variant = t.replace_all(old="\\", new="/") + "/./"
  let v = must_resolve(variant)
  assert_eq(v.project_key, p.project_key)
  // A nested non-git directory with no ancestor .git is its own project.
  let inner = t + s + "inner"
  make_dir(inner)
  let r = must_resolve(inner)
  let inner_real = real_of(inner)
  assert_eq(r.root, inner_real)
  assert_eq(r.worktree, inner_real)
  assert_eq(r.common_dir, inner_real)
  assert_eq(r.project_key, key_of(inner_real))
  assert_true(r.project_key != p.project_key)
  remove_tree(t)
}

///|
test "resolve plain git repository and nested/missing paths" {
  let t = new_temp_dir("cm_project_git_")
  let s = sep()
  let repo = t + s + "repo"
  let dotgit = repo + s + ".git"
  let nested = repo + s + "a" + s + "b"
  make_dir(repo)
  make_dir(dotgit)
  make_dir(repo + s + "a")
  make_dir(nested)
  write_text(dotgit + s + "HEAD", "ref: refs/heads/main\n")
  let p = must_resolve(nested)
  let repo_real = real_of(repo)
  let common_real = real_of(dotgit)
  assert_eq(p.root, repo_real)
  assert_eq(p.worktree, repo_real)
  assert_eq(p.common_dir, common_real)
  assert_eq(p.project_key, key_of(common_real))
  // A missing child inside the checkout resolves to the checkout.
  let q = must_resolve(repo + s + "missing" + s + "child")
  assert_eq(q.project_key, p.project_key)
  assert_eq(q.root, repo_real)
  // The repo root itself and a forward-slash spelling agree.
  let root_p = must_resolve(repo.replace_all(old="\\", new="/") + "/")
  assert_eq(root_p.project_key, p.project_key)
  remove_tree(t)
}

///|
test "resolve linked worktree via .git file and commondir" {
  let t = new_temp_dir("cm_project_wt_")
  let s = sep()
  let main = t + s + "main"
  let main_git = main + s + ".git"
  let worktrees = main_git + s + "worktrees"
  let admin = worktrees + s + "wt"
  let wt = t + s + "wt"
  make_dir(main)
  make_dir(main_git)
  make_dir(worktrees)
  make_dir(admin)
  make_dir(wt)
  write_text(main_git + s + "HEAD", "ref: refs/heads/main\n")
  write_text(admin + s + "HEAD", "ref: refs/heads/wt\n")
  write_text(admin + s + "commondir", "../..\n")
  // Relative gitdir pointer, as written by git when relative worktree paths are used.
  write_text(wt + s + ".git", "gitdir: ../main/.git/worktrees/wt\n")
  let p = must_resolve(wt)
  let main_git_real = real_of(main_git)
  let wt_real = real_of(wt)
  assert_eq(p.root, wt_real)
  assert_eq(p.worktree, wt_real)
  assert_eq(p.common_dir, main_git_real)
  assert_eq(p.project_key, key_of(main_git_real))
  // Resolving from the main checkout yields the same project key.
  let main_p = must_resolve(main + s + "somewhere" + s + "missing")
  assert_eq(main_p.project_key, p.project_key)
  assert_eq(main_p.common_dir, main_git_real)
  // Absolute gitdir pointer in a second linked worktree.
  let wt2 = t + s + "wt2"
  make_dir(wt2)
  write_text(wt2 + s + ".git", "gitdir: " + admin + "\r\n")
  let p2 = must_resolve(wt2)
  assert_eq(p2.root, real_of(wt2))
  assert_eq(p2.common_dir, main_git_real)
  assert_eq(p2.project_key, p.project_key)
  remove_tree(t)
}

///|
test "resolve .git file without commondir uses its gitdir" {
  // Submodule-style: gitdir has HEAD but no commondir file.
  let t = new_temp_dir("cm_project_sub_")
  let s = sep()
  let sub = t + s + "sub"
  let sub_git = sub + s + ".git"
  let modules = t + s + "super" + s + ".git" + s + "modules" + s + "sub"
  make_dir(sub)
  make_dir(t + s + "super")
  make_dir(t + s + "super" + s + ".git")
  make_dir(t + s + "super" + s + ".git" + s + "modules")
  make_dir(modules)
  write_text(modules + s + "HEAD", "ref: refs/heads/main\n")
  write_text(sub_git, "gitdir: ../super/.git/modules/sub\n")
  let p = must_resolve(sub)
  let modules_real = real_of(modules)
  assert_eq(p.root, real_of(sub))
  assert_eq(p.worktree, real_of(sub))
  assert_eq(p.common_dir, modules_real)
  assert_eq(p.project_key, key_of(modules_real))
  remove_tree(t)
}

///|
test "invalid .git entries are ignored (non-git fallback)" {
  let t = new_temp_dir("cm_project_bad_")
  let s = sep()
  // A .git file that is not a gitdir pointer.
  let d1 = t + s + "badfile"
  make_dir(d1)
  write_text(d1 + s + ".git", "not a git pointer\n")
  let p1 = must_resolve(d1)
  assert_eq(p1.root, real_of(d1))
  assert_eq(p1.project_key, key_of(real_of(d1)))
  // A .git directory without HEAD.
  let d2 = t + s + "emptygit"
  make_dir(d2)
  make_dir(d2 + s + ".git")
  let p2 = must_resolve(d2)
  assert_eq(p2.root, real_of(d2))
  assert_eq(p2.project_key, key_of(real_of(d2)))
  remove_tree(t)
}

///|
test "this repository resolves to the upstream-compatible project key" {
  let repo = "E:\\Workplace\\AI\\context-moon"
  if is_windows() && path_kind(repo + "\\.git") != 0 {
    let p = must_resolve(repo)
    assert_eq(p.project_key, "5cda1540e92d2396")
    assert_eq(p.root, "E:\\Workplace\\AI\\context-moon")
    assert_eq(p.worktree, "E:\\Workplace\\AI\\context-moon")
    assert_eq(p.common_dir, "E:\\Workplace\\AI\\context-moon\\.git")
  }
}
