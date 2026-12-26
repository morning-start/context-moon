import { spawn } from "node:child_process";

const BIN = process.env.CONTEXT_MODE_BIN || "context-moon";
const SECTION = "context_mode";
const HOOK_TIMEOUT_MS = 10000;
const TOOL_TIMEOUT_MS = 600000;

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
    let child;
    try {
      child = spawn(BIN, args, { cwd, env: process.env, stdio: ["pipe", "pipe", "pipe"], windowsHide: true });
    } catch (err) {
      finish({ ok: false, stdout: "", stderr: "", error: err instanceof Error ? err.message : String(err) });
      return;
    }
    let stdout = "";
    let stderr = "";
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
    child.on("error", (err) => finish({ ok: false, stdout, stderr, error: err instanceof Error ? err.message : String(err) }));
    child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
    child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
    child.on("close", (code) => finish({ ok: code === 0, stdout, stderr, error: code === 0 ? "" : "exit " + code }));
    try {
      if (input === null || input === undefined) child.stdin.end();
      else { child.stdin.write(input); child.stdin.end(); }
    } catch {}
  });
}

function parseJson(text) {
  try { return JSON.parse(text); } catch { return null; }
}

function isCtxTool(name) {
  return typeof name === "string" && /^(?:mcp__.*__)?ctx_/.test(name);
}

function appendPayload(base, payload) {
  if (!payload) return base;
  if (Array.isArray(base)) return [...base, payload];
  if (typeof base === "string") return base === "" ? payload : base + "\n\n" + payload;
  return payload;
}

function deliver(event, payload) {
  if (!payload) return {};
  const options = event ? event.systemPromptOptions : null;
  const sections = options && typeof options === "object" ? options.sections : undefined;
  if (sections && typeof sections === "object" && !Array.isArray(sections) && options.forceSystemPrompt === undefined) {
    sections[SECTION] = payload;
    return {};
  }
  return { systemPrompt: appendPayload(event ? event.systemPrompt : "", payload) };
}

export default function contextMoonPiExtension(pi) {
  let sessionId = "";
  let cwd = "";
  let started = false;
  let compactPending = false;
  let contextPayload = "";
  let toolsLoading = false;

  function identify(ctx) {
    if (sessionId === "") {
      try {
        const id = ctx?.sessionManager?.getSessionId?.();
        if (typeof id === "string" && id !== "") sessionId = id;
      } catch {}
    }
    if (cwd === "") {
      if (typeof ctx?.cwd === "string" && ctx.cwd !== "") cwd = ctx.cwd;
      else if (typeof process.cwd() === "function") cwd = process.cwd();
    }
  }

  async function hook(payload, signal) {
    const result = await runCli(["hook", "--agent", "pi"], JSON.stringify(payload), cwd || process.cwd(), signal, HOOK_TIMEOUT_MS);
    if (!result.ok) return null;
    const text = result.stdout.trim();
    return text === "" ? null : parseJson(text);
  }

  async function registerTools() {
    if (toolsLoading || sessionId === "") return;
    toolsLoading = true;
    try {
      const result = await runCli(["tools", "--agent", "pi"], null, cwd || process.cwd(), null, HOOK_TIMEOUT_MS);
      const parsed = result.ok ? parseJson(result.stdout) : null;
      const defs = parsed && Array.isArray(parsed.tools) ? parsed.tools : [];
      for (const def of defs) {
        if (!def || typeof def.name !== "string" || !def.name.startsWith("ctx_")) continue;
        const parameters = def.inputSchema && typeof def.inputSchema === "object" ? def.inputSchema : { type: "object", properties: {} };
        try {
          pi.registerTool({
            name: def.name,
            label: def.name,
            description: typeof def.description === "string" ? def.description : "",
            parameters,
            loadMode: "essential",
            execute: async (_toolCallId, params, signal) => {
              if (sessionId === "") throw new Error("context-mode: Pi session id is unavailable");
              const args = ["tool", "--agent", "pi", "--name", def.name, "--session", sessionId, "--cwd", cwd || process.cwd()];
              const result = await runCli(args, JSON.stringify(params && typeof params === "object" ? params : {}), cwd || process.cwd(), signal, TOOL_TIMEOUT_MS);
              const parsedResult = result.ok ? parseJson(result.stdout) : null;
              if (!parsedResult) {
                throw new Error(result.stderr.trim() || result.error || "context-moon tool bridge failed");
              }
              if (parsedResult.isError === true) throw new Error(parsedResult.text || "context-mode tool failed");
              return { content: [{ type: "text", text: typeof parsedResult.text === "string" ? parsedResult.text : "" }], details: {} };
            },
          });
        } catch {}
      }
    } catch {}
  }

  pi.on("before_agent_start", async (event, ctx) => {
    identify(ctx);
    await registerTools();
    let source = null;
    if (sessionId !== "") {
      if (!started) {
        started = true;
        source = "startup";
      } else if (compactPending) {
        compactPending = false;
        source = "compact";
      }
    }
    if (source !== null) {
      const out = await hook({ hook_event_name: "SessionStart", session_id: sessionId, cwd, source }, null);
      const text = out && typeof out.additionalContext === "string" ? out.additionalContext : "";
      if (text !== "") contextPayload = text;
      if (source === "compact" && text === "") contextPayload = "";
    }
    return deliver(event, contextPayload);
  });

  pi.on("input", async (event, ctx) => {
    identify(ctx);
    if (sessionId === "") return undefined;
    const text = typeof event?.text === "string" ? event.text : "";
    if (text !== "") await hook({ hook_event_name: "UserPromptSubmit", session_id: sessionId, cwd, prompt: text }, null);
    return undefined;
  });

  pi.on("tool_call", async (event, ctx) => {
    identify(ctx);
    if (sessionId === "" || isCtxTool(event?.toolName)) return undefined;
    const out = await hook({
      hook_event_name: "PreToolUse",
      session_id: sessionId,
      cwd,
      tool_name: event?.toolName,
      tool_input: event?.input && typeof event.input === "object" ? event.input : {},
      tool_use_id: event?.toolCallId,
    }, null);
    if (out && out.permissionDecision === "deny") {
      return { block: true, reason: typeof out.permissionDecisionReason === "string" ? out.permissionDecisionReason : "context-mode denied this tool call" };
    }
    return undefined;
  });

  pi.on("tool_result", async (event, ctx) => {
    identify(ctx);
    if (sessionId === "" || isCtxTool(event?.toolName)) return undefined;
    const out = await hook({
      hook_event_name: "PostToolUse",
      session_id: sessionId,
      cwd,
      tool_name: event?.toolName,
      tool_input: event?.input && typeof event.input === "object" ? event.input : {},
      tool_use_id: event?.toolCallId,
      tool_response: { content: event?.content, isError: event?.isError === true },
    }, null);
    if (out && out.replace === true && typeof out.text === "string") {
      const patch = { content: [{ type: "text", text: out.text }] };
      if (event?.structuredContent !== undefined) patch.structuredContent = event.structuredContent;
      return patch;
    }
    return undefined;
  });

  pi.on("session_compact", () => {
    compactPending = true;
    contextPayload = "";
    return undefined;
  });

  pi.on("session_shutdown", async () => {
    if (sessionId !== "") await hook({ hook_event_name: "SessionEnd", session_id: sessionId, cwd, reason: "shutdown" }, null);
    return undefined;
  });
}
