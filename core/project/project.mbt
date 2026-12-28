// Project resolution.

///|
#cfg(platform="windows")
fn is_windows_host() -> Bool {
  true
}

///|
#cfg(not(platform="windows"))
fn is_windows_host() -> Bool {
  false
}

///|
pub suberror ProjectError {
  ProjectError(String)
}

///|
/// Resolved project identity.
/// - `worktree`: realpath(git toplevel) for a git checkout, otherwise realpath(cwd).
/// - `root`: same as `worktree`.
/// - `common_dir`: realpath(git common dir) for git, otherwise the project directory.
/// - `project_key`: first 16 hex chars of sha256(UTF-8 bytes of `common_dir`).
pub struct Project {
  root : String
  worktree : String
  project_key : String
  common_dir : String
}

///|
async fn realpath_opt(path : String) -> String? noraise {
  let raw = @fs.realpath(path) catch { _ => return None }
  let out = if is_windows_host() {
    // @fs.realpath keeps the extended prefix when the plain form is ambiguous.
    // Upstream Node hashing uses a normalized DOS path without that prefix.
    normalize_abs(raw, true) catch {
      _ => raw
    }
  } else {
    raw
  }
  if out == "" {
    None
  } else {
    Some(out)
  }
}

///|
/// 0 = missing, 1 = exists and is not a directory, 2 = directory.
async fn path_kind(path : String) -> Int32 noraise {
  let kind = @fs.kind(path) catch { _ => return 0 }
  if kind is Directory {
    2
  } else if kind is Unknown {
    0
  } else {
    1
  }
}

///|
async fn read_text_file(path : String) -> String noraise {
  let size = @fs.file_size(path) catch { _ => return "" }
  if size < 0L || size > 1048576L {
    return ""
  }
  let data = @fs.read_file(path) catch { _ => return "" }
  @utf8.decode_lossy(data.binary())
}

///|
fn current_dir() -> String raise ProjectError {
  match @env.current_dir() {
    Some(dir) => dir
    None => raise ProjectError("cannot determine current directory")
  }
}

///|
/// Realpath of `dir`, walking up to the nearest existing ancestor for absolute
/// paths (matching upstream `nearestRealDir`).
async fn nearest_real_dir(
  dir : String,
  windows : Bool,
) -> String raise ProjectError {
  if dir == "" {
    raise ProjectError("empty project directory")
  }
  if !is_absolute(dir, windows) {
    // Upstream resolves relative paths directly and fails when they do not exist.
    let abs = resolve_against(current_dir(), dir, windows)
    match realpath_opt(abs) {
      Some(real) => return real
      None => raise ProjectError("project directory does not exist: " + dir)
    }
  }
  let mut d = match root_of(dir, windows) {
    Some(_) => normalize_abs(dir, windows)
    None =>
      if windows {
        // Root-relative (\x, /x): path.resolve attaches the current drive root.
        resolve_against(current_dir(), dir, windows)
      } else {
        normalize_abs(dir, windows)
      }
  }
  let mut result = ""
  let mut found = false
  while !found {
    match realpath_opt(d) {
      Some(real) => {
        result = real
        found = true
      }
      None =>
        match parent_dir(d, windows) {
          Some(up) => d = up
          None => raise ProjectError("cannot resolve project directory: " + dir)
        }
    }
  }
  result
}

///|
/// Validate a `.git` entry and return the (lexically normalized) git dir for it.
/// A `.git` directory is accepted when it contains `HEAD`; a `.git` file must
/// start with `gitdir: ` and its target must contain `HEAD`. Invalid entries
/// are ignored so the search can continue upward (matching upstream).
async fn git_dir_at(dot_git : String, windows : Bool) -> String? noraise {
  let kind = path_kind(dot_git)
  let git_dir = if kind == 2 {
    dot_git
  } else if kind == 0 {
    return None
  } else {
    let text = read_text_file(dot_git)
    match first_line(text) {
      Some(line) => {
        if !line.has_prefix("gitdir: ") {
          return None
        }
        let rest = line[8:].to_owned()
        match parent_dir(dot_git, windows) {
          Some(parent) =>
            resolve_against(parent, rest, windows) catch {
              ProjectError(_) => return None
            }
          None => return None
        }
      }
      None => return None
    }
  }
  if path_kind(concat_path(git_dir, "HEAD", windows)) == 0 {
    None
  } else {
    Some(git_dir)
  }
}

///|
/// Walk from `start` upward looking for a valid `.git`. Returns (git dir, worktree).
async fn find_git(start : String, windows : Bool) -> (String, String)? noraise {
  let mut cur = start
  let mut result : (String, String)? = None
  let mut searching = true
  while searching {
    let dot_git = concat_path(cur, ".git", windows)
    match git_dir_at(dot_git, windows) {
      Some(git_dir) => {
        result = Some((git_dir, cur))
        searching = false
      }
      None =>
        match parent_dir(cur, windows) {
          Some(up) => cur = up
          None => searching = false
        }
    }
  }
  result
}

///|
/// Resolve the project for `cwd`.
///
/// - Git checkout (including linked worktrees): discover `.git` upward from the
///   nearest existing directory; `common_dir` is realpath(gitDir or the path in
///   its `commondir` file), `worktree` is realpath(toplevel), and
///   `project_key = sha256(common_dir).hex().slice(0, 16)`.
/// - Non-git directory: `root = worktree = common_dir = realpath(cwd)`, same key rule.
/// - A missing absolute `cwd` is replaced by its nearest existing ancestor.
pub async fn resolve(cwd : String) -> Project raise ProjectError {
  let windows = is_windows_host()
  let start = nearest_real_dir(cwd, windows)
  match find_git(start, windows) {
    Some((git_dir, worktree)) => {
      let common = match
        first_line(read_text_file(concat_path(git_dir, "commondir", windows))) {
        Some(common) => resolve_against(git_dir, common, windows)
        None => git_dir
      }
      let common_dir = match realpath_opt(common) {
        Some(real) => real
        None => raise ProjectError("cannot resolve git common dir: " + common)
      }
      let project_key = sha256_hex(@utf8.encode(common_dir))[:16].to_owned()
      { root: worktree, worktree, project_key, common_dir, }
    }
    None => {
      let project_key = sha256_hex(@utf8.encode(start))[:16].to_owned()
      { root: start, worktree: start, project_key, common_dir: start, }
    }
  }
}
