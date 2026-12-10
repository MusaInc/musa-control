// Pure parsers: one transcript line (Claude Code ~/.claude/projects/*.jsonl or
// Codex ~/.codex/sessions/**/*.jsonl) → normalized activity events.
//
// Each event: { kind, title, detail, follow?, key, ts, persist? }
//   follow = what a visual panel can genuinely show for it:
//     {view:"file", path} | {view:"diff", path} | {view:"screenshot", path}
//     {view:"vnc"} | {view:"preview", url?} | {view:"tests"} | {view:"activity"}
import path from "node:path";
import { fileURLToPath } from "node:url";
import { commandImageEvents, imageEvents, imagePathsIn, localImagePath } from "./image-paths.js";
import { webFollow } from "./web-follow.js";

const TEST_CMD = /\b(npm (run )?test|pnpm test|yarn test|pytest|jest|vitest|playwright test|go test|cargo test|swift test|xcodebuild test|run_tests\.gd|node --test|npm run check|ctest)\b/;
const PREVIEW_CMD = /\b(http\.server|npm run (dev|start|preview|serve)|vite( |$)|next dev|serve -|python3? -m http|live-server|godot .*--export.*web)\b/;
const BROWSER_TOOL = /chrome|playwright|browser|computer|screenshot|puppeteer|cdp|blender|desktop/i;
const GUI_CMD = /\b(blender|chromium|google-chrome|firefox|godot|gimp|inkscape|xdotool|xvfb-run|playwright)\b|DISPLAY=:\d+/i;

const short = (s, n = 160) => { const t = String(s ?? "").replace(/<\/?pasted_content[^>]*>/g, " ").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n - 1) + "…" : t; };
const guiAppOf = (cmd) => {
  const m = String(cmd || "").match(/\b(blender|chromium|google-chrome|firefox|godot|gimp|inkscape|playwright)\b/i);
  if (m) return m[1].toLowerCase().replace("google-chrome", "Chrome");
  return /DISPLAY=:\d+|xvfb-run|xdotool/i.test(cmd || "") ? "Desktop" : null;
};

function commandEvent(command, extra, key, ts) {
  const isTest = TEST_CMD.test(command), isPreview = PREVIEW_CMD.test(command), guiApp = GUI_CMD.test(command) ? guiAppOf(command) : null;
  return {
    kind: isTest ? "agent.test" : "agent.command", key, ts,
    title: (isTest ? "Running tests: " : "$ ") + short(command, 140),
    detail: { command: String(command).slice(0, 4000), ...(guiApp ? { guiApp } : {}), ...extra },
    follow: isTest ? { view: "tests" } : guiApp ? { view: "vnc", app: guiApp } : isPreview ? { view: "preview" } : { view: "activity" },
  };
}

// ---------------- Claude Code ----------------
export function parseClaudeLine(line, state = {}) {
  let e;
  try { e = JSON.parse(line); } catch { return []; }
  const out = [];
  const ts = e.timestamp ? Date.parse(e.timestamp) : Date.now();
  if (e.cwd && !state.cwd) state.cwd = e.cwd;
  if (e.sessionId && !state.sessionId) state.sessionId = e.sessionId;
  if (e.gitBranch) state.branch = e.gitBranch;
  const sidechain = Boolean(e.isSidechain);
  if (e.type === "user" && e.message) {
    const c = e.message.content;
    if (typeof c === "string") {
      if (!e.isMeta && !c.startsWith("<") && c.trim()) {
        state.lastPrompt = c; state.title = state.title || short(c, 90); state.turn = "working";
        out.push({ kind: "agent.prompt", key: e.uuid, ts, title: short(c, 200), detail: { text: c.slice(0, 20000), sidechain } });
      }
    } else if (Array.isArray(c)) {
      for (const b of c) {
        if (b.type === "text" && !e.isMeta && b.text && !b.text.startsWith("<") && !sidechain) {
          state.lastPrompt = b.text; state.title = state.title || short(b.text, 90); state.turn = "working";
          out.push({ kind: "agent.prompt", key: e.uuid + ":t", ts, title: short(b.text, 200), detail: { text: b.text.slice(0, 20000) } });
        }
        if (b.type === "image" && !sidechain) out.push({ kind: "agent.prompt", key: e.uuid + ":img", ts, title: "Image attached to the prompt", detail: { image: true } });
        if (b.type === "tool_result" && state.pending?.[b.tool_use_id]) {
          const p = state.pending[b.tool_use_id]; delete state.pending[b.tool_use_id];
          let text = b.content; if (Array.isArray(text)) text = text.map((x) => x.text || "").join("\n");
          if (p.kind === "command") {
            const images = commandImageEvents(b.is_error ? "" : p.command, text, b.tool_use_id, ts, p.cwd || e.cwd || state.cwd);
            out.push({ kind: b.is_error ? "agent.command_failed" : "agent.command_done", key: b.tool_use_id + ":r", ts, persist: Boolean(b.is_error) || p.test || images.length > 0,
              title: `${b.is_error ? "Failed" : "Finished"}: ${short(p.command, 120)}`, detail: { command: p.command, commandRef: b.tool_use_id, output: String(text || "").slice(-6000), ok: !b.is_error, test: p.test },
              follow: p.test ? { view: "tests" } : { view: "activity" } });
            out.push(...images);
          } else if (p.kind === "edit" && !b.is_error) {
            out.push({ ...p.event, ts });
          }
        }
      }
    }
  } else if (e.type === "assistant" && e.message?.content) {
    if (e.isApiErrorMessage) out.push({ kind: "agent.error", key: e.uuid, ts, title: "API error", detail: { text: JSON.stringify(e.message.content).slice(0, 2000) } });
    if (e.message.model) state.model = e.message.model;
    for (const [i, b] of e.message.content.entries()) {
      const key = `${e.uuid}:${i}`;
      if (b.type === "text" && b.text?.trim()) {
        state.lastMessage = b.text;
        out.push({ kind: "agent.message", key, ts, title: short(b.text, 200), detail: { text: b.text.slice(0, 20000), sidechain } });
        out.push(...imageEvents(imagePathsIn(b.text, { linksOnly: true }), key, ts, { via: "generated", cwd: e.cwd || state.cwd, candidate: true }));
      } else if (b.type === "tool_use") {
        const name = b.name, inp = b.input || {};
        state.pending = state.pending || {};
        state.turn = "working";
        if (name === "Bash") {
          const ev = commandEvent(inp.command || "", { description: inp.description || null, tool: "Bash", commandRef: b.id }, b.id, ts);
          state.pending[b.id] = { kind: "command", command: inp.command || "", cwd: inp.cwd || e.cwd || state.cwd, test: ev.kind === "agent.test" };
          out.push(ev);
        } else if (["Edit", "MultiEdit", "Write", "NotebookEdit"].includes(name) && (inp.file_path || inp.notebook_path)) {
          const p = inp.file_path || inp.notebook_path;
          const edits = name === "Edit" ? [{ old: inp.old_string, new: inp.new_string }] : name === "MultiEdit" ? (inp.edits || []).map((x) => ({ old: x.old_string, new: x.new_string })) : null;
          const writtenContent = name === "Write" && typeof inp.content === "string" ? String(inp.content).slice(0, 24000) : null;
          const event = { kind: "agent.edit", key, ts, title: `${name === "Write" ? "Wrote" : "Edited"} ${p.split("/").pop()}`,
            detail: { path: p, tool: name, change: name === "Write" ? "write" : "update", edits: edits?.slice(0, 20).map((x) => ({ old: String(x.old ?? "").slice(0, 6000), new: String(x.new ?? "").slice(0, 6000) })), ...(writtenContent != null ? { writtenContent } : {}), bytes: name === "Write" ? String(inp.content || "").length : null },
            follow: { view: "diff", path: p } };
          state.pending[b.id] = { kind: "edit", event };
        } else if (name === "Read" && inp.file_path) {
          if (localImagePath(inp.file_path)) out.push(...imageEvents([inp.file_path], key, ts, { via: "read", cwd: e.cwd || state.cwd }));
          else out.push({ kind: "agent.read", key, ts, persist: false, title: `Reading ${inp.file_path.split("/").pop()}`, detail: { path: inp.file_path, startLine: inp.offset || null, limit: inp.limit || null }, follow: { view: "file", path: inp.file_path } });
        } else if (name === "TodoWrite") {
          out.push({ kind: "agent.plan", key, ts, title: "Updated plan", detail: { items: (inp.todos || []).map((t) => ({ text: t.content, status: t.status })) } });
        } else {
          const browser = BROWSER_TOOL.test(name);
          const isSearch = ["Grep", "Glob", "LS"].includes(name);
          const query = isSearch ? String(inp.pattern || inp.query || inp.glob || "").slice(0, 200) : null;
          const searchPath = isSearch ? (inp.path || inp.file_path || null) : null;
          out.push({ kind: "agent.tool", key, ts, persist: !["Grep", "Glob", "LS", "ToolSearch"].includes(name),
            title: `${name}${inp.description ? ": " + short(inp.description, 100) : inp.pattern ? " " + short(inp.pattern, 80) : inp.url ? " " + short(inp.url, 100) : ""}`,
            detail: { tool: name, ...(query ? { query } : {}), ...(searchPath ? { path: searchPath } : {}), input: short(JSON.stringify(inp), 600) },
            follow: webFollow(name, inp) || (browser ? { view: "vnc" } : isSearch ? { view: "search", query: query || "", ...(searchPath ? { path: searchPath } : {}) } : { view: "activity" }) });
        }
      }
    }
  } else if (e.type === "system" && e.subtype === "turn_duration") {
    state.turn = "idle";
    out.push({ kind: "agent.done", key: e.uuid, ts, title: `Turn finished (${Math.round((e.durationMs || 0) / 1000)} s)`, detail: { durationMs: e.durationMs, last: short(state.lastMessage, 400) } });
  } else if (e.type === "last-prompt" && e.lastPrompt) {
    state.lastPrompt = state.lastPrompt || e.lastPrompt;
  }
  return out;
}

// ---------------- Codex ----------------
const fileUrl = (p) => {
  try { return String(p || "").startsWith("file://") ? fileURLToPath(p) : String(p || ""); }
  catch { return ""; }
};
const codexText = (content) => (Array.isArray(content) ? content.map((c) => c.text || "").join("\n") : String(content || ""));

export function parseCodexLine(line, state = {}) {
  let e;
  try { e = JSON.parse(line); } catch { return []; }
  const p = e.payload || {};
  const ts = e.timestamp ? Date.parse(e.timestamp) : Date.now();
  const key = `${e.ordinal ?? ""}:${p.id || p.item?.id || ""}:${p.type || e.type}`;
  const out = [];
  if (e.type === "session_meta") {
    state.cwd = p.cwd; state.sessionId = p.id || p.session_id; state.originator = p.originator; state.version = p.cli_version;
    return out;
  }
  if (e.type === "turn_context" && p.cwd) state.turnCwd = p.cwd;
  const cwd = fileUrl(state.turnCwd || state.cwd);
  if (e.type === "response_item" && ["function_call", "custom_tool_call"].includes(p.type) &&
      /(?:^|[._])view_image$/.test(p.name || "")) {
    let args;
    try { args = JSON.parse(p.arguments || p.input); } catch { return out; }
    const image = localImagePath(args.path);
    return image ? imageEvents([image], p.call_id || key, ts, { via: "view", cwd }) : out;
  }
  if (e.type === "event_msg" && p.type === "thread_settings_applied") state.model = p.thread_settings?.model || state.model;
  if (e.type !== "event_msg") return out;
  if (p.type === "task_started") { state.turn = "working"; return out; }
  if (p.type === "task_complete") {
    state.turn = "idle";
    out.push({ kind: "agent.done", key, ts, title: "Task complete", detail: { last: short(p.last_agent_message, 400) } });
    return out;
  }
  if (p.type === "turn_aborted") { state.turn = "idle"; out.push({ kind: "agent.stopped", key, ts, title: `Turn ${p.reason || "aborted"}`, detail: { reason: p.reason } }); return out; }
  if (p.type === "error" || p.type === "stream_error") { out.push({ kind: "agent.error", key, ts, title: short(p.message || "Codex error", 200), detail: { message: p.message } }); return out; }
  if (p.type !== "item_completed" || !p.item) return out;
  const it = p.item;
  switch (it.type) {
    case "UserMessage": {
      const t = codexText(it.content);
      if (t.trim()) { state.lastPrompt = t; state.title = state.title || short(t, 90); out.push({ kind: "agent.prompt", key, ts, title: short(t, 200), detail: { text: t.slice(0, 20000) } }); }
      break;
    }
    case "AgentMessage": {
      const t = codexText(it.content);
      if (t.trim()) { state.lastMessage = t; out.push({ kind: "agent.message", key, ts, title: short(t, 200), detail: { text: t.slice(0, 20000), phase: it.phase } }); }
      out.push(...imageEvents(imagePathsIn(t, { linksOnly: true }), key, ts, { via: "generated", cwd, candidate: true }));
      break;
    }
    case "CommandExecution": {
      const cmd = Array.isArray(it.command) ? (it.command[0]?.endsWith("bash") && it.command[1] === "-lc" ? it.command.slice(2).join(" ") : it.command.join(" ")) : String(it.command || "");
      const code = it.exit_code === undefined || it.exit_code === null ? null : Number(it.exit_code);
      const ev = commandEvent(cmd, { exitCode: code, commandRef: it.id, output: String(it.aggregated_output || "").slice(-6000), cwd: fileUrl(it.cwd), ok: code === 0 }, key, ts);
      if (code !== null && code !== 0) { ev.title = `Failed (${code}): ${short(cmd, 120)}`; if (ev.kind === "agent.command") ev.kind = "agent.command_failed"; }
      out.push(ev);
      out.push(...commandImageEvents(code === 0 ? cmd : "", it.aggregated_output ?? it.aggregatedOutput, key, ts, fileUrl(it.cwd) || cwd, it.id));
      break;
    }
    case "FileChange": {
      for (const [path, ch] of Object.entries(it.changes || {})) {
        out.push({ kind: "agent.edit", key: key + ":" + path, ts, title: `${ch.type === "add" ? "Created" : ch.type === "delete" ? "Deleted" : "Edited"} ${path.split("/").pop()}`,
          detail: { path, change: ch.type, diff: ch.unified_diff ? String(ch.unified_diff).slice(0, 60000) : null, bytes: ch.content ? String(ch.content).length : null },
          follow: { view: "diff", path } });
      }
      break;
    }
    case "ImageView":
    case "ImageGeneration": {
      const file = localImagePath(it.path || it.saved_path || it.savedPath);
      if (file) out.push(...imageEvents([file], key, ts, { cwd, via: it.type === "ImageView" ? "view" : "generated" }));
      break;
    }
    case "McpToolCall": {
      const name = `${it.server || "mcp"}.${it.tool || "tool"}`;
      out.push({ kind: "agent.tool", key, ts, title: `${name}`, detail: { tool: name, input: short(JSON.stringify(it.arguments || {}), 600) }, follow: webFollow(name, it.arguments) || (BROWSER_TOOL.test(name) ? { view: "vnc" } : { view: "activity" }) });
      break;
    }
    case "Extension": {
      if (it.kind === "clock.sleep") break;
      out.push({ kind: "agent.tool", key, ts, persist: it.kind !== "web.search" ? false : true, title: it.kind === "web.search" ? `Web search: ${short(it.query, 120)}` : String(it.kind), detail: { tool: it.kind } });
      break;
    }
    default: break;
  }
  return out;
}

// ---------------- Gemini CLI ----------------
// ~/.gemini/tmp/<project>/chats/session-*.jsonl: a metadata record
// ({sessionId, projectHash, startTime}), then message records
// ({id, type: user|gemini|info|warning|error, content, toolCalls, thoughts}).
// A message is appended again whenever it changes (tool status, tokens), so
// everything here is keyed by message/tool id and emitted once, when final.
const geminiText = (c) => (Array.isArray(c) ? c.map((p) => (typeof p === "string" ? p : p?.text || "")).join("") : typeof c === "string" ? c : String(c?.text || ""));
const GEMINI_EDIT = /^(write_file|replace|edit|write_new_file|smart_edit)$/;
const GEMINI_SHELL = /^(run_shell_command|shell)$/;

export function parseGeminiLine(line, state = {}) {
  let e;
  try { e = JSON.parse(line); } catch { return []; }
  const out = [];
  state.seen = state.seen || new Set();
  if (e.sessionId && !e.type) { state.sessionId = state.sessionId || e.sessionId; return out; }
  if (e.$set || !e.type || !e.id) return out;
  const ts = e.timestamp ? Date.parse(e.timestamp) : Date.now();
  const once = (k) => (state.seen.has(k) ? false : (state.seen.add(k), true));
  if (e.type === "user") {
    const t = geminiText(e.content);
    if (t.trim() && !t.startsWith("/") && once(`${e.id}:prompt`)) {
      state.lastPrompt = t; state.title = state.title || short(t, 90); state.turn = "working";
      out.push({ kind: "agent.prompt", key: `${e.id}:prompt`, ts, title: short(t, 200), detail: { text: t.slice(0, 20000) } });
    }
    return out;
  }
  if (e.type === "error" && once(`${e.id}:error`)) {
    out.push({ kind: "agent.error", key: `${e.id}:error`, ts, title: short(geminiText(e.content) || "Gemini error", 200), detail: { message: geminiText(e.content).slice(0, 4000) } });
    return out;
  }
  if (e.type !== "gemini") return out;
  if (e.model) state.model = e.model;
  state.turn = "working";
  let pending = false;
  for (const tc of e.toolCalls || []) {
    const done = ["success", "error", "cancelled"].includes(tc.status);
    if (!done) { pending = true; continue; }
    const k = `${e.id}:${tc.id || tc.name}`;
    if (!once(k)) continue;
    const args = tc.args || {};
    const failed = tc.status !== "success";
    if (GEMINI_SHELL.test(tc.name)) {
      const out0 = [geminiText(tc.resultDisplay), ...(Array.isArray(tc.result) ? tc.result.map((r) =>
        geminiText(r.functionResponse?.response?.output || r.text || r.output)) : [])].filter(Boolean).join("\n");
      const code = /Exit Code: (\d+)/.exec(out0)?.[1];
      const ev = commandEvent(String(args.command || ""), { commandRef: k, exitCode: code ? Number(code) : failed ? 1 : 0, output: out0.slice(-6000), cwd: args.directory || state.cwd || null, ok: !failed }, k, ts);
      if (failed || (code && code !== "0")) { ev.title = `Failed: ${short(args.command, 120)}`; if (ev.kind === "agent.command") ev.kind = "agent.command_failed"; }
      out.push(ev);
      const dir = args.directory || args.dir_path;
      const shellCwd = dir && state.cwd ? path.resolve(state.cwd, dir) : dir || state.cwd;
      out.push(...commandImageEvents(failed ? "" : args.command, out0, k, ts, shellCwd));
    } else if (GEMINI_EDIT.test(tc.name) && args.file_path) {
      if (failed) { out.push({ kind: "agent.error", key: k, ts, title: `Edit failed: ${String(args.file_path).split("/").pop()}`, detail: { path: args.file_path } }); continue; }
      const diff = typeof tc.resultDisplay === "object" && tc.resultDisplay?.fileDiff ? String(tc.resultDisplay.fileDiff).slice(0, 60000) : null;
      out.push({ kind: "agent.edit", key: k, ts, title: `${tc.name === "write_file" ? "Wrote" : "Edited"} ${String(args.file_path).split("/").pop()}`,
        detail: { path: args.file_path, change: tc.name === "write_file" ? "write" : "update", diff }, follow: { view: "diff", path: args.file_path } });
    } else if (/^(read_file|view_image|read_many_files)$/.test(tc.name) && (args.file_path || args.absolute_path || args.path || args.paths)) {
      const files = [args.file_path || args.absolute_path || args.path, ...(Array.isArray(args.paths) ? args.paths : [])].filter(Boolean);
      const p = String(files[0] || "");
      const images = files.filter(localImagePath);
      if (images.length) out.push(...imageEvents(images, k, ts, { via: "view", cwd: state.cwd }));
      else out.push({ kind: "agent.read", key: k, ts, persist: false, title: `Reading ${p.split("/").pop()}`, detail: { path: p, startLine: args.offset || args.start_line || null, limit: args.limit || null }, follow: { view: "file", path: p } });
    } else {
      const isSearch = /^(glob|search_file_content|grep_search|list_directory|find_by_name)$/.test(tc.name);
      const query = isSearch ? String(args.pattern || args.query || "").slice(0, 200) : null;
      const searchPath = isSearch ? (args.path || args.dir_path || args.search_path || null) : null;
      out.push({ kind: "agent.tool", key: k, ts, persist: !/^(read_file|list_directory|glob|search_file_content|grep_search|read_many_files)$/.test(tc.name), title: `${tc.displayName || tc.name}${args.file_path ? ` ${String(args.file_path).split("/").pop()}` : args.pattern ? ` ${short(args.pattern, 60)}` : ""}`,
        detail: { tool: tc.name, ...(query ? { query } : {}), ...(searchPath ? { path: searchPath } : {}), input: short(JSON.stringify(args), 600), failed },
        follow: webFollow(tc.name, args) || (BROWSER_TOOL.test(tc.name) ? { view: "vnc" } : isSearch ? { view: "search", query: query || "", ...(searchPath ? { path: searchPath } : {}) } : { view: "activity" }) });
    }
  }
  const t = geminiText(e.content);
  if (t.trim() && once(`${e.id}:message`)) {
    state.lastMessage = t;
    out.push({ kind: "agent.message", key: `${e.id}:message`, ts, title: short(t, 200), detail: { text: t.slice(0, 20000) } });
    out.push(...imageEvents(imagePathsIn(t, { linksOnly: true }), e.id, ts, { via: "generated", cwd: state.cwd, candidate: true }));
  }
  // A reply with text and no tool still running ends the turn.
  if (t.trim() && !pending && once(`${e.id}:done`)) {
    state.turn = "idle";
    out.push({ kind: "agent.done", key: `${e.id}:done`, ts, title: "Turn finished", detail: { last: short(t, 400) } });
  }
  return out;
}
