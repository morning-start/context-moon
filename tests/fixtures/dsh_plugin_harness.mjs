import { pathToFileURL } from "node:url";
import { readFileSync, existsSync } from "node:fs";

const exe = process.argv[2];
if (!exe) { console.error("missing exe"); process.exit(2); }
process.env.CONTEXT_MOON_BIN = exe;

function check(cond, name) { console.log((cond ? "PASS " : "FAIL ") + name); if (!cond) process.exitCode = 1; }
const pkg = JSON.parse(readFileSync("hosts/dsh/package.json", "utf8"));
check(pkg.name === "@morning-start/dsh-context-moon" && pkg.dsh?.bundle?.patch === "./cordis.patch.yml", "dsh package manifest");
check(typeof pkg.engines?.dsh === "string" && pkg.engines.dsh.length > 0, "dsh engines range");
check(Object.keys(pkg.dsh ?? {}).every((key) => ["bundle", "client", "profile"].includes(key)), "dsh manifest uses recognised fields");
const checks = JSON.parse(readFileSync("hosts/dsh/checks.json", "utf8"));
check(checks.standard === 2 && Array.isArray(checks.rules) && checks.rules.length > 0, "dsh project checks declared");
const patch = readFileSync("hosts/dsh/cordis.patch.yml", "utf8");
check(/\bid:\s*context-moon\b/.test(patch) && /name:\s*['"]@morning-start\/dsh-context-moon['"]/.test(patch), "dsh bundle patch row");
const en = JSON.parse(readFileSync("hosts/dsh/locale/en.json", "utf8"));
const zh = JSON.parse(readFileSync("hosts/dsh/locale/zh.json", "utf8"));
check(en.meta?.title && en.meta?.description && zh.meta?.title && zh.meta?.description, "dsh metadata locales");
check(!/dsh-context-enhance/.test(readFileSync("hosts/dsh/index.js", "utf8")), "dsh plugin has no enhance dependency");
check(existsSync("hosts/dsh/icon.svg") && readFileSync("hosts/dsh/icon.svg", "utf8").includes("<svg"), "dsh icon present");

const mod = await import(pathToFileURL(process.cwd() + "/hosts/dsh/index.js").href);
check(mod.name === "dsh-context-moon" && Array.isArray(mod.inject) && mod.inject.includes("tools") && !mod.inject.includes("workingDirectory"), "dsh plugin export");

const handlers = new Map();
const tools = new Map();
let disposerCalls = 0;
const ctx = {
  tools: { register(def) { tools.set(def.name, def); return () => { disposerCalls++; }; } },
  on(event, fn) { handlers.set(event, fn); return () => { disposerCalls++; }; },
  workingDirectory: { async ensure() { return process.cwd(); } },
  get(name) { return name === "workingDirectory" ? this.workingDirectory : undefined; },
};
const cleanup = mod.apply(ctx);
check(typeof cleanup === "function", "dsh apply returns cleanup");
const expected = ["ctx_execute", "ctx_batch", "ctx_index", "ctx_search", "ctx_resume", "ctx_stats", "ctx_doctor", "ctx_upgrade", "ctx_purge"];
check(expected.every((n) => tools.has(n)) && tools.size === expected.length, "dsh ctx tools registered");
const tool = tools.get("ctx_search");
check(tool && typeof tool.execute === "function" && typeof tool.output?.render === "function" && tool.parameters?.required?.includes("queries"), "dsh ctx_search tool shape");

const signal = new AbortController().signal;
const agent = { id: "dsh-session" };
const pre = handlers.get("tools/pre-execute");
const post = handlers.get("tools/post-execute");
check(typeof pre === "function" && typeof post === "function", "dsh tool hooks registered");

const preDeny = await pre({ agent, name: "Read", arguments: { file_path: "_build/m2/big.txt" }, callId: "dsh-pre-1", signal }, async () => ({ kind: "allow" }));
check(preDeny?.kind === "deny" && typeof preDeny.reason === "string" && preDeny.reason.length > 0, "dsh PreToolUse denies unbounded large read");
let nextCalled = false;
const preAllow = await pre({ agent, name: "Bash", arguments: { command: "echo hi" }, callId: "dsh-pre-2", signal }, async () => { nextCalled = true; return { kind: "allow" }; });
check(preAllow?.kind === "allow" && nextCalled, "dsh PreToolUse passes through and delegates next");

const big = ("dshbigtoken shared context line\n").repeat(500);
const postPatch = await post({ agent, name: "Bash", arguments: { command: "cat dsh-big" }, callId: "dsh-post-1", signal }, { isError: false, content: [{ type: "text", text: big }] }, async () => ({ kind: "accept" }));
check(postPatch?.kind === "accept" && Array.isArray(postPatch.content) && postPatch.content[0]?.type === "text" && /indexed as/.test(postPatch.content[0].text || ""), "dsh PostToolUse replaces large text result with pointer");

const big2 = ("dshimgtoken shared context line\n").repeat(500);
const postImage = await post({ agent, name: "Read", arguments: { file_path: "x" }, callId: "dsh-post-2", signal }, { isError: false, content: [{ type: "text", text: big2 }, { type: "image", source: { type: "base64", media_type: "image/png", data: "AA==" } }] }, async () => ({ kind: "accept" }));
check(postImage?.kind === "accept" && postImage.content === undefined, "dsh PostToolUse preserves non-text results");

const toolResult = await tool.execute({ queries: ["dshbigtoken"] }, { agent, signal });
check(toolResult && typeof toolResult.text === "string" && toolResult.text.includes("dshbigtoken"), "dsh ctx_search executes through bridge");

let ctxNextCalled = false;
const ctxPost = await post({ agent, name: "ctx_search", arguments: {}, callId: "dsh-post-3", signal }, { isError: false, content: [{ type: "text", text: "ctx output" }] }, async () => { ctxNextCalled = true; return { kind: "accept" }; });
check(ctxNextCalled && ctxPost?.kind === "accept" && ctxPost.content === undefined, "dsh ctx tool results are not re-indexed");

cleanup();
check(disposerCalls === expected.length + 2, "dsh cleanup disposes tools and hooks");
if (process.exitCode) process.exit(process.exitCode);
console.log("DSH_EXTENSION_OK");
