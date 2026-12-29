import { spawn } from "node:child_process";

const BIN = process.env.CONTEXT_MOON_BIN || process.env.CONTEXT_MODE_BIN || "context-moon";
const HOOK_TIMEOUT_MS = 10000;
const TOOL_TIMEOUT_MS = 600000;
const MISSING_BIN_HINT =
  `context-moon executable not found (tried "${BIN}"). Install context-moon and put it on PATH, or set CONTEXT_MOON_BIN to the executable path.`;

const OUTPUT_SCHEMA = {
  type: "object",
  properties: { text: { type: "string" } },
  required: ["text"],
  additionalProperties: false,
};

function parseJson(text) {
  try { return JSON.parse(text); } catch { return null; }
}

function isCtxTool(name) {
  return typeof name === "string" && /^(?:mcp__.*__)?ctx_/.test(name);
}

function runCli(args, input, cwd, signal, timeoutMs) {
  return new Promise((resolve) => {
    let settled = false;
    let timer = null;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      if (timer !== null) clearTimeout(timer);
      resolve(result);
    };
    const needsShell = process.platform === "win32" && /\.(cmd|bat)$/i.test(BIN);
    let child;
    try {
      child = spawn(BIN, args, { cwd, env: process.env, stdio: ["pipe", "pipe", "pipe"], windowsHide: true, shell: needsShell });
    } catch (err) {
      finish({ ok: false, stdout: "", stderr: "", error: err instanceof Error ? err.message : String(err) });
      return;
    }
    let stdout = "";
    let stderr = "";
    // A child that exits before reading its stdin must not surface an unhandled
    // EPIPE error in the DSH host process; the close event still reports failure.
    child.stdin.on("error", () => {});
    timer = setTimeout(() => {
      try { child.kill(); } catch {}
      finish({ ok: false, stdout, stderr, error: "timeout" });
    }, timeoutMs);
    if (signal) {
      if (signal.aborted) {
        try { child.kill(); } catch {}
        finish({ ok: false, stdout: "", stderr: "", error: "aborted" });
        return;
      }
      signal.addEventListener("abort", () => {
        try { child.kill(); } catch {}
        finish({ ok: false, stdout, stderr, error: "aborted" });
      }, { once: true });
    }
    child.on("error", (err) => {
      const message = err && err.code === "ENOENT"
        ? MISSING_BIN_HINT
        : (err instanceof Error ? err.message : String(err));
      finish({ ok: false, stdout, stderr, error: message });
    });
    child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
    child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
    child.on("close", (code) => finish({ ok: code === 0, stdout, stderr, error: code === 0 ? "" : "exit " + code }));
    try {
      if (input === null || input === undefined) child.stdin.end();
      else { child.stdin.write(input); child.stdin.end(); }
    } catch {}
  });
}

async function workingDirectoryOf(ctx, agent, signal) {
  const wd = typeof ctx.get === "function" ? ctx.get("workingDirectory") : undefined;
  if (!wd || typeof wd.ensure !== "function") throw new Error("DSH workingDirectory service is unavailable");
  const cwd = await wd.ensure(agent, signal);
  if (typeof cwd !== "string" || cwd === "") throw new Error("DSH working directory is unavailable");
  return cwd;
}

async function runHook(payload, cwd, signal) {
  const result = await runCli(["hook", "--agent", "dsh"], JSON.stringify(payload), cwd, signal, HOOK_TIMEOUT_MS);
  if (!result.ok) return null;
  const text = result.stdout.trim();
  return text === "" ? null : parseJson(text);
}

async function runTool(name, args, sessionId, cwd, signal) {
  const result = await runCli(
    ["tool", "--agent", "dsh", "--name", name, "--session", sessionId, "--cwd", cwd],
    JSON.stringify(args && typeof args === "object" ? args : {}),
    cwd, signal, TOOL_TIMEOUT_MS,
  );
  const parsed = result.ok ? parseJson(result.stdout) : null;
  if (!parsed || typeof parsed !== "object") {
    return { text: result.stderr.trim() || result.error || "context-moon tool bridge failed", isError: true };
  }
  return parsed;
}

const NO_PARAMS = { type: "object", properties: {}, required: [], additionalProperties: false };

const TOOL_SPECS = [
  {
    name: "ctx_execute",
    description: "Run a short program or shell command in the project directory and return its bounded output. Set intent when the output may be large so matching lines come back and the full output stays searchable.",
    parameters: {
      type: "object",
      properties: {
        language: { type: "string", description: "shell, powershell, javascript, typescript, python, or a program on PATH." },
        code: { type: "string", description: "Code or script to run." },
        file: { type: "string", description: "Optional local file path exposed as CTX_FILE." },
        intent: { type: "string", description: "What you need from the output." },
        timeoutMs: { type: "integer", description: "Timeout in milliseconds (default and maximum 600000)." },
        background: { type: "boolean", description: "Start in the background and return its pid." },
        summary: { type: "boolean", description: "Include exit status and a code echo." },
      },
      required: ["language", "code"],
      additionalProperties: false,
    },
    safe: false,
  },
  {
    name: "ctx_batch",
    description: "Run several shell commands, index their combined output, and answer several search queries over it in one call.",
    parameters: {
      type: "object",
      properties: {
        commands: { type: "array", items: { type: "string" }, description: "Shell commands to run in order." },
        queries: { type: "array", items: { type: "string" }, description: "Queries to answer over the combined output." },
      },
      required: ["commands", "queries"],
      additionalProperties: false,
    },
    safe: false,
  },
  {
    name: "ctx_index",
    description: "Index text, a file path, or a named source into the shared Context Mode database so it can be searched later.",
    parameters: {
      type: "object",
      properties: {
        content: { type: "string", description: "Text content to index." },
        path: { type: "string", description: "Local file path to index." },
        url: { type: "string", description: "URL to fetch and index (not supported yet)." },
        source: { type: "string", description: "Optional source label." },
      },
      required: [],
      additionalProperties: false,
    },
    safe: false,
  },
  {
    name: "ctx_search",
    description: "Search indexed content in the current session, worktree, or project scope.",
    parameters: {
      type: "object",
      properties: {
        queries: { type: "array", items: { type: "string" }, description: "List of query strings." },
        scope: { type: "string", enum: ["session", "worktree", "project"], description: "Search scope (default: worktree)." },
        source: { type: "string", description: "Only search this source label." },
        offset: { type: "number", description: "Skip this many hits (relevance) or lines (source)." },
        sort: { type: "string", enum: ["relevance", "timeline"], description: "Result order (default: relevance)." },
        after: { type: "number", description: "Millisecond timestamp cursor for sort=timeline." },
      },
      required: ["queries"],
      additionalProperties: false,
    },
    safe: true,
  },
  {
    name: "ctx_resume",
    description: "Return a compact summary of the current session, or the full event at a given sequence number.",
    parameters: {
      type: "object",
      properties: {
        seq: { type: "number", description: "Optional event sequence to read in full." },
      },
      required: [],
      additionalProperties: false,
    },
    safe: true,
  },
  {
    name: "ctx_stats",
    description: "Report bytes kept out of the context window and row counts for this session and project.",
    parameters: NO_PARAMS,
    safe: true,
  },
  {
    name: "ctx_doctor",
    description: "Run read-only diagnostics for the shared context database (schema, integrity, FTS5, tables).",
    parameters: NO_PARAMS,
    safe: true,
  },
  {
    name: "ctx_upgrade",
    description: "Upgrade or uninstall this project's host installation. mode defaults to upgrade; confirmDelete also removes project data when uninstalling.",
    parameters: {
      type: "object",
      properties: {
        mode: { type: "string", enum: ["upgrade", "uninstall"], description: "Upgrade (default) or uninstall." },
        confirmDelete: { type: "boolean", description: "With mode uninstall, also delete stored project data." },
      },
      required: [],
      additionalProperties: false,
    },
    safe: false,
  },
  {
    name: "ctx_purge",
    description: "Delete stored context data for the current session, a source label, or the whole project. This is destructive.",
    parameters: {
      type: "object",
      properties: {
        session: { type: "boolean", description: "True to purge the current session." },
        source: { type: "string", description: "Source label to purge." },
        project: { type: "boolean", description: "True to purge the whole project." },
      },
      required: [],
      additionalProperties: false,
    },
    safe: false,
  },
];

function makeTool(ctx, spec) {
  return {
    name: spec.name,
    description: spec.description,
    parameters: spec.parameters,
    output: {
      schema: OUTPUT_SCHEMA,
      render(_args, value) { return [{ type: "text", text: value && typeof value.text === "string" ? value.text : "" }]; },
    },
    isConcurrencySafe: () => spec.safe === true,
    execute: async (args, exec) => {
      const agent = exec && exec.agent;
      if (!agent) throw new Error("context-mode: DSH session is unavailable; ctx tools require an Agent context");
      const sessionId = String(agent.id);
      if (sessionId === "") throw new Error("context-mode: DSH session id is unavailable");
      const cwd = await workingDirectoryOf(ctx, agent, exec.signal);
      const result = await runTool(spec.name, args, sessionId, cwd, exec.signal);
      if (result.isError === true) throw new Error(result.text || "context-mode tool failed");
      return { text: typeof result.text === "string" ? result.text : "" };
    },
  };
}

export const name = "dsh-context-moon";
export const inject = ["tools"];

export function apply(ctx) {
  const disposers = [];
  for (const spec of TOOL_SPECS) {
    try {
      const off = ctx.tools.register(makeTool(ctx, spec));
      if (typeof off === "function") disposers.push(off);
    } catch {
      // A conflicting tool name should not prevent the hook path from loading.
    }
  }

  try {
    const off = ctx.on("tools/pre-execute", async (exec, next) => {
      if (!exec || !exec.agent || isCtxTool(exec.name)) return next();
      let cwd;
      let out = null;
      try {
        cwd = await workingDirectoryOf(ctx, exec.agent, exec.signal);
        out = await runHook({
          hook_event_name: "PreToolUse",
          session_id: String(exec.agent.id),
          cwd,
          tool_name: exec.name,
          tool_input: exec.arguments && typeof exec.arguments === "object" ? exec.arguments : {},
          tool_use_id: String(exec.callId),
        }, cwd, exec.signal);
      } catch {}
      if (out && out.permissionDecision === "deny") {
        return { kind: "deny", reason: typeof out.permissionDecisionReason === "string" ? out.permissionDecisionReason : "context-mode denied this tool call" };
      }
      return next();
    });
    if (typeof off === "function") disposers.push(off);
  } catch {}

  try {
    const off = ctx.on("tools/post-execute", async (exec, result, next) => {
      let out = null;
      if (exec && exec.agent && !isCtxTool(exec.name)) {
        try {
          const cwd = await workingDirectoryOf(ctx, exec.agent, exec.signal);
          out = await runHook({
            hook_event_name: "PostToolUse",
            session_id: String(exec.agent.id),
            cwd,
            tool_name: exec.name,
            tool_input: exec.arguments && typeof exec.arguments === "object" ? exec.arguments : {},
            tool_use_id: String(exec.callId),
            tool_response: {
              content: result ? result.content : [],
              isError: !!(result && result.isError === true),
            },
          }, cwd, exec.signal);
        } catch {}
      }
      const decision = await next();
      if (!out || out.replace !== true || typeof out.text !== "string") return decision;
      if (decision.kind !== "accept" || decision.content !== undefined || decision.value !== undefined) return decision;
      if (!result || result.isError === true || !Array.isArray(result.content)) return decision;
      if (result.content.some((block) => !block || block.type !== "text")) return decision;
      return {
        kind: "accept",
        content: [{ type: "text", text: out.text }],
        ...(decision.additionalContexts ? { additionalContexts: decision.additionalContexts } : {}),
      };
    });
    if (typeof off === "function") disposers.push(off);
  } catch {}

  return () => {
    for (const off of disposers) { try { off(); } catch {} }
  };
}
