import { appendFileSync } from "node:fs";
export const name = "dsh-probe";
export const inject = ["tools"];
export function apply(ctx) {
  const out = process.env.DSH_PROBE_OUT;
  const rec = (obj) => { if (out) { try { appendFileSync(out, JSON.stringify(obj) + "\n"); } catch {} } };
  const summarize = (batch) => batch.results.map((r) => ({
    callId: String(r.callId),
    isError: r.result.isError === true,
    text: Array.isArray(r.result.content) ? r.result.content.map((b) => b.type === "text" ? b.text : "[" + b.type + "]").join("\n") : "",
  }));
  const snap = (event) => {
    try { const list = ctx.tools.getAll(); const names = list.map((e) => String(e?.name ?? e?.definition?.name ?? e)); rec({ event, at: Date.now(), ok: true, count: names.length, ctxNames: names.filter((n) => n.startsWith("ctx_")) }); } catch (err) { rec({ event, ok: false, error: String(err) }); }
  };
  const offs = [];
  for (const event of ["tools/change", "session/created", "agent/pre-step"]) {
    try { const off = ctx.on(event, () => snap(event)); if (typeof off === "function") offs.push(off); } catch {}
  }
  try {
    const off = ctx.on("agent/created", async (payload) => {
      snap("agent/created");
      const agent = payload && payload.agent;
      if (!agent) { rec({ event: "batch-probe", ok: false, error: "no agent" }); return; }
      const signal = new AbortController().signal;
      try {
        const pre = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-read-big", name: "read", arguments: JSON.stringify({ file_path: "_build/m2/big.txt" }) }] });
        rec({ event: "pre-probe", ok: true, results: summarize(pre) });
        const post = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-read-ranged", name: "read", arguments: JSON.stringify({ file_path: "_build/m2/dsh-post-big.txt", offset: 1, limit: 800 }) }] });
        rec({ event: "post-probe", ok: true, results: summarize(post) });
        const search = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-search", name: "ctx_search", arguments: JSON.stringify({ queries: ["dshrealtoken"] }) }] });
        rec({ event: "search-probe", ok: true, results: summarize(search) });
        const index = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-index", name: "ctx_index", arguments: JSON.stringify({ content: "dshtooltoken shared tool probe context", source: "dsh-tools-probe" }) }] });
        rec({ event: "index-probe", ok: true, results: summarize(index) });
        const searchIndex = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-search-index", name: "ctx_search", arguments: JSON.stringify({ queries: ["dshtooltoken"], scope: "session" }) }] });
        rec({ event: "search-index-probe", ok: true, results: summarize(searchIndex) });
        const exec = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-exec", name: "ctx_execute", arguments: JSON.stringify({ language: "shell", code: "echo dsh-exec-token" }) }] });
        rec({ event: "exec-probe", ok: true, results: summarize(exec) });
        const batch = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-batch", name: "ctx_batch", arguments: JSON.stringify({ commands: ["echo dshbatchtoken"], queries: ["dshbatchtoken"] }) }] });
        rec({ event: "batch-call-probe", ok: true, results: summarize(batch) });
        const resume = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-resume", name: "ctx_resume", arguments: JSON.stringify({}) }] });
        rec({ event: "resume-probe", ok: true, results: summarize(resume) });
        const stats = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-stats", name: "ctx_stats", arguments: JSON.stringify({}) }] });
        rec({ event: "stats-probe", ok: true, results: summarize(stats) });
        const doctor = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-doctor", name: "ctx_doctor", arguments: JSON.stringify({}) }] });
        rec({ event: "doctor-probe", ok: true, results: summarize(doctor) });
        const purge = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-purge", name: "ctx_purge", arguments: JSON.stringify({ source: "dsh-tools-probe" }) }] });
        rec({ event: "purge-probe", ok: true, results: summarize(purge) });
        const after = await ctx.tools.execute({ agent, signal, calls: [{ type: "tool-call", id: "probe-search-after", name: "ctx_search", arguments: JSON.stringify({ queries: ["dshtooltoken"], scope: "session" }) }] });
        rec({ event: "search-after-purge-probe", ok: true, results: summarize(after) });
      } catch (err) { rec({ event: "batch-probe", ok: false, error: String(err) }); }
    });
    if (typeof off === "function") offs.push(off);
  } catch (err) { rec({ event: "listener", ok: false, error: String(err) }); }
  return () => { for (const off of offs) { try { off(); } catch {} } };
}
