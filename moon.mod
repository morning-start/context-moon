// Learn more about moon.mod configuration:
// https://docs.moonbitlang.com/en/latest/toolchain/moon/module.html
//
// To add a dependency, run this command in your terminal:
//   moon add moonbitlang/x

name = "morning-start/context-moon"

version = "0.1.0"

readme = "README.mbt.md"

repository = "https://github.com/morning-start/context-moon"

license = "Apache-2.0"

keywords = [ "context-mode", "claude-code", "codex", "dsh", "moonbit" ]

preferred_target = "native"

description = "MoonBit-native Context Mode replacement for Claude Code, Codex, and DSH."

import {
  "moonbitlang/async@0.22.7",
}
