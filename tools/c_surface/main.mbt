// Single-source C surface ratchet checker (replaces the Python/PowerShell
// scripts). Run from the repository root: moon run --target native tools/c_surface

///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
suberror GateError {
  GateError(String)
}

///|
fn json_strings(value : Json?) -> Array[String] {
  let out : Array[String] = []
  match value {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(text) => out.push(text)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn json_files(value : Json?) -> Map[String, Int32] {
  let out : Map[String, Int32] = Map([])
  match value {
    Some(Json::Object(map)) =>
      for entry in map.iter() {
        match entry.1 {
          Json::Number(n, ..) => out.set(entry.0, n.to_int())
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn count_lines(data : Bytes) -> Int32 {
  let n = data.length()
  if n == 0 {
    return 0
  }
  let mut lines = 0
  for byte in data {
    if byte == b'\n' {
      lines += 1
    }
  }
  if data.at(n - 1) != b'\n' {
    lines += 1
  }
  lines
}

///|
async fn collect_c_files(
  rel_dir : String,
  ignore : Array[String],
  out : Array[String],
) -> Unit raise GateError {
  let dir = if rel_dir == "" { "." } else { rel_dir }
  let names = @fs.readdir(dir, include_hidden=true) catch {
    _ =>
      raise GateError(
        "FAIL cannot read directory: " +
        (if rel_dir == "" { "." } else { rel_dir }),
      )
  }
  for name in names {
    if ignore.contains(name) {
      continue
    }
    let child_rel = if rel_dir == "" { name } else { rel_dir + "/" + name }
    let kind = @fs.kind(child_rel) catch {
      _ => raise GateError("FAIL cannot stat: " + child_rel)
    }
    match kind {
      Directory => collect_c_files(child_rel, ignore, out)
      Regular => if name.has_suffix(".c") { out.push(child_rel) }
      _ => ()
    }
  }
}

///|
async fn run_gate() -> Unit raise GateError {
  let baseline_data = @fs.read_file("tests/c-surface.json") catch {
    _ => raise GateError("FAIL cannot read tests/c-surface.json")
  }
  let baseline_text = @utf8.decode_lossy(baseline_data.binary())
  let parsed = @json.parse(baseline_text) catch {
    _ => raise GateError("FAIL cannot parse tests/c-surface.json")
  }
  let baseline = match parsed {
    Json::Object(map) => map
    _ => raise GateError("FAIL tests/c-surface.json is not a JSON object")
  }
  let ignore = json_strings(baseline.get("ignore_dirs"))
  let exempt = json_strings(baseline.get("exempt"))
  let expected = json_files(baseline.get("files"))

  let actual_paths : Array[String] = []
  collect_c_files("", ignore, actual_paths)
  actual_paths.sort_by(fn(a, b) { a.lexical_compare(b) })
  let actual : Map[String, Int32] = Map([])
  for rel in actual_paths {
    if exempt.contains(rel) {
      continue
    }
    let data = @fs.read_file(rel) catch {
      _ => raise GateError("FAIL cannot read " + rel)
    }
    actual.set(rel, count_lines(data.binary()))
  }

  let mut failed = false
  let keys : Array[String] = []
  for key in actual.keys() {
    keys.push(key)
  }
  keys.sort_by(fn(a, b) { a.lexical_compare(b) })
  for rel in keys {
    let count = actual.get(rel).unwrap()
    match expected.get(rel) {
      None => {
        println(
          "FAIL new C file: " + rel + " (" + count.to_string() + " lines)",
        )
        failed = true
      }
      Some(limit) =>
        if count > limit {
          println(
            "FAIL C file grew: " +
            rel +
            " is " +
            count.to_string() +
            " lines, limit " +
            limit.to_string(),
          )
          failed = true
        } else {
          println(
            "PASS " + rel + " " + count.to_string() + "/" + limit.to_string(),
          )
        }
    }
  }

  let expected_keys : Array[String] = []
  for key in expected.keys() {
    expected_keys.push(key)
  }
  expected_keys.sort_by(fn(a, b) { a.lexical_compare(b) })
  for rel in expected_keys {
    if !actual.contains(rel) {
      println("FAIL stale C baseline entry: " + rel)
      failed = true
    }
  }
  if failed {
    raise GateError("C_SURFACE_FAILED")
  }
  println("C_SURFACE_OK")
}

///|
async fn main {
  run_gate() catch {
    GateError(msg) => {
      println(msg)
      exit(1)
    }
  }
}
