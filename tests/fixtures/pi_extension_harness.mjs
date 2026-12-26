import { pathToFileURL } from "node:url";
import { readFileSync } from "node:fs";

const exe = process.argv[2];
if (!exe) { console.error("missing exe"); process.exit(2); }
process.env.CONTEXT_MODE_BIN = exe;

const pkg = JSON.parse(readFileSync("hosts/pi/package.json", "utf8"));
function check(cond, name) { console.log((cond ? "PASS " : "FAIL ") + name); if (!cond) process.exitCode = 1; }
check(pkg.name === "context-mode" && pkg.type === "module" && Array.isArray(pkg.pi?.extensions) && pkg.pi.extensions.includes("./index.js"), "pi package identity");

const mod = await import(pathToFileURL(process.cwd() + "/hosts/pi/index.js").href);
const handlers = new Map();
const tools = new Map();
const pi = {
  on(name, fn) { handlers.set(name, fn); },
  registerTool(def) { tools.set(def.name, def); },
};
mod.default(pi);
const ctx = { cwd: process.cwd(), sessionManager: { getSessionId: () => "pi-session" } };

const start = await handlers.get("before_agent_start")({ systemPrompt: "base prompt" }, ctx);
check(typeof start?.systemPrompt === "string" && start.systemPrompt.includes("ctx_resume"), "SessionStart injects context into system prompt");
check(["ctx_search", "ctx_resume", "ctx_index", "ctx_stats"].every(n => tools.has(n)), "ctx tools registered");

const promptResult = await handlers.get("input")({ text: "pi prompt hook test" }, ctx);
check(promptResult === undefined, "input handler records silently");

const pre = await handlers.get("tool_call")({ toolName: "Read", toolCallId: "pi-pre-1", input: { file_path: "_build/m2/big.txt" } }, ctx);
check(pre && pre.block === true && typeof pre.reason === "string" && pre.reason.length > 0, "tool_call blocks unbounded large read");

const big = ("pibigtoken shared context line\n").repeat(500);
const patch = await handlers.get("tool_result")({ toolName: "Bash", toolCallId: "pi-post-1", input: { command: "cat pi-big" }, content: [{ type: "text", text: big }], structuredContent: { keep: true }, isError: false }, ctx);
check(patch && Array.isArray(patch.content) && patch.content[0]?.type === "text" && /indexed as/.test(patch.content[0].text || ""), "tool_result replaces with index pointer");
check(patch && patch.structuredContent?.keep === true, "tool_result preserves structuredContent");

const searchTool = tools.get("ctx_search");
const search = await searchTool.execute("pi-tool-1", { queries: ["pibigtoken"] }, undefined);
check(search && search.content?.[0]?.text?.includes("pibigtoken"), "registered ctx_search executes through tool bridge");

const ctxToolResult = await handlers.get("tool_result")({ toolName: "ctx_search", toolCallId: "pi-post-2", input: {}, content: "ctx output" }, ctx);
check(ctxToolResult === undefined, "ctx tool result is not re-indexed");

await handlers.get("session_compact")({}, ctx);
const afterCompact = await handlers.get("before_agent_start")({ systemPrompt: "base prompt" }, ctx);
check(afterCompact && typeof afterCompact.systemPrompt === "string", "post-compact before_agent_start returns a prompt patch");
await handlers.get("session_shutdown")({}, ctx);

if (process.exitCode) process.exit(process.exitCode);
console.log("PI_EXTENSION_OK");
