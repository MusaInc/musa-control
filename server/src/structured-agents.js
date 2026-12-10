// Structured programmatic runners for Claude Code, Codex, and Antigravity (agy).
//
// Each runner speaks the provider's native structured protocol (Claude bidirectional
// stream-json, Codex app-server JSON-RPC v2, Antigravity ACP JSON-RPC) and normalises
// live output into Musa Control's unified event schema:
//   agent.prompt, agent.delta, agent.thinking_delta, agent.message, agent.command,
//   agent.command_delta, agent.command_done, agent.command_failed, agent.test,
//   agent.git, agent.edit, agent.tool, agent.image, agent.approval,
//   agent.approval_answered, agent.approval_cleared, agent.done, agent.error,
//   agent.stopped, agent.crashed.
//
// Sessions live in the Node gateway process so disconnecting the iPad never stops a
// turn. Interactive tmux TUI sessions remain available as a reliable fallback.
import { spawn } from "node:child_process";
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import crypto from "node:crypto";
import readline from "node:readline";
import { unifiedDiff } from "./diff.js";

import { commandImageEvents, imageEvents, imagePathsIn, localImagePath } from "./image-paths.js";
import { webFollow } from "./web-follow.js";

const GIT_CMD_RE = /^\s*(?:git\s+(?:status|diff|add|commit|push|pull|fetch|checkout|switch|branch|merge|rebase|stash|tag|reset|log|cherry-pick)\b[^\n]*)/i;
const TEST_CMD_RE = /\b(?:pytest|jest|vitest|mocha|cargo\s+test|go\s+test|npm\s+(?:run\s+)?test|pnpm\s+test|yarn\s+test|node\s+--test|swift\s+test|xcodebuild\s+test|godot[^\n]*--test)\b/i;
const PREVIEW_CMD_RE = /\b(?:http\.server|npm\s+run\s+(?:dev|start|preview|serve)|vite(?:\s|$)|next\s+dev|serve\s+-|python3?\s+-m\s+http|live-server)\b/i;
const GUI_CMD_RE = /\b(?:blender|chromium|google-chrome|firefox|godot|gimp|inkscape|xdotool|xvfb-run|playwright)\b|DISPLAY=:\d+/i;
const BROWSER_TOOL_RE = /chrome|playwright|browser|computer|screenshot|puppeteer|cdp|blender|desktop/i;
const FILE_EDIT_TOOLS = /^(Edit|MultiEdit|Write|NotebookEdit)$/;
const SEARCH_TOOL_RE = /^(?:Grep|Glob|LS|Find|Search|grep_search|find_by_name|search_file_content|list_directory|ripgrep)$/i;

function guiAppOf(cmd) {
  const m = String(cmd || "").match(/\b(blender|chromium|google-chrome|firefox|godot|gimp|inkscape|playwright)\b/i);
  if (m) return m[1].toLowerCase().replace("google-chrome", "Chrome");
  return /DISPLAY=:\d+|xvfb-run|xdotool/i.test(cmd || "") ? "Desktop" : null;
}

function followForCommand(cmd) {
  const s = String(cmd || "");
  if (TEST_CMD_RE.test(s)) return { view: "tests" };
  if (GUI_CMD_RE.test(s)) return { view: "vnc", app: guiAppOf(s) || "Desktop" };
  if (PREVIEW_CMD_RE.test(s)) return { view: "preview" };
  return { view: "terminal" };
}

function spawnProvider(runner, args, options) {
  const [binary, ...argv] = [...runner.prefix, runner.binary, ...args];
  return spawn(binary, argv, options);
}

export const PROVIDER_MODELS = {
  claude: {
    provider: "claude",
    defaultModel: "sonnet",
    models: [
      { id: "sonnet", label: "Claude Sonnet", description: "Balanced speed and capability" },
      { id: "opus", label: "Claude Opus", description: "Deep reasoning and complex tasks" },
      { id: "haiku", label: "Claude Haiku", description: "Fast lightweight edits" },
    ],
    efforts: ["low", "medium", "high", "max"],
    defaultEffort: "high",
    supportsStructured: true,
  },
  codex: {
    provider: "codex",
    defaultModel: "gpt-5.4",
    models: [
      { id: "gpt-5.4", label: "GPT-5.4", description: "Flagship coding model" },
      { id: "gpt-5.3-codex", label: "GPT-5.3 Codex", description: "Agentic software engineering" },
      { id: "gpt-5.4-mini", label: "GPT-5.4 Mini", description: "Fast iterative coding" },
    ],
    efforts: ["low", "medium", "high", "xhigh"],
    defaultEffort: "medium",
    supportsStructured: true,
  },
  gemini: {
    provider: "gemini",
    defaultModel: "gemini-4-neon-high",
    models: [
      { id: "gemini-4-neon-high", label: "Gemini 4 Neon (High)", description: "Deep reasoning" },
      { id: "gemini-4-neon-medium", label: "Gemini 4 Neon (Medium)", description: "Balanced" },
      { id: "gemini-4-neon-low", label: "Gemini 4 Neon (Low)", description: "Fast" },
    ],
    efforts: ["low", "medium", "high"],
    defaultEffort: "medium",
    supportsStructured: true,
  },
};

const supportedAttachmentImage = /\.(png|jpe?g|webp|gif)$/i;

function mimeForImage(p) {
  const ext = path.extname(String(p || "")).toLowerCase();
  if (ext === ".jpg" || ext === ".jpeg") return "image/jpeg";
  if (ext === ".webp") return "image/webp";
  if (ext === ".gif") return "image/gif";
  return "image/png";
}

async function readImageBase64(filePath) {
  const buf = await fsp.readFile(filePath);
  if (buf.length > 20 * 1024 * 1024) throw new Error("Image attachment exceeds 20 MB");
  return { media_type: mimeForImage(filePath), data: buf.toString("base64") };
}

function clip(s, n = 16000) {
  s = String(s ?? "");
  return s.length > n ? s.slice(0, n) + "\n… [truncated]" : s;
}

function makeApproval({ signature, kind = "command", question, command = null, context = "", options }) {
  return {
    signature: signature || crypto.createHash("sha1").update(`${kind}:${question}:${command || ""}:${Date.now()}`).digest("hex").slice(0, 16),
    kind,
    question: String(question || "Approve action?").slice(0, 240),
    command: command ? String(command).slice(0, 2000) : null,
    context: String(context || "").slice(0, 4000),
    options: options || [
      { index: 0, label: "Allow once", tone: "allow" },
      { index: 1, label: "Allow for session", tone: "allow" },
      { index: 2, label: "Deny", tone: "deny" },
    ],
    seenAt: Date.now(),
  };
}

// ---------- Claude Code bidirectional stream-json runner ----------
export class ClaudeStructuredRunner {
  constructor({ id, sessionId, cwd, project, binary, prefix = [], mode, model, effort, resume, env, onEvent, onApproval, onState, onExit }) {
    this.id = id;
    this.agent = "claude";
    this.sessionId = resume || sessionId || crypto.randomUUID();
    this.key = `claude:${this.sessionId}`;
    this.cwd = cwd;
    this.project = project;
    this.binary = binary;
    this.prefix = prefix;
    this.mode = mode || "default";
    this.model = model || null;
    this.effort = effort || null;
    this.resume = resume || null;
    this.env = env || {};
    this.onEvent = onEvent;
    this.onApproval = onApproval;
    this.onState = onState;
    this.onExit = onExit;
    this.proc = null;
    this.pendingApprovals = new Map(); // signature → { requestId, input, options }
    this.toolCalls = new Map(); // tool_use_id → { name, input }
    this.closed = false;
    this.working = false;
    this.turnStartedAt = 0;
    this.seq = 0;
  }

  async start() {
    const args = [
      "-p",
      "--input-format", "stream-json",
      "--output-format", "stream-json",
      "--verbose",
      "--include-partial-messages",
      "--replay-user-messages",
      "--permission-prompts", "host",
    ];
    if (this.resume) args.push("--resume", this.resume);
    else args.push("--session-id", this.sessionId);
    if (this.mode === "unattended") args.push("--dangerously-skip-permissions");
    else if (["acceptEdits", "plan", "auto", "dontAsk"].includes(this.mode)) args.push("--permission-mode", this.mode);
    if (this.model) args.push("--model", this.model);
    if (this.effort) args.push("--effort", this.effort);

    this.proc = spawnProvider(this, args, {
      cwd: this.cwd,
      env: { ...process.env, ...this.env },
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.pid = this.proc.pid;

    let stderrTail = "";
    this.proc.stderr.on("data", (d) => { stderrTail = (stderrTail + d.toString("utf8")).slice(-4000); });
    const rl = readline.createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => { if (line.trim()) this._handleLine(line); });

    this.proc.on("exit", (code, signal) => {
      this.working = false;
      const unexpected = !this.closed && code !== 0 && signal !== "SIGTERM" && signal !== "SIGINT";
      if (unexpected) {
        this.onEvent({
          kind: "agent.crashed",
          key: `crash:${Date.now()}`,
          title: `Claude Code exited unexpectedly (code ${code ?? signal})`,
          detail: { exitCode: code, signal, output: stderrTail },
          notify: true,
        });
      }
      this.onExit?.({ code, signal, stderr: stderrTail, unexpected });
    });

    // Send initialize control handshake
    this._write({
      type: "control_request",
      request_id: `init_${Date.now()}`,
      request: { subtype: "initialize" },
    });

    return { pid: this.pid, sessionId: this.sessionId, key: this.key };
  }

  _write(obj) {
    if (!this.proc || this.proc.killed || !this.proc.stdin.writable) {
      throw Object.assign(new Error("Agent process is not running"), { status: 409 });
    }
    this.proc.stdin.write(JSON.stringify(obj) + "\n");
  }

  async send(text, attachments = []) {
    const content = [];
    const cleanText = String(text || "").trim();
    const extraPaths = [];
    for (const att of attachments || []) {
      if (!att?.path) continue;
      if (supportedAttachmentImage.test(att.path) && fs.existsSync(att.path)) {
        try {
          const img = await readImageBase64(att.path);
          content.push({ type: "image", source: { type: "base64", ...img } });
          this.onEvent({ kind: "agent.image", key: `att:${++this.seq}`, title: path.basename(att.path), detail: { path: att.path, source: "user" } });
        } catch {
          extraPaths.push(att.path);
        }
      } else {
        extraPaths.push(att.path);
      }
    }
    const finalText = [cleanText, ...extraPaths.map((p) => `Attached file: ${p}`)].filter(Boolean).join("\n\n");
    if (finalText) content.push({ type: "text", text: finalText });
    if (!content.length) return { ok: true };

    this.working = true;
    this.turnStartedAt = Date.now();
    this.onState?.({ turn: "working", lastPrompt: cleanText || "[Attachment]" });
    this.onEvent({
      kind: "agent.prompt",
      key: `prompt:${++this.seq}`,
      title: `You: ${(cleanText || "[Attachment]").slice(0, 160)}`,
      detail: { text: finalText.slice(0, 20000), attachments: (attachments || []).map((a) => a.path).filter(Boolean) },
    });
    this._write({
      type: "user",
      session_id: this.sessionId,
      message: { role: "user", content },
    });
    return { ok: true };
  }

  async answer(signature, optionIndex) {
    const pending = this.pendingApprovals.get(signature);
    if (!pending) throw Object.assign(new Error("That approval request is no longer pending."), { status: 409 });
    const opt = pending.options[Number(optionIndex)] || pending.options[0];
    const allow = opt?.tone === "allow";
    this._write({
      type: "control_response",
      response: {
        subtype: "success",
        request_id: pending.requestId,
        response: allow
          ? { behavior: "allow", updatedInput: pending.input || {} }
          : { behavior: "deny", message: "Denied by user in Musa Control" },
      },
    });
    this.pendingApprovals.delete(signature);
    this.onApproval?.(null);
    this.onEvent({
      kind: "agent.approval_answered",
      key: `appr-ans:${signature}`,
      title: `Answered "${opt?.label || (allow ? "Allow" : "Deny")}" to: ${pending.question}`,
      detail: { question: pending.question, option: opt?.label, signature },
    });
    return { ok: true, answered: opt?.label || (allow ? "Allow" : "Deny") };
  }

  async interrupt() {
    try {
      this._write({ type: "control_request", request_id: `int_${Date.now()}`, request: { subtype: "interrupt" } });
    } catch {
      try { this.proc?.kill("SIGINT"); } catch {}
    }
    this.onEvent({ kind: "agent.stopped", key: `stop:${++this.seq}`, title: "Interrupted from Musa Control", detail: {} });
    return { ok: true };
  }

  async setModel(model) {
    this.model = model;
    try {
      this._write({ type: "control_request", request_id: `mdl_${Date.now()}`, request: { subtype: "set_model", model } });
    } catch {}
    this.onState?.({ model });
    return { ok: true, model };
  }

  async stop() {
    this.closed = true;
    try { this.proc?.stdin?.end(); } catch {}
    setTimeout(() => { try { this.proc?.kill("SIGTERM"); } catch {} }, 600).unref();
    setTimeout(() => { try { this.proc?.kill("SIGKILL"); } catch {} }, 2500).unref();
  }

  _handleLine(line) {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }
    if (msg.session_id && !this.sessionId) this.sessionId = msg.session_id;

    // Live streaming deltas
    if (msg.type === "stream_event" && msg.event) {
      const ev = msg.event;
      if (ev.type === "content_block_delta" && ev.delta) {
        if (ev.delta.type === "text_delta" && ev.delta.text) {
          this.onEvent({ kind: "agent.delta", key: `d:${++this.seq}`, title: "", detail: { delta: ev.delta.text }, persist: false });
        } else if (ev.delta.type === "thinking_delta" && ev.delta.thinking) {
          this.onEvent({ kind: "agent.thinking_delta", key: `td:${++this.seq}`, title: "", detail: { delta: ev.delta.thinking }, persist: false });
        }
      }
      return;
    }

    // Programmatic approval request
    if (msg.type === "control_request" && msg.request?.subtype === "can_use_tool") {
      const r = msg.request;
      const cmd = r.input?.command || null;
      const filePath = r.input?.file_path || r.input?.path || null;
      const question = r.description || (cmd ? `Run ${r.tool_name}: ${String(cmd).slice(0, 120)}` : `Allow ${r.display_name || r.tool_name}${filePath ? ` on ${path.basename(filePath)}` : ""}?`);
      const options = [
        { index: 0, label: "Allow once", tone: "allow" },
        { index: 1, label: "Deny", tone: "deny" },
      ];
      const approval = makeApproval({
        signature: `cl-${msg.request_id}`,
        kind: cmd ? "command" : "tool",
        question,
        command: cmd,
        context: JSON.stringify(r.input || {}, null, 2).slice(0, 2000),
        options,
      });
      this.pendingApprovals.set(approval.signature, { requestId: msg.request_id, input: r.input, options, question });
      this.onApproval?.(approval);
      this.onEvent({
        kind: "agent.approval",
        key: `appr:${approval.signature}`,
        title: `Claude Code needs approval: ${question}`,
        detail: { ...approval, follow: { view: "approval" } },
        notify: true,
      });
      return;
    }

    // Assistant message (complete blocks)
    if (msg.type === "assistant" && Array.isArray(msg.message?.content)) {
      if (msg.message.model) this.onState?.({ model: msg.message.model });
      for (const b of msg.message.content) {
        if (b.type === "text" && b.text?.trim()) {
          this.onState?.({ lastMessage: b.text });
          this.onEvent({ kind: "agent.message", key: `msg:${msg.uuid || ++this.seq}`, title: b.text.slice(0, 160), detail: { text: clip(b.text, 40000) } });
          imageEvents(imagePathsIn(b.text, { linksOnly: true }), `msg:${msg.uuid || ++this.seq}`, null,
            { via: "generated", cwd: this.cwd, candidate: true }).forEach(this.onEvent);
        } else if (b.type === "tool_use") {
          this.toolCalls.set(b.id, { name: b.name, input: b.input || {} });
          if (!FILE_EDIT_TOOLS.test(b.name)) this._emitToolUse(b);
        }
      }
      return;
    }

    // Tool results
    if (msg.type === "user" && Array.isArray(msg.message?.content)) {
      for (const b of msg.message.content) {
        if (b.type === "tool_result") this._emitToolResult(b);
      }
      return;
    }

    // Turn complete
    if (msg.type === "result") {
      this.toolCalls.clear();
      this.working = false;
      const durationMs = msg.duration_ms || (this.turnStartedAt ? Date.now() - this.turnStartedAt : 0);
      this.onState?.({ turn: "idle" });
      if (msg.is_error) {
        this.onEvent({
          kind: "agent.error",
          key: `err:${++this.seq}`,
          title: clip(msg.result || "Claude Code reported an error", 400),
          detail: { error: msg.result, durationMs, costUsd: msg.total_cost_usd },
          notify: true,
        });
      } else {
        this.onEvent({
          kind: "agent.done",
          key: `done:${++this.seq}`,
          title: "Finished turn",
          detail: { last: clip(msg.result || "", 2000), durationMs, costUsd: msg.total_cost_usd, usage: msg.usage },
          notify: durationMs >= 15_000,
        });
      }
    }
  }

  _emitToolUse(b) {
    const name = b.name || "tool";
    const inp = b.input || {};
    if (name === "Bash") {
      const cmd = String(inp.command || "");
      const isGit = GIT_CMD_RE.test(cmd);
      const guiApp = GUI_CMD_RE.test(cmd) ? guiAppOf(cmd) : null;
      this.onEvent({
        kind: isGit ? "agent.git" : "agent.command",
        key: `tu:${b.id}`,
        title: inp.description || cmd.slice(0, 160),
        detail: { command: cmd, description: inp.description || "", commandRef: b.id, toolUseId: b.id, isGit, ...(guiApp ? { guiApp } : {}) },
        follow: followForCommand(cmd),
      });
    } else if (FILE_EDIT_TOOLS.test(name)) {
      const filePath = inp.file_path || inp.notebook_path || "";
      let diff = null;
      let edits = null;
      if (name === "Edit" && typeof inp.old_string === "string" && typeof inp.new_string === "string") {
        diff = unifiedDiff(inp.old_string, inp.new_string, { path: path.basename(filePath || "file") });
        edits = [{ old: clip(inp.old_string, 8000), new: clip(inp.new_string, 8000) }];
      } else if (name === "MultiEdit" && Array.isArray(inp.edits)) {
        edits = inp.edits.slice(0, 20).map((x) => ({ old: clip(x.old_string ?? "", 8000), new: clip(x.new_string ?? "", 8000) }));
        if (edits.length === 1) diff = unifiedDiff(edits[0].old, edits[0].new, { path: path.basename(filePath || "file") });
      }
      const writtenContent = name === "Write" && typeof inp.content === "string" ? clip(inp.content, 24000) : null;
      this.onEvent({
        kind: "agent.edit",
        key: `tu:${b.id}`,
        title: `${name === "Write" ? "Wrote" : "Edited"} ${path.basename(filePath || "file")}`,
        detail: {
          tool: name,
          path: filePath,
          change: name === "Write" ? "write" : "update",
          diff,
          ...(edits ? { edits } : {}),
          ...(writtenContent != null ? { writtenContent } : {}),
          toolUseId: b.id,
        },
        follow: filePath ? { view: "diff", path: filePath } : null,
      });
    } else if (name === "Read" && inp.file_path) {
      if (localImagePath(inp.file_path)) {
        this.onEvent({
          kind: "agent.image",
          key: `tu:${b.id}`,
          title: path.basename(inp.file_path),
          detail: { path: inp.file_path, source: "agent", via: "read" },
          follow: { view: "screenshot", path: inp.file_path },
        });
      } else {
        this.onEvent({
          kind: "agent.read",
          key: `tu:${b.id}`,
          title: `Reading ${path.basename(inp.file_path)}`,
          detail: { path: inp.file_path, startLine: inp.offset || null, limit: inp.limit || null, toolUseId: b.id },
          follow: { view: "file", path: inp.file_path },
          persist: false,
        });
      }
    } else if (SEARCH_TOOL_RE.test(name)) {
      const query = String(inp.pattern || inp.query || inp.glob || "").slice(0, 200);
      const searchPath = inp.path || inp.file_path || null;
      this.onEvent({
        kind: "agent.tool",
        key: `tu:${b.id}`,
        title: `${name}${query ? ` ${query}` : searchPath ? ` ${path.basename(searchPath)}` : ""}`,
        detail: { tool: name, query, path: searchPath, input: clip(JSON.stringify(inp), 2000), toolUseId: b.id },
        follow: { view: "search", query, ...(searchPath ? { path: searchPath } : {}) },
        persist: false,
      });
    } else {
      const browser = BROWSER_TOOL_RE.test(name);
      this.onEvent({
        kind: "agent.tool",
        key: `tu:${b.id}`,
        title: `${name}${inp.file_path ? ` ${path.basename(inp.file_path)}` : inp.pattern ? ` ${inp.pattern}` : ""}`,
        detail: { tool: name, path: inp.file_path || inp.path || null, input: clip(JSON.stringify(inp), 2000), toolUseId: b.id },
        follow: webFollow(name, inp) || (browser ? { view: "vnc" } : { view: "activity" }),
      });
    }
  }

  _emitToolResult(b) {
    const call = this.toolCalls.get(b.tool_use_id);
    this.toolCalls.delete(b.tool_use_id);
    if (call && FILE_EDIT_TOOLS.test(call.name) && !b.is_error) this._emitToolUse({ ...call, id: b.tool_use_id });
    const outText = typeof b.content === "string"
      ? b.content
      : Array.isArray(b.content)
        ? b.content.filter((c) => c.type === "text").map((c) => c.text).join("\n")
        : "";
    if (!localImagePath(call?.input?.file_path)) {
      commandImageEvents(call?.name === "Bash" && !b.is_error ? call.input.command : "", outText,
        `img:${b.tool_use_id}`, null, call?.input?.cwd || this.cwd, b.tool_use_id).forEach(this.onEvent);
    }
    if (call?.name === "Bash") {
      const cmd = String(call.input?.command || "");
      const isTest = TEST_CMD_RE.test(cmd);
      const kind = b.is_error ? "agent.command_failed" : isTest ? "agent.test" : "agent.command_done";
      this.onEvent({
        kind,
        key: `tr:${b.tool_use_id}`,
        title: call.input?.description || cmd.slice(0, 160),
        detail: { command: cmd, cwd: call.input?.cwd || this.cwd, output: clip(outText, 12000), ok: !b.is_error, test: isTest, isGit: GIT_CMD_RE.test(cmd), toolUseId: b.tool_use_id, commandRef: b.tool_use_id },
        follow: isTest ? { view: "tests" } : { view: "terminal" },
      });
    }
  }
}

// ---------- Codex app-server JSON-RPC v2 runner ----------
export class CodexStructuredRunner {
  constructor({ id, sessionId, cwd, project, binary, prefix = [], mode, model, effort, resume, env, onEvent, onApproval, onState, onExit }) {
    this.id = id;
    this.agent = "codex";
    this.sessionId = resume || sessionId || null;
    this.key = this.sessionId ? `codex:${this.sessionId}` : `codex:${id}`;
    this.cwd = cwd;
    this.project = project;
    this.binary = binary;
    this.prefix = prefix;
    this.mode = mode || "default";
    this.model = model || null;
    this.effort = effort || null;
    this.resume = resume || null;
    this.env = env || {};
    this.onEvent = onEvent;
    this.onApproval = onApproval;
    this.onState = onState;
    this.onExit = onExit;
    this.proc = null;
    this.rpcId = 0;
    this.pendingRpc = new Map();
    this.pendingApprovals = new Map(); // signature → { rpcId, method, options, question }
    this.activeTurnId = null;
    this.closed = false;
    this.working = false;
    this.turnStartedAt = 0;
    this.seq = 0;
  }

  async start() {
    this.proc = spawnProvider(this, ["app-server", "--stdio"], {
      cwd: this.cwd,
      env: { ...process.env, ...this.env },
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.pid = this.proc.pid;

    let stderrTail = "";
    this.proc.stderr.on("data", (d) => { stderrTail = (stderrTail + d.toString("utf8")).slice(-4000); });
    const rl = readline.createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => { if (line.trim()) this._handleLine(line); });

    this.proc.on("exit", (code, signal) => {
      this.working = false;
      for (const [, p] of this.pendingRpc) p.reject(new Error(`codex app-server exited (${code ?? signal})`));
      this.pendingRpc.clear();
      const unexpected = !this.closed && code !== 0 && signal !== "SIGTERM" && signal !== "SIGINT";
      if (unexpected) {
        this.onEvent({
          kind: "agent.crashed",
          key: `crash:${Date.now()}`,
          title: `Codex exited unexpectedly (code ${code ?? signal})`,
          detail: { exitCode: code, signal, output: stderrTail },
          notify: true,
        });
      }
      this.onExit?.({ code, signal, stderr: stderrTail, unexpected });
    });

    await this._request("initialize", { clientInfo: { name: "musa-control", version: "0.5.0" } });
    this._notify("initialized", {});

    const approvalPolicy = this.mode === "unattended" ? "never" : "on-request";
    const sandbox = this.mode === "unattended" ? "danger-full-access" : this.mode === "read-only" ? "read-only" : "workspace-write";
    let threadRes;
    if (this.resume) {
      threadRes = await this._request("thread/resume", { threadId: this.resume, cwd: this.cwd, model: this.model || undefined, approvalPolicy, sandbox });
    } else {
      threadRes = await this._request("thread/start", { cwd: this.cwd, model: this.model || undefined, approvalPolicy, sandbox });
    }
    this.sessionId = threadRes?.thread?.id || threadRes?.threadId || this.sessionId || this.id;
    this.key = `codex:${this.sessionId}`;

    return { pid: this.pid, sessionId: this.sessionId, key: this.key };
  }

  _write(obj) {
    if (!this.proc || this.proc.killed || !this.proc.stdin.writable) {
      throw Object.assign(new Error("Codex app-server is not running"), { status: 409 });
    }
    this.proc.stdin.write(JSON.stringify(obj) + "\n");
  }

  _notify(method, params) { this._write({ jsonrpc: "2.0", method, params }); }

  _request(method, params, timeoutMs = 30000) {
    const id = ++this.rpcId;
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => { this.pendingRpc.delete(id); reject(new Error(`Codex RPC ${method} timed out`)); }, timeoutMs);
      this.pendingRpc.set(id, {
        resolve: (v) => { clearTimeout(t); resolve(v); },
        reject: (e) => { clearTimeout(t); reject(e); },
      });
      this._write({ jsonrpc: "2.0", id, method, params });
    });
  }

  _buildInput(text, attachments = []) {
    const input = [];
    const cleanText = String(text || "").trim();
    const extraPaths = [];
    for (const att of attachments || []) {
      if (!att?.path) continue;
      if (supportedAttachmentImage.test(att.path) && fs.existsSync(att.path)) {
        input.push({ type: "localImage", path: att.path });
        this.onEvent({ kind: "agent.image", key: `att:${++this.seq}`, title: path.basename(att.path), detail: { path: att.path, source: "user" } });
      } else {
        extraPaths.push(att.path);
      }
    }
    const finalText = [cleanText, ...extraPaths.map((p) => `Attached file: ${p}`)].filter(Boolean).join("\n\n");
    if (finalText) input.unshift({ type: "text", text: finalText });
    return { input, finalText, cleanText };
  }

  async send(text, attachments = []) {
    const { input, finalText, cleanText } = this._buildInput(text, attachments);
    if (!input.length) return { ok: true };
    this.onEvent({
      kind: "agent.prompt",
      key: `prompt:${++this.seq}`,
      title: `You: ${(cleanText || "[Attachment]").slice(0, 160)}`,
      detail: { text: finalText.slice(0, 20000), attachments: (attachments || []).map((a) => a.path).filter(Boolean) },
    });
    if (this.working && this.activeTurnId) {
      await this._request("turn/steer", { threadId: this.sessionId, expectedTurnId: this.activeTurnId, input });
      return { ok: true, steered: true };
    }
    this.working = true;
    this.turnStartedAt = Date.now();
    this.onState?.({ turn: "working", lastPrompt: cleanText || "[Attachment]" });
    const res = await this._request("turn/start", {
      threadId: this.sessionId,
      input,
      ...(this.model ? { model: this.model } : {}),
      ...(this.effort ? { effort: this.effort } : {}),
    });
    this.activeTurnId = res?.turn?.id || res?.turnId || this.activeTurnId;
    return { ok: true };
  }

  async answer(signature, optionIndex) {
    const pending = this.pendingApprovals.get(signature);
    if (!pending) throw Object.assign(new Error("That approval request is no longer pending."), { status: 409 });
    const opt = pending.options[Number(optionIndex)] || pending.options[0];
    const decision = opt?.decision || (opt?.tone === "allow" ? "accept" : "decline");
    this._write({ jsonrpc: "2.0", id: pending.rpcId, result: { decision } });
    this.pendingApprovals.delete(signature);
    this.onApproval?.(null);
    this.onEvent({
      kind: "agent.approval_answered",
      key: `appr-ans:${signature}`,
      title: `Answered "${opt?.label || decision}" to: ${pending.question}`,
      detail: { question: pending.question, option: opt?.label, signature },
    });
    return { ok: true, answered: opt?.label || decision };
  }

  async interrupt() {
    if (this.activeTurnId) {
      await this._request("turn/interrupt", { threadId: this.sessionId, turnId: this.activeTurnId }).catch(() => {});
    }
    this.onEvent({ kind: "agent.stopped", key: `stop:${++this.seq}`, title: "Interrupted from Musa Control", detail: {} });
    return { ok: true };
  }

  async setModel(model, effort) {
    if (model) this.model = model;
    if (effort) this.effort = effort;
    this.onState?.({ model: this.model, effort: this.effort });
    return { ok: true, model: this.model, effort: this.effort };
  }

  async stop() {
    this.closed = true;
    try { this.proc?.stdin?.end(); } catch {}
    setTimeout(() => { try { this.proc?.kill("SIGTERM"); } catch {} }, 600).unref();
    setTimeout(() => { try { this.proc?.kill("SIGKILL"); } catch {} }, 2500).unref();
  }

  _handleLine(line) {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }

    // Response to our RPC request
    if (msg.id != null && !msg.method) {
      const p = this.pendingRpc.get(msg.id);
      if (p) {
        this.pendingRpc.delete(msg.id);
        if (msg.error) p.reject(new Error(msg.error.message || JSON.stringify(msg.error)));
        else p.resolve(msg.result);
      }
      return;
    }

    // Server-to-client approval request
    if (msg.id != null && msg.method) {
      this._handleServerRequest(msg);
      return;
    }

    // Notifications
    const m = msg.method, p = msg.params || {};
    if (m === "turn/started") {
      this.working = true;
      this.activeTurnId = p.turn?.id || p.turnId || this.activeTurnId;
      this.turnStartedAt = Date.now();
      this.onState?.({ turn: "working" });
    } else if (m === "item/agentMessage/delta" && p.delta) {
      this.onEvent({ kind: "agent.delta", key: `d:${++this.seq}`, title: "", detail: { delta: p.delta }, persist: false });
    } else if ((m === "item/reasoning/summaryTextDelta" || m === "item/reasoning/textDelta") && p.delta) {
      this.onEvent({ kind: "agent.thinking_delta", key: `td:${++this.seq}`, title: "", detail: { delta: p.delta }, persist: false });
    } else if (m === "item/commandExecution/outputDelta" && p.delta) {
      this.onEvent({ kind: "agent.command_delta", key: `cd:${++this.seq}`, title: "", detail: { itemId: p.itemId, delta: p.delta }, persist: false });
    } else if (m === "item/started" && p.item) {
      const it = p.item;
      if (it.type === "commandExecution") {
        const cmd = Array.isArray(it.command) ? it.command.join(" ") : String(it.command || "");
        const isGit = GIT_CMD_RE.test(cmd);
        const guiApp = GUI_CMD_RE.test(cmd) ? guiAppOf(cmd) : null;
        this.onEvent({
          kind: isGit ? "agent.git" : "agent.command",
          key: `cs:${it.id}`,
          title: cmd.slice(0, 160),
          detail: { command: cmd, cwd: it.cwd, itemId: it.id, commandRef: it.id, isGit, ...(guiApp ? { guiApp } : {}) },
          follow: followForCommand(cmd),
        });
      }
    } else if (m === "item/completed" && p.item) {
      this._handleItemCompleted(p.item);
    } else if (m === "turn/completed") {
      this.working = false;
      this.activeTurnId = null;
      const durationMs = this.turnStartedAt ? Date.now() - this.turnStartedAt : 0;
      this.onState?.({ turn: "idle" });
      if (p.turn?.status === "failed" || p.error) {
        this.onEvent({ kind: "agent.error", key: `err:${++this.seq}`, title: clip(p.error?.message || "Codex turn failed", 400), detail: { error: p.error }, notify: true });
      } else {
        this.onEvent({ kind: "agent.done", key: `done:${++this.seq}`, title: "Finished turn", detail: { durationMs }, notify: durationMs >= 15_000 });
      }
    } else if (m === "serverRequest/resolved") {
      this.onApproval?.(null);
      this.onEvent({ kind: "agent.approval_cleared", key: `ac:${++this.seq}`, title: "Approval closed", detail: {}, persist: false });
    } else if (m === "error") {
      this.onEvent({ kind: "agent.error", key: `err:${++this.seq}`, title: clip(p.message || p.error?.message || "Codex error", 400), detail: p, notify: true });
    }
  }

  _handleItemCompleted(it) {
    if (it.type === "agentMessage") {
      const text = it.text || (Array.isArray(it.content) ? it.content.map((c) => c.text || "").join("") : "");
      if (text.trim()) {
        this.onState?.({ lastMessage: text });
        this.onEvent({ kind: "agent.message", key: `msg:${it.id || ++this.seq}`, title: text.slice(0, 160), detail: { text: clip(text, 40000) } });
        imageEvents(imagePathsIn(text, { linksOnly: true }), `msg:${it.id || ++this.seq}`, null,
          { via: "generated", cwd: this.cwd, candidate: true }).forEach(this.onEvent);
      }
    } else if (it.type === "commandExecution") {
      const cmd = Array.isArray(it.command) ? it.command.join(" ") : String(it.command || "");
      const out = it.aggregatedOutput || it.aggregated_output || "";
      const exitCode = it.exitCode ?? it.exit_code ?? null;
      const ok = exitCode != null ? exitCode === 0 : it.status === "completed" ? true : it.status === "failed" || it.status === "declined" ? false : null;
      const isTest = TEST_CMD_RE.test(cmd);
      commandImageEvents(ok ? cmd : "", out, `img:${it.id}`, null, it.cwd || this.cwd, it.id).forEach(this.onEvent);
      this.onEvent({
        kind: ok === false ? "agent.command_failed" : isTest ? "agent.test" : "agent.command_done",
        key: `cdone:${it.id || ++this.seq}`,
        title: cmd.slice(0, 160),
        detail: { command: cmd, cwd: it.cwd || this.cwd, durationMs: it.durationMs ?? it.duration_ms, output: clip(out, 12000), exitCode, ok, test: isTest, isGit: GIT_CMD_RE.test(cmd), itemId: it.id, commandRef: it.id },
        follow: isTest ? { view: "tests" } : { view: "terminal" },
      });
    } else if (it.type === "fileChange" && it.changes) {
      if (it.status && it.status !== "completed") return;
      const entries = Array.isArray(it.changes) ? it.changes.map((c) => [c.path, c]) : Object.entries(it.changes);
      for (const [filePath, info] of entries) {
        const diff = info?.diff || info?.unified_diff || null;
        const change = info?.kind?.type || info?.type || (typeof info?.kind === "string" ? info.kind : "update");
        this.onEvent({
          kind: "agent.edit",
          key: `fc:${it.id}:${filePath}`,
          title: `${change} ${path.basename(filePath)}`,
          detail: { path: filePath, diff, change, changeType: change },
          follow: { view: "diff", path: filePath },
        });
      }
    } else if (["imageView", "imageGeneration"].includes(it.type)) {
      const file = localImagePath(it.path || it.savedPath || it.saved_path);
      if (file) imageEvents([file], `img:${it.id}`, null,
        { via: it.type === "imageGeneration" ? "generated" : "view", cwd: this.cwd }).forEach(this.onEvent);
    } else if (it.type === "mcpToolCall" || it.type === "dynamicToolCall" || it.type === "webSearch") {
      const toolName = it.tool || it.name || it.type;
      const isSearch = it.type === "webSearch";
      const file = /(?:^|[._])view_image$/.test(toolName) && localImagePath((it.arguments || it.input)?.path);
      if (file) imageEvents([file], `img:${it.id}`, null, { via: "view", cwd: this.cwd }).forEach(this.onEvent);
      this.onEvent({
        kind: "agent.tool",
        key: `tool:${it.id || ++this.seq}`,
        title: it.tool || it.name || it.query || it.type,
        detail: { tool: toolName, query: it.query || null, result: clip(JSON.stringify(it.result || ""), 2000) },
        follow: webFollow(isSearch ? "web_search" : toolName, isSearch ? { query: it.query } : (it.arguments || it.input)) || (BROWSER_TOOL_RE.test(toolName) ? { view: "vnc" } : { view: "activity" }),
      });
    }
  }

  _handleServerRequest(msg) {
    const p = msg.params || {};
    const cmd = Array.isArray(p.command) ? p.command.join(" ") : p.command || null;
    const question = p.reason || (cmd ? `Run command: ${String(cmd).slice(0, 120)}` : `Approve ${msg.method}?`);
    const options = [
      { index: 0, label: "Allow once", tone: "allow", decision: "accept" },
      { index: 1, label: "Allow for session", tone: "allow", decision: "acceptForSession" },
      { index: 2, label: "Decline", tone: "deny", decision: "decline" },
    ];
    const approval = makeApproval({
      signature: `cx-${msg.id}`,
      kind: cmd ? "command" : "file",
      question,
      command: cmd,
      context: p.reason || cmd || JSON.stringify(p, null, 2).slice(0, 2000),
      options,
    });
    this.pendingApprovals.set(approval.signature, { rpcId: msg.id, method: msg.method, options, question });
    this.onApproval?.(approval);
    this.onEvent({
      kind: "agent.approval",
      key: `appr:${approval.signature}`,
      title: `Codex needs approval: ${question}`,
      detail: { ...approval, follow: { view: "approval" } },
      notify: true,
    });
  }
}

// ---------- Antigravity (agy acp) JSON-RPC runner ----------
export class AgyStructuredRunner {
  constructor({ id, sessionId, cwd, project, binary, prefix = [], mode, model, effort, resume, env, onEvent, onApproval, onState, onExit }) {
    this.id = id;
    this.agent = "gemini";
    this.sessionId = resume || sessionId || null;
    this.key = this.sessionId ? `gemini:${this.sessionId}` : `gemini:${id}`;
    this.cwd = cwd;
    this.project = project;
    this.binary = binary;
    this.prefix = prefix;
    this.mode = mode || "accept-edits";
    this.model = model || null;
    this.effort = effort || null;
    this.resume = resume || null;
    this.env = env || {};
    this.onEvent = onEvent;
    this.onApproval = onApproval;
    this.onState = onState;
    this.onExit = onExit;
    this.proc = null;
    this.rpcId = 0;
    this.pendingRpc = new Map();
    this.pendingApprovals = new Map();
    this.closed = false;
    this.working = false;
    this.turnStartedAt = 0;
    this.toolCalls = new Map();
    this.accumulatedText = "";
    this.seq = 0;
  }

  async start() {
    const args = ["acp", "--stdio", "--process-per-session"];
    this.proc = spawnProvider(this, args, {
      cwd: this.cwd,
      env: { ...process.env, ...this.env },
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.pid = this.proc.pid;

    let stderrTail = "";
    this.proc.stderr.on("data", (d) => { stderrTail = (stderrTail + d.toString("utf8")).slice(-4000); });
    const rl = readline.createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => { if (line.trim()) this._handleLine(line); });

    this.proc.on("exit", (code, signal) => {
      this.working = false;
      for (const [, p] of this.pendingRpc) p.reject(new Error(`agy acp exited (${code ?? signal})`));
      this.pendingRpc.clear();
      const unexpected = !this.closed && code !== 0 && signal !== "SIGTERM" && signal !== "SIGINT";
      if (unexpected) {
        this.onEvent({
          kind: "agent.crashed",
          key: `crash:${Date.now()}`,
          title: `Gemini · Antigravity exited unexpectedly (code ${code ?? signal})`,
          detail: { exitCode: code, signal, output: stderrTail },
          notify: true,
        });
      }
      this.onExit?.({ code, signal, stderr: stderrTail, unexpected });
    });

    await this._request("initialize", { protocolVersion: 1, clientCapabilities: {} });
    let sessRes;
    if (this.resume) {
      sessRes = await this._request("session/load", { sessionId: this.resume, cwd: this.cwd, mcpServers: [] });
      this.sessionId = this.resume;
    } else {
      sessRes = await this._request("session/new", { cwd: this.cwd, mcpServers: [] });
      this.sessionId = sessRes?.sessionId || this.id;
    }
    this.key = `gemini:${this.sessionId}`;
    if (this.model) await this._request("session/set_model", { sessionId: this.sessionId, modelId: this.model }).catch(() => {});
    if (this.mode && ["accept-edits", "plan", "auto"].includes(this.mode)) {
      await this._request("session/set_mode", { sessionId: this.sessionId, modeId: this.mode }).catch(() => {});
    }

    return { pid: this.pid, sessionId: this.sessionId, key: this.key };
  }

  _write(obj) {
    if (!this.proc || this.proc.killed || !this.proc.stdin.writable) {
      throw Object.assign(new Error("Antigravity ACP process is not running"), { status: 409 });
    }
    this.proc.stdin.write(JSON.stringify(obj) + "\n");
  }

  _request(method, params, timeoutMs = 600000) {
    const id = ++this.rpcId;
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => { this.pendingRpc.delete(id); reject(new Error(`ACP ${method} timed out`)); }, timeoutMs);
      this.pendingRpc.set(id, {
        resolve: (v) => { clearTimeout(t); resolve(v); },
        reject: (e) => { clearTimeout(t); reject(e); },
      });
      this._write({ jsonrpc: "2.0", id, method, params });
    });
  }

  async send(text, attachments = []) {
    const prompt = [];
    const cleanText = String(text || "").trim();
    const extraPaths = [];
    for (const att of attachments || []) {
      if (!att?.path) continue;
      if (supportedAttachmentImage.test(att.path) && fs.existsSync(att.path)) {
        try {
          const img = await readImageBase64(att.path);
          prompt.push({ type: "image", mimeType: img.media_type, data: img.data });
          this.onEvent({ kind: "agent.image", key: `att:${++this.seq}`, title: path.basename(att.path), detail: { path: att.path, source: "user" } });
        } catch {
          extraPaths.push(att.path);
        }
      } else {
        extraPaths.push(att.path);
      }
    }
    const finalText = [cleanText, ...extraPaths.map((p) => `Attached file: ${p}`)].filter(Boolean).join("\n\n");
    if (finalText) prompt.unshift({ type: "text", text: finalText });
    if (!prompt.length) return { ok: true };

    this.working = true;
    this.accumulatedText = "";
    this.turnStartedAt = Date.now();
    this.onState?.({ turn: "working", lastPrompt: cleanText || "[Attachment]" });
    this.onEvent({
      kind: "agent.prompt",
      key: `prompt:${++this.seq}`,
      title: `You: ${(cleanText || "[Attachment]").slice(0, 160)}`,
      detail: { text: finalText.slice(0, 20000), attachments: (attachments || []).map((a) => a.path).filter(Boolean) },
    });

    // session/prompt runs asynchronously until turn completion
    this._request("session/prompt", { sessionId: this.sessionId, prompt }).then((res) => {
      this.working = false;
      const durationMs = this.turnStartedAt ? Date.now() - this.turnStartedAt : 0;
      if (this.accumulatedText.trim()) {
        this.onState?.({ lastMessage: this.accumulatedText });
        this.onEvent({ kind: "agent.message", key: `msg:${++this.seq}`, title: this.accumulatedText.slice(0, 160), detail: { text: clip(this.accumulatedText, 40000) } });
        imageEvents(imagePathsIn(this.accumulatedText, { linksOnly: true }), `msg:${this.seq}`, null,
          { via: "generated", cwd: this.cwd, candidate: true }).forEach(this.onEvent);
        this.accumulatedText = "";
      }
      this.onState?.({ turn: "idle" });
      this.onEvent({ kind: "agent.done", key: `done:${++this.seq}`, title: "Finished turn", detail: { stopReason: res?.stopReason, durationMs }, notify: durationMs >= 15_000 });
    }).catch((err) => {
      this.working = false;
      this.onState?.({ turn: "idle" });
      this.onEvent({ kind: "agent.error", key: `err:${++this.seq}`, title: clip(err.message, 400), detail: {}, notify: true });
    });
    return { ok: true };
  }

  async answer(signature, optionIndex) {
    const pending = this.pendingApprovals.get(signature);
    if (!pending) throw Object.assign(new Error("That approval request is no longer pending."), { status: 409 });
    const opt = pending.options[Number(optionIndex)] || pending.options[0];
    this._write({ jsonrpc: "2.0", id: pending.rpcId, result: { outcome: { outcome: "selected", optionId: opt.optionId } } });
    this.pendingApprovals.delete(signature);
    this.onApproval?.(null);
    this.onEvent({
      kind: "agent.approval_answered",
      key: `appr-ans:${signature}`,
      title: `Answered "${opt.label}" to: ${pending.question}`,
      detail: { question: pending.question, option: opt.label, signature },
    });
    return { ok: true, answered: opt.label };
  }

  async interrupt() {
    this._write({ jsonrpc: "2.0", method: "session/cancel", params: { sessionId: this.sessionId } });
    this.onEvent({ kind: "agent.stopped", key: `stop:${++this.seq}`, title: "Interrupted from Musa Control", detail: {} });
    return { ok: true };
  }

  async setModel(model) {
    this.model = model;
    await this._request("session/set_model", { sessionId: this.sessionId, modelId: model }).catch(() => {});
    this.onState?.({ model });
    return { ok: true, model };
  }

  async stop() {
    this.closed = true;
    try { this.proc?.stdin?.end(); } catch {}
    setTimeout(() => { try { this.proc?.kill("SIGTERM"); } catch {} }, 600).unref();
    setTimeout(() => { try { this.proc?.kill("SIGKILL"); } catch {} }, 2500).unref();
  }

  _handleLine(line) {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }

    if (msg.id != null && !msg.method) {
      const p = this.pendingRpc.get(msg.id);
      if (p) {
        this.pendingRpc.delete(msg.id);
        if (msg.error) p.reject(new Error(msg.error.message || JSON.stringify(msg.error)));
        else p.resolve(msg.result);
      }
      return;
    }

    if (msg.id != null && msg.method === "session/request_permission") {
      const p = msg.params || {};
      const opts = (p.options || []).map((o, i) => ({
        index: i,
        optionId: o.optionId,
        label: o.name || o.optionId,
        tone: /reject|deny/i.test(o.kind || o.name || "") ? "deny" : "allow",
      }));
      const question = p.toolCall?.title || "Allow Antigravity action?";
      const approval = makeApproval({
        signature: `ag-${msg.id}`,
        kind: "tool",
        question,
        context: JSON.stringify(p.toolCall || {}, null, 2).slice(0, 2000),
        options: opts.length ? opts : [{ index: 0, optionId: "allow_once", label: "Allow once", tone: "allow" }, { index: 1, optionId: "reject_once", label: "Reject", tone: "deny" }],
      });
      this.pendingApprovals.set(approval.signature, { rpcId: msg.id, options: approval.options, question });
      this.onApproval?.(approval);
      this.onEvent({
        kind: "agent.approval",
        key: `appr:${approval.signature}`,
        title: `Gemini · Antigravity needs approval: ${question}`,
        detail: { ...approval, follow: { view: "approval" } },
        notify: true,
      });
      return;
    }

    if (msg.method === "session/update" && msg.params?.update) {
      const u = msg.params.update;
      const kind = u.sessionUpdate;
      if (kind === "agent_message_chunk" && u.content?.text) {
        this.accumulatedText += u.content.text;
        this.onEvent({ kind: "agent.delta", key: `d:${++this.seq}`, title: "", detail: { delta: u.content.text }, persist: false });
      } else if (kind === "agent_thought_chunk" && u.content?.text) {
        this.onEvent({ kind: "agent.thinking_delta", key: `td:${++this.seq}`, title: "", detail: { delta: u.content.text }, persist: false });
      } else if (kind === "tool_call" || kind === "tool_call_update") {
        const title = u.title || this.toolCalls.get(u.toolCallId)?.title || u.toolCallId || "Tool";
        const isDone = u.status === "completed" || u.status === "failed";
        const previous = this.toolCalls.get(u.toolCallId);
        const locations = u.locations || previous?.locations || [];
        const toolKind = String(u.kind || previous?.kind || "").toLowerCase();
        const raw = u.rawInput || previous?.rawInput || {};
        const firstLoc = locations[0];
        const locPath = firstLoc?.path || raw.file_path || raw.absolute_path || raw.path || null;
        const locLine = firstLoc?.line || null;
        if (!isDone && kind === "tool_call") {
          this.toolCalls.set(u.toolCallId, u);
          if (toolKind === "read" && locPath && !localImagePath(locPath)) {
            this.onEvent({ kind: "agent.read", key: `tc-start:${u.toolCallId}`, title: `Reading ${path.basename(locPath)}`, detail: { path: locPath, startLine: locLine }, follow: { view: "file", path: locPath }, persist: false });
          } else if (toolKind === "execute") {
            this.onEvent({ kind: "agent.command", key: `tc-start:${u.toolCallId}`, title, detail: { command: title, commandRef: u.toolCallId }, follow: followForCommand(title), persist: false });
          } else if (toolKind === "search") {
            this.onEvent({ kind: "agent.tool", key: `tc-start:${u.toolCallId}`, title, detail: { tool: "search", query: title, path: locPath }, follow: { view: "search", query: title, ...(locPath ? { path: locPath } : {}) }, persist: false });
          }
        }
        if (isDone) {
          this.toolCalls.delete(u.toolCallId);
          const text = Array.isArray(u.content) ? u.content.map((c) => c.content?.text || c.text || "").join("\n") : "";
          const images = [...new Set([locPath, ...locations.map((loc) => loc.path)].filter(localImagePath))];
          if (toolKind === "read" && images.length) {
            imageEvents(images, `img:${u.toolCallId}`, null, { via: "read", cwd: this.cwd }).forEach(this.onEvent);
          } else {
            commandImageEvents(toolKind === "execute" && u.status === "completed" ? raw.command || previous?.title : "",
              text, `img:${u.toolCallId}`, null, this.cwd, u.toolCallId).forEach(this.onEvent);
          }
          const diffBlock = Array.isArray(u.content) ? u.content.find((c) => c.type === "diff") : null;
          if (diffBlock?.path && u.status === "completed") {
            const oldT = diffBlock.oldText || "";
            const newT = diffBlock.newText || "";
            const diff = unifiedDiff(oldT, newT, { path: path.basename(diffBlock.path) });
            const edits = [{ old: clip(oldT, 8000), new: clip(newT, 8000) }];
            this.onEvent({
              kind: "agent.edit",
              key: `tc:${u.toolCallId}`,
              title: `Edited ${path.basename(diffBlock.path)}`,
              detail: { path: diffBlock.path, diff, edits, change: oldT ? "update" : "write" },
              follow: { view: "diff", path: diffBlock.path },
            });
          } else {
            const isExec = toolKind === "execute";
            this.onEvent({
              kind: isExec ? (u.status === "failed" ? "agent.command_failed" : "agent.command_done") : "agent.tool",
              key: `tc:${u.toolCallId}:${u.status}`,
              title,
              detail: { tool: title, command: isExec ? title : null, commandRef: u.toolCallId, output: clip(text, 8000), ok: u.status !== "failed", path: locPath },
              follow: isExec ? followForCommand(title) : BROWSER_TOOL_RE.test(title) ? { view: "vnc" } : { view: "activity" },
            });
          }
        }
      }
    }
  }
}

export function createStructuredRunner(opts) {
  if (opts.agent === "claude") return new ClaudeStructuredRunner(opts);
  if (opts.agent === "codex") return new CodexStructuredRunner(opts);
  if (opts.agent === "gemini") return new AgyStructuredRunner(opts);
  throw Object.assign(new Error(`Unsupported structured agent: ${opts.agent}`), { status: 400 });
}
