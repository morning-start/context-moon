///|
#cfg(target="native")
extern "C" fn exit(code : Int32) = "exit"

///|
/// Entry point shared by both executable names (`context-moon.exe` and the
/// `context-mode.exe` copy); behavior does not depend on the file name.
fn main {
  let outcome = evaluate(@env.args())
  if outcome.stdout != "" {
    println(outcome.stdout)
  }
  if outcome.stderr != "" {
    eprintln(outcome.stderr)
  }
  if outcome.code != 0 {
    exit(outcome.code)
  }
}
