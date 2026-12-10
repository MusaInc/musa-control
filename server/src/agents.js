// Agent supervisor: every Claude Code and Codex session on the machine.
//
// * Sessions are discovered from the agents' own transcripts (Claude Code
//   ~/.claude/projects/<cwd>/<id>.jsonl, Codex ~/.codex/sessions/**), tailed
//   incrementally, and turned into timeline events. Existing sessions and
//   their history are only read, never modified.
// * Live processes are matched to sessions; when a process runs inside a
//   tmux pane, Musa Control can type into it, interrupt it, and answer its
//   on-screen approval prompts (only when the user taps an option).
// * Sessions launched from the app run as interactive TUIs in their own tmux
//   session (`mc-…`), so they survive app disconnects, and the agent's normal
//   permission prompts stay in force.
import fs from "node:fs";
import os from "node:os";
import fsp from "node:fs/promises";
import path from "node:path";
import crypto from "node:crypto";
import { processTable, cwdOf } from "./platform.js";
import * as tmux from "./tmux.js";
import { parseAgyPrompt, parsePrompt, keysFor } from "./prompts.js";
import { scopesAvailable, scopePrefix, stopScopes, processScope } from "./session-scopes.js";
import { observeShell } from "./shell-activity.js";
import { imagePathsIn, commandImageCwd, localImagePath, resolveImagePath } from "./image-paths.js";
import { parseClaudeLine, parseCodexLine, parseGeminiLine } from "./transcripts.js";
import { must, run } from "./exec.js";
const BIN_DIR = new URL("../bin", import.meta.url).pathname; // musa-preview
import { expand, resolveBinary } from "./config.js";
import { agyArgs, agyRoot, agyConversations, agyWorkspaceConversation, agyModel, agySteps, createAgyImages, clean } from "./antigravity.js";
import { createStructuredRunner, PROVIDER_MODELS } from "./structured-agents.js";

export const SESSION_MARKER = "MUSA_CONTROL_SESSION";
export const shq = (s) => `'${String(s).replace(/'/g, `'\\''`)}'`;
export const AGENTS = ["claude", "codex", "gemini"];
export { PROVIDER_MODELS };
const PARSERS = { claude: parseClaudeLine, codex: parseCodexLine, gemini: parseGeminiLine };
export const agentName = (a) => ({ claude: "Claude Code", codex: "Codex", gemini: "Gemini · Antigravity" })[a] || a;
const DAY = 86400_000;
const SIZE = { w: 180, h: 50 }; // managed agent windows when no client is attached

// A short tab name from what the user asked: the first sentence or line,
// without greetings or filler, cut at a word boundary.
export function autoTitle(text) {
  let t = String(text || "").replace(/```[\s\S]*?```/g, " ").replace(/\s+/g, " ").trim();
  if (!t) return null;
  t = t.split(/(?<=[.!?])\s|\n/)[0] || t;
  t = t.replace(/^(hey|hi|hello|ok(ay)?|so|please|can you|could you|would you|i want you to|i need you to|let'?s)\b[,\s]*/i, "");
  t = t.replace(/^(please|can you|could you)\b[,\s]*/i, "").replace(/[.!?:;,\s]+$/, "");
  if (!t) return null;
  if (t.length > 48) { const cut = t.slice(0, 48).replace(/\s+\S*$/, ""); t = (cut.length >= 20 ? cut : t.slice(0, 47)) + "…"; }
  return t.charAt(0).toUpperCase() + t.slice(1);
}

export function createAgents(cfg, db, projects, events, { watcher, screenshots, providerEnv, previewDir } = {}) {
  db.raw.exec("CREATE TABLE IF NOT EXISTS session_scopes (owner TEXT PRIMARY KEY)");
  const scoped = owner => Boolean(db.raw.prepare("SELECT 1 FROM session_scopes WHERE owner=?").get(owner));
  const paused = new Set(); // session keys frozen with SIGSTOP
  const sessions = new Map(); // key → session
  const closing = new Map();
  const shellStarts = new Map();
  const observers = new Map();
  const structuredRunners = new Map(); // key → StructuredRunner
  const queues = new Map(); // key → [{ id, text, attachments, createdAt }]
  const files = new Map();    // transcript path → {key, offset, state, agent}
  const offsets = db.get("transcript-offsets", {});
  const managedRows = () => db.raw.prepare("SELECT * FROM managed_agents WHERE ended_at IS NULL").all();
  const metaGet = db.raw.prepare("SELECT * FROM session_meta WHERE session_key=?");
  const metaAll = () => new Map(db.raw.prepare("SELECT * FROM session_meta").all().map((r) => [r.session_key, r]));
  const metaUpsert = db.raw.prepare(`INSERT INTO session_meta(session_key,custom_title,archived,model,effort,runtime,updated_at) VALUES(?,?,?,?,?,?,?)
    ON CONFLICT(session_key) DO UPDATE SET custom_title=excluded.custom_title, archived=excluded.archived, model=excluded.model, effort=excluded.effort, runtime=excluded.runtime, updated_at=excluded.updated_at`);
  const claudeDir = expand(cfg.claudeProjectsDir), codexDir = expand(cfg.codexSessionsDir), geminiDir = expand(cfg.geminiDir || "~/.gemini");
  const antigravityRoot = agyRoot({ ...cfg, geminiDir: geminiDir });
  const scanAgyImages = createAgyImages(antigravityRoot, screenshots);
  let agyPolling = false, transcriptPolling = false, promptPolling = false;
  let procs = [];   // live agent processes
  let panes = [];
  let timer = null, procTimer = null, promptTimer = null, saving = 0;

  // ---------- transcript discovery ----------
  async function listTranscripts() {
    const out = [];
    const since = Date.now() - 2 * DAY;
    try {
      for (const d of await fsp.readdir(claudeDir)) {
        const dir = path.join(claudeDir, d);
        let names = [];
        try { names = await fsp.readdir(dir); } catch { continue; }
        for (const n of names) {
          if (!n.endsWith(".jsonl")) continue;
          const f = path.join(dir, n);
          const st = await fsp.stat(f).catch(() => null);
          if (st && st.mtimeMs > since) out.push({ file: f, agent: "claude", mtime: st.mtimeMs, size: st.size });
        }
      }
    } catch {}
    for (let i = 0; i < 3; i++) {
      const d = new Date(Date.now() - i * DAY);
      const dir = path.join(codexDir, String(d.getFullYear()), String(d.getMonth() + 1).padStart(2, "0"), String(d.getDate()).padStart(2, "0"));
      let names = [];
      try { names = await fsp.readdir(dir); } catch { continue; }
      for (const n of names) {
        if (!n.endsWith(".jsonl")) continue;
        const f = path.join(dir, n);
        const st = await fsp.stat(f).catch(() => null);
        if (st && st.mtimeMs > since) out.push({ file: f, agent: "codex", mtime: st.mtimeMs, size: st.size });
      }
    }
    // Gemini CLI: ~/.gemini/projects.json maps project roots to the short ids
    // naming ~/.gemini/tmp/<id>/chats.
    try {
      const reg = JSON.parse(await fsp.readFile(path.join(geminiDir, "projects.json"), "utf8")).projects || {};
      for (const [root, short] of Object.entries(reg)) {
        const dir = path.join(geminiDir, "tmp", String(short).replace(/[/\\]/g, ""), "chats");
        let names = [];
        try { names = await fsp.readdir(dir); } catch { continue; }
        for (const n of names) {
          if (!/^session-.*\.jsonl$/.test(n)) continue;
          const f = path.join(dir, n);
          const st = await fsp.stat(f).catch(() => null);
          if (st && st.mtimeMs > since) out.push({ file: f, agent: "gemini", mtime: st.mtimeMs, size: st.size, cwd: root });
        }
      }
    } catch {}
    return out;
  }

  function sessionFor(f, agent, state) {
    const id = state.sessionId || path.basename(f.file, ".jsonl");
    const key = `${agent}:${id}`;
    let s = sessions.get(key);
    if (!s) {
      s = { key, agent, sessionId: id, transcript: f.file, cwd: state.cwd || null, project: null, title: null, lastPrompt: null, lastMessage: null,
        lastActivity: f.mtime, startedAt: null, model: null, turn: "idle", counts: { edits: 0, commands: 0, images: 0, errors: 0 }, lastEvent: null, managed: null };
      sessions.set(key, s);
    }
    return s;
  }

  async function tail(f) {
    let rec = files.get(f.file);
    if (!rec) {
      // First sight in this process: re-read the recent tail so the session's
      // state (title, last prompt, turn) is rebuilt after a gateway restart.
      // Events already recorded are skipped by their unique dedupe keys, and
      // nothing from this catch-up read triggers notifications.
      const start = Math.max(0, f.size - 384 * 1024);
      rec = { offset: start, state: f.cwd ? { cwd: f.cwd } : {}, agent: f.agent, primed: false, aligned: start === 0 };
      files.set(f.file, rec);
      // Read the first line(s) for session metadata (cwd, id) when skipping ahead.
      if (start > 0) {
        const fh = await fsp.open(f.file, "r");
        try {
          const buf = Buffer.alloc(Math.min(64 * 1024, f.size));
          await fh.read(buf, 0, buf.length, 0);
          for (const line of buf.toString("utf8").split("\n").slice(0, 40)) {
            const parse = PARSERS[f.agent];
            if (line.startsWith("{")) parse(line, rec.state);
            if (rec.state.cwd && rec.state.sessionId) break;
          }
        } finally { await fh.close(); }
      }
    }
    if (f.size < rec.offset) rec.offset = 0;
    if (f.size === rec.offset) { const s = rec.key && sessions.get(rec.key); if (s) s.lastActivity = Math.max(s.lastActivity, f.mtime); return; }
    const fh = await fsp.open(f.file, "r");
    const chunks = [];
    let scanned = rec.offset;
    let length = 0;
    try {
      // A Claude tool result can contain several MB of inline image data.
      // Keep reading until a complete record is available so it cannot block
      // all later events in the transcript.
      do {
        const size = Math.min(f.size - scanned, 8 * 1024 * 1024);
        const buf = Buffer.allocUnsafe(size);
        const { bytesRead } = await fh.read(buf, 0, size, scanned);
        if (!bytesRead) break;
        const chunk = buf.subarray(0, bytesRead);
        scanned += bytesRead;
        length += bytesRead;
        if (length <= 64 * 1024 * 1024) chunks.push(chunk);
        if (chunk.includes(10)) {
          if (length > 64 * 1024 * 1024) {
            rec.offset = scanned - bytesRead + chunk.indexOf(10) + 1;
            rec.aligned = true;
            return;
          }
          break;
        }
      } while (scanned < f.size);
    } finally { await fh.close(); }
    const chunk = Buffer.concat(chunks);
    const lastNl = chunk.lastIndexOf(10);
    if (lastNl < 0) return;
    let lines = chunk.subarray(0, lastNl + 1).toString("utf8").split("\n");
    if (rec.offset > 0 && !rec.aligned) lines = lines.slice(1);
    rec.offset += lastNl + 1;
    rec.aligned = true;
    const parse = PARSERS[f.agent];
    const firstRead = !rec.primed;
    rec.primed = true;
    for (const line of lines) {
      if (!line.startsWith("{")) continue;
      const evs = parse(line, rec.state);
      const s = sessionFor(f, f.agent, rec.state);
      rec.key = s.key;
      if (structuredRunners.has(s.key)) continue; // driven directly by structured adapter
      absorb(s, rec.state, f);
      for (const ev of evs) record(s, ev, { quiet: firstRead });
    }
    offsets[f.file] = rec.offset;
    if (Date.now() - saving > 5000) { saving = Date.now(); db.set("transcript-offsets", offsets); }
  }

  function absorb(s, st, f) {
    s.cwd = st.cwd || s.cwd;
    if (s.cwd && !s.cwdProject) s.cwdProject = projects.forPath(s.cwd)?.id || null;
    s.project = s.cwdProject || s.project || null;
    s.title = st.title || s.title;
    s.lastPrompt = st.lastPrompt || s.lastPrompt;
    s.lastMessage = st.lastMessage || s.lastMessage;
    s.model = st.model || s.model;
    const wasWorking = s.turn === "working";
    s.turn = st.turn || s.turn;
    s.lastActivity = Math.max(s.lastActivity || 0, f.mtime);
    if (wasWorking && s.turn === "idle") flushQueue(s.key).catch(() => {});
  }

  // Where the agent is really working: the directory of the last file it
  // touched or the directory its last command ran in (a leading `cd` counts),
  // and the git repository around it. Sessions start in home and roam.
  function track(s, ev) {
    const d = ev.detail || {};
    let dir = null;
    if (typeof d.path === "string" && d.path.startsWith("/")) dir = path.dirname(d.path);
    else if (typeof d.command === "string" && /^agent\.(command|git|test)/.test(ev.kind)) {
      const base = d.cwd || s.workdir || s.cwd;
      const m = d.command.match(/^\s*cd\s+("([^"]+)"|'([^']+)'|([^\s;&|]+))/);
      const target = m ? (m[2] || m[3] || m[4]) : null;
      if (target) dir = path.resolve(base || cfg.home, target.replace(/^~(?=$|\/)/, cfg.home));
      else if (d.cwd) dir = d.cwd;
    } else if (typeof d.cwd === "string" && d.cwd.startsWith("/")) dir = d.cwd;
    if (!dir || dir === s.workdir) return;
    try { if (!fs.statSync(dir).isDirectory()) return; } catch { return; }
    s.workdir = dir;
    const repo = projects.repoFor(dir);
    s.repo = repo ? { id: repo.id, name: repo.name, path: repo.path, github: repo.github || null } : null;
  }

  // Two different sessions writing the same file within ten minutes is a
  // likely conflict: both sessions get an event naming the other one.
  const recentEdits = new Map();
  function noteEdit(s, file) {
    if (typeof file !== "string" || !file) return;
    const now = Date.now();
    const prev = recentEdits.get(file);
    recentEdits.set(file, { session: s.key, ts: now });
    if (recentEdits.size > 2000) for (const [k, v] of recentEdits) if (now - v.ts > 600_000) recentEdits.delete(k);
    if (!prev || prev.session === s.key || now - prev.ts > 600_000) return;
    const other = sessions.get(prev.session);
    if (!other) return;
    const name = path.basename(file);
    for (const [mine, theirs] of [[s, other], [other, s]]) {
      events.emit({
        kind: "file.conflict", project: mine.project, session: mine.key,
        title: `${name} was also edited by another session: ${theirs.title || agentName(theirs.agent)}`,
        detail: { path: file, otherSession: theirs.key, otherTitle: theirs.title || null, otherAgent: theirs.agent },
        dedupe: `conflict:${mine.key}:${file}:${Math.floor(now / 60_000)}`,
      });
    }
  }

  function record(s, ev, { quiet }) {
    if (["agent.read", "agent.edit"].includes(ev.kind) && typeof ev.detail?.path === "string" && ev.detail.path) {
      const base = ev.detail.cwd || s.cwd || cfg.home;
      const full = path.resolve(base, ev.detail.path.replace(/^~(?=$|\/)/, cfg.home));
      ev = { ...ev, detail: { ...ev.detail, path: full },
        follow: ev.follow ? { ...ev.follow, path: full } : ev.follow };
    }
    if (ev.kind === "agent.image") {
      const { candidate, ...detail } = ev.detail;
      const cwd = detail.cwd || s.workdir || s.cwd;
      const full = resolveImagePath(detail.path, cwd, cfg.home);
      if (candidate && (!full || !fs.existsSync(full))) return;
      ev = { ...ev, detail: { ...detail, ...(cwd ? { cwd } : {}), ...(full ? { path: full } : {}) },
        follow: full ? { view: "screenshot", path: full } : ev.follow };
    }
    // Resolve the project of the thing touched (edits outside the session cwd).
    const p = ev.detail?.path ? projects.forPath(ev.detail.path) : ev.detail?.cwd ? projects.forPath(ev.detail.cwd) : null;
    // Sessions started from ~ belong to the project they actually work in:
    // the one their edits and commands touch most.
    if (p && !s.cwdProject) {
      s.touched = s.touched || {};
      s.touched[p.id] = (s.touched[p.id] || 0) + (ev.kind === "agent.edit" ? 3 : 1);
      s.project = Object.entries(s.touched).sort((a, b) => b[1] - a[1])[0][0];
      s.projectInferred = true;
    }
    const project = p?.id || s.project;
    track(s, ev);
    if (ev.kind === "agent.edit") {
      s.counts.edits++;
      if (!quiet) noteEdit(s, ev.detail?.path);
      if (p && watcher) { watcher.attribute(p.id, path.relative(p.path, ev.detail.path), s.key); if (!quiet) watcher.activate(p.id).catch(() => {}); }
    }
    if (["agent.command", "agent.git", "agent.test"].includes(ev.kind)) s.counts.commands++;
    if (ev.kind === "agent.error" || ev.kind === "agent.command_failed") s.counts.errors++;
    if (ev.kind === "agent.image") s.counts.images++;
    s.lastEvent = { kind: ev.kind, title: ev.title, ts: ev.ts, follow: ev.follow || null };
    const long = ev.kind === "agent.done" && (ev.detail?.durationMs ?? 60_000) >= 30_000;
    const recorded = events.emit({
      kind: ev.kind, project, session: s.key, ts: ev.ts, title: ev.title,
      detail: { ...ev.detail, agent: s.agent, follow: ev.follow || null, sessionTitle: s.title },
      persist: ev.persist !== false, dedupe: `${s.key}:${ev.key}`,
      notify: !quiet && (ev.kind === "agent.error" || ev.kind === "agent.command_failed" && s.antigravity || long),
    });
    if (ev.kind === "agent.image" && recorded?.id) screenshots?.forEvent(recorded.id).catch(() => {});
  }

  async function pollAgy() {
    if (cfg.hosted || agyPolling) return;
    agyPolling = true;
    try {
      for (const row of agyConversations(antigravityRoot, Date.now() - 2 * DAY)) {
        const project = projects.forPath(row.cwd);
        if (!project) continue;
        const key = `gemini:${row.id}`;
        if (structuredRunners.has(key)) continue;
        let s = sessions.get(key);
        const first = !s?.antigravity;
        if (!s) {
          s = { key, agent: "gemini", sessionId: row.id, cwd: row.cwd, project: project.id,
            counts: { edits: 0, commands: 0, images: 0, errors: 0 }, activityLines: [] };
          sessions.set(key, s);
        }
        s.antigravity = true;
        s.activityLines ||= [];
        s.title = row.title || s.title;
        s.lastActivity = row.activity;
        s.turn = row.running ? "working" : "idle";
        if (!first && s.agyRunning && !row.running) record(s, {
          kind: row.failed ? "agent.error" : "agent.done", key: `agy:turn:${row.activity}`,
          title: row.failed ? "Antigravity reported an error" : "Antigravity finished the turn",
          ts: row.activity, detail: {}
        }, { quiet: false });
        s.agyRunning = row.running;
        for (const step of agySteps(antigravityRoot, row.id, s.agyStep ?? -1)) {
          s.agyStep = step.index;
          const ts = row.activity;
          const label = step.description || step.tool.replaceAll("_", " ");
          const rel = typeof step.file === "string" ? path.resolve(row.cwd, step.file) : null;
          const safeFile = rel && projects.forPath(rel)?.id === project.id && !projects.isSecret(rel) ? rel : null;
          const edit = safeFile && /^(?:write_file|replace_file_content|multi_replace_file_content|edit_file|apply_patch|delete_file)$/.test(step.tool);
          const detail = step.command ? { command: step.command, cwd: row.cwd, output: step.output, description: label, ok: !step.failed }
            : { tool: step.tool, ...(safeFile ? { path: safeFile } : {}) };
          if (edit) {
            watcher?.attribute(project.id, path.relative(project.path, safeFile), key);
            if (!first) watcher?.refresh?.(project.id, safeFile).catch(() => {});
          }
          const kind = step.command ? (step.failed ? "agent.command_failed" : "agent.command_done") : edit ? "agent.edit" : "agent.tool";
          record(s, { kind, key: `agy:${step.index}`, ts, title: step.command ? label === "run command" ? step.command : label : safeFile ? `${label} ${path.basename(safeFile)}` : label,
            detail, follow: step.command ? { view: "terminal" } : edit ? { view: "editor", path: safeFile } : null }, { quiet: first });
          if (step.command) {
            s.activityLines.push(`$ ${step.command}${step.output ? "\n" + step.output : ""}`);
            if (s.activityLines.length > 40) s.activityLines.shift();
          }
        }
        if (row.running || Date.now() - row.activity < 45 * 60_000) {
          await scanAgyImages(s).catch(() => {});
        }
      }
    } finally { agyPolling = false; }
  }

  async function pollTranscripts() {
    if (transcriptPolling) return;
    transcriptPolling = true;
    try {
      await pollAgy();
      const list = await listTranscripts();
      for (const f of list) await tail(f).catch((e) => console.error("tail", f.file, e.message));
    } catch (e) { console.error("transcripts", e); }
    finally { transcriptPolling = false; }
  }

  // ---------- processes + tmux ----------
  async function pollProcesses() {
    const table = new Map();
    for (const p of await processTable()) table.set(p.pid, p);
    const which = (args) => {
      const t = args.split(/\s+/);
      const first = path.basename(t[0] || "");
      if (/^(claude|codex|gemini)$/.test(first)) return first;
      if (!cfg.hosted && /^(agy|antigravity)$/.test(first)) return "gemini";
      if (/^(node|bun|bash|sh)$/.test(first) && t[1] && /\/(claude|codex|gemini)(\.js)?$|^(claude|codex|gemini)$|gemini-cli\/(bundle|dist)\/(gemini|index)\.js$/.test(t[1])) return t[1].match(/(claude|codex|gemini)/)[1];
      if (/\/codex\/codex$|codex-linux|codex-x86_64/.test(t[0])) return "codex";
      return null;
    };
    const agents = [];
    for (const p of table.values()) {
      const kind = which(p.args);
      if (!kind) continue;
      if (/\b(app-server|mcp-server|exec-server|mcp serve)\b/.test(p.args)) continue;
      const parent = table.get(p.ppid);
      if (parent && which(parent.args) === kind) continue; // native binary under its launcher
      const cwd = await cwdOf(p.pid);
      const ancestors = [];
      for (let a = table.get(p.ppid), n = 0; a && n < 15; a = table.get(a.ppid), n++) ancestors.push(a.pid);
      const agy = kind === "gemini" && /^(agy|antigravity)$/.test(path.basename(p.args.split(/\s+/)[0]));
      if (agy && /^(?:(?:\S+\/)?(?:agy|antigravity))\s+(?:models?|agents?|remote-control|update|help|mcp|plugins?)\b/.test(p.args)) continue;
      const explicit = p.args.match(/--conversation[ =]([0-9a-f-]{36})/) || p.args.match(/--(?:resume|session-id)[ =]([0-9a-f-]{36})/) || p.args.match(/\bresume\s+([0-9a-f-]{36})/);
      agents.push({ pid: p.pid, agent: kind, args: p.args, cwd, started: p.started, ancestors, sessionId: explicit?.[1] || (agy ? agyWorkspaceConversation(antigravityRoot, cwd) : null),
        agy, model: agy ? agyModel(antigravityRoot, p.pid, p.args) : null,
        print: / (-p|--print|exec)( |$)/.test(p.args) });
    }
    procs = agents;
    panes = await tmux.listPanes();
    await reconcileManaged().catch((e) => console.error("reconcile", e.message));
    link();
  }

  function link() {
    for (const s of sessions.values()) {
      if (structuredRunners.has(s.key)) { s.pid = structuredRunners.get(s.key).pid || s.pid; continue; }
      s.pid = null; s.tmux = null;
    }
    const claimed = new Set(structuredRunners.keys());
    const ordered = [...procs].sort((a, b) => (b.sessionId ? 1 : 0) - (a.sessionId ? 1 : 0));
    for (const p of ordered) {
      let s = p.sessionId ? sessions.get(`${p.agent}:${p.sessionId}`) : null;
      if (!s && !p.agy) {
        // Most recently active unclaimed transcript of this agent in the same cwd.
        s = [...sessions.values()].filter((x) => x.agent === p.agent && x.cwd === p.cwd && !claimed.has(x.key) && x.lastActivity >= p.started - 60_000)
          .sort((a, b) => b.lastActivity - a.lastActivity)[0] || null;
      }
      const pane = panes.find((x) => x.pid === p.pid || p.ancestors.includes(x.pid));
      if (!s) {
        // A live agent that hasn't written a transcript yet (just launched).
        const key = `${p.agent}:pid-${p.pid}`;
        s = sessions.get(key) || { key, agent: p.agent, sessionId: null, transcript: null, cwd: p.cwd, project: projects.forPath(p.cwd)?.id || null, title: null,
          lastActivity: p.started, startedAt: p.started, counts: { edits: 0, commands: 0, images: 0, errors: 0 }, turn: "idle", pending: true };
        sessions.set(key, s);
      }
      if (claimed.has(s.key)) continue;
      if (p.agy) { s.antigravity = true; s.model = p.model || s.model; }
      if (p.agy && s.project) watcher?.activate(s.project).catch(() => {});
      claimed.add(s.key);
      s.pid = p.pid; s.mode = p.print ? "headless" : "interactive"; s.startedAt = s.startedAt || p.started;
      if (pane) s.tmux = { session: pane.session, pane: pane.id, target: pane.id };
    }
    // Drop placeholder records once their process is gone.
    for (const [k, s] of sessions) if (s.pending && !s.pid) sessions.delete(k);
    for (const row of managedRows()) {
      if (row.tmux.startsWith("structured:")) continue;
      const s = [...sessions.values()].find((x) => x.tmux?.session === row.tmux) || (row.session_id && sessions.get(`${row.agent}:${row.session_id}`));
      if (s) { s.managed = { id: row.id, tmux: row.tmux }; s.tmux = s.tmux || { session: row.tmux, target: row.tmux }; if (!row.session_id && s.sessionId) db.raw.prepare("UPDATE managed_agents SET session_id=? WHERE id=?").run(s.sessionId, row.id); }
    }
  }

  // ---------- approvals ----------
  const prompts = new Map(); // session key → prompt
  async function pollPrompts() {
    if (promptPolling) return;
    promptPolling = true;
    try {
      for (const s of sessions.values()) {
        if (structuredRunners.has(s.key)) continue; // structured runners deliver approvals directly
        if (!s.tmux) { prompts.delete(s.key); continue; }
        const screen = await tmux.capture(s.tmux.target, { lines: s.antigravity ? 1 : 70 });
        const p = s.antigravity ? parseAgyPrompt(screen) : parsePrompt(screen);
        const prev = prompts.get(s.key);
        if (p) {
          prompts.set(s.key, { ...p, seenAt: prev?.signature === p.signature ? prev.seenAt : Date.now() });
          if (prev?.signature !== p.signature) {
            events.emit({ kind: "agent.approval", project: s.project, session: s.key, title: `${agentName(s.agent)} needs approval: ${p.question}`,
              detail: { ...p, agent: s.agent, follow: { view: "approval" }, sessionTitle: s.title }, notify: true, dedupe: `${s.key}:prompt:${p.signature}:${Math.floor(Date.now() / 600_000)}` });
            s.lastEvent = { kind: "agent.approval", title: p.question, ts: Date.now(), follow: { view: "approval" } };
          }
        } else if (prev) {
          prompts.delete(s.key);
          events.emit({ kind: "agent.approval_cleared", project: s.project, session: s.key, title: "Approval prompt closed", detail: { signature: prev.signature }, persist: false });
        }
      }
    } finally { promptPolling = false; }
  }


  function statusOf(s) {
    const p = prompts.get(s.key);
    if (p) return { status: "approval", text: p.question };
    const recent = Date.now() - (s.lastActivity || 0) < 10 * 60_000;
    if (s.pid && paused.has(s.key)) return { status: "paused", text: "Paused — resume to continue" };
    if (s.pid) {
      if (s.antigravity && s.turn === "working") return { status: "working", text: s.lastEvent?.title || "Working in Antigravity" };
      if (s.turn === "working" && recent) return { status: "working", text: s.lastEvent?.title || "Working" };
      return { status: "idle", text: "Waiting for instructions" };
    }
    if (s.managed && s.tmux) return { status: "exited", text: "Agent exited; tmux session kept" };
    if (s.lastEvent?.kind === "agent.error") return { status: "failed", text: s.lastEvent.title };
    if (s.turn === "working" && Date.now() - (s.lastActivity || 0) < 90_000) return { status: "working", text: "Active (no local process; remote or headless)" };
    return { status: "ended", text: "Not running" };
  }

  function view(s, metaMap = null) {
    const st = statusOf(s);
    const m = metaMap ? metaMap.get(s.key) : metaGet.get(s.key);
    const hasStructured = structuredRunners.has(s.key);
    const runtime = hasStructured ? "structured" : s.tmux ? "tmux" : (m?.runtime || "external");
    const queued = (queues.get(s.key) || []).map((q) => ({ id: q.id, text: q.text, createdAt: q.createdAt, attachmentCount: q.attachments?.length || 0 }));
    return {
      id: s.key, agent: s.agent, agentName: agentName(s.agent), sessionId: s.sessionId, project: s.project, projectInferred: Boolean(s.projectInferred && !s.cwdProject), cwd: s.cwd,
      title: m?.custom_title || s.title || (s.cwd ? path.basename(s.cwd) : "Session"),
      customTitle: m?.custom_title || null,
      archived: Boolean(m?.archived),
      lastPrompt: s.lastPrompt?.slice(0, 20000) || null, lastMessage: s.lastMessage?.slice(0, 20000) || null, status: st.status, statusText: st.text,
      lastActivity: s.lastActivity, startedAt: s.startedAt || null, model: s.model || m?.model || null, effort: s.effort || m?.effort || null,
      pid: s.pid || null, mode: s.mode || null, runtime,
      tmux: s.tmux ? { session: s.tmux.session, target: s.tmux.target } : null, managed: s.managed || null, controllable: Boolean(s.tmux || hasStructured),
      activityOnly: Boolean(s.antigravity && !s.tmux && !hasStructured),
      workdir: s.workdir || s.cwd || null, repo: s.repo || null,
      approval: prompts.get(s.key) || null, counts: s.counts, lastEvent: s.lastEvent || null,
      queued,
    };
  }

  function list({ includeEnded = true, includeArchived = true } = {}) {
    const metaMap = metaAll();
    return [...sessions.values()].map((s) => view(s, metaMap))
      .filter((v) => (includeEnded || v.status !== "ended") && (includeArchived || !v.archived))
      .sort((a, b) => (a.archived ? 1 : 0) - (b.archived ? 1 : 0) || rank(a) - rank(b) || b.lastActivity - a.lastActivity);
  }
  const rank = (v) => ({ approval: 0, working: 1, paused: 2, idle: 2, exited: 3, failed: 4, ended: 5 })[v.status] ?? 6;

  function get(id) {
    const s = sessions.get(id);
    if (!s) throw Object.assign(new Error("Unknown agent session"), { status: 404 });
    return s;
  }

  // ---------- session metadata & follow-up queue ----------
  async function updateMeta(id, { title, archived, model, effort } = {}) {
    const s = get(id);
    const cur = metaGet.get(s.key) || { custom_title: null, archived: 0, model: s.model || null, effort: s.effort || null, runtime: structuredRunners.has(s.key) ? "structured" : s.tmux ? "tmux" : "external" };
    const nextTitle = title !== undefined ? (String(title).trim().slice(0, 200) || null) : cur.custom_title;
    const nextArchived = archived !== undefined ? (archived ? 1 : 0) : cur.archived;
    const nextModel = model !== undefined ? (model ? String(model).trim() : null) : cur.model;
    const nextEffort = effort !== undefined ? (effort ? String(effort).trim() : null) : cur.effort;
    metaUpsert.run(s.key, nextTitle, nextArchived, nextModel, nextEffort, cur.runtime, Date.now());
    if (nextModel) s.model = nextModel;
    if (nextEffort) s.effort = nextEffort;
    const runner = structuredRunners.get(s.key);
    if (runner && (model !== undefined || effort !== undefined)) {
      await runner.setModel(nextModel, nextEffort).catch(() => {});
    }
    events.emit({ kind: "agent.updated", project: s.project, session: s.key, title: `Updated ${nextTitle || s.title || "session"}`, detail: { title: nextTitle, archived: Boolean(nextArchived), model: nextModel, effort: nextEffort }, persist: false });
    return view(s);
  }

  async function queueMessage(id, text, attachments = []) {
    const s = get(id);
    if (!s.tmux && !structuredRunners.has(s.key)) throw Object.assign(new Error("This session is read-only."), { status: 409 });
    const item = { id: crypto.randomUUID().slice(0, 8), text: String(text || ""), attachments: Array.isArray(attachments) ? attachments : [], createdAt: Date.now() };
    const q = queues.get(s.key) || [];
    q.push(item);
    queues.set(s.key, q);
    events.emit({ kind: "agent.queue_changed", project: s.project, session: s.key, title: "Queued follow-up", detail: { count: q.length }, persist: false });
    const st = statusOf(s).status;
    if (st === "idle" && !prompts.get(s.key)) await flushQueue(s.key);
    return { ok: true, queued: (queues.get(s.key) || []).map((x) => ({ id: x.id, text: x.text, createdAt: x.createdAt, attachmentCount: x.attachments.length })) };
  }

  function removeQueued(id, queueId) {
    const s = get(id);
    const q = (queues.get(s.key) || []).filter((x) => x.id !== queueId);
    if (q.length) queues.set(s.key, q); else queues.delete(s.key);
    events.emit({ kind: "agent.queue_changed", project: s.project, session: s.key, title: "Updated queue", detail: { count: q.length }, persist: false });
    return { ok: true, queued: q.map((x) => ({ id: x.id, text: x.text, createdAt: x.createdAt, attachmentCount: x.attachments.length })) };
  }

  async function flushQueue(key) {
    const q = queues.get(key);
    if (!q?.length || prompts.get(key)) return;
    const next = q.shift();
    if (!q.length) queues.delete(key);
    try {
      await send(key, next.text, { attachments: next.attachments });
    } catch (e) {
      q.unshift(next);
      queues.set(key, q);
      throw e;
    }
  }

  // ---------- control ----------
  async function launch({ agent, project = null, cwd = null, prompt = "", mode = "default", resume = null, allowDuplicate = false, model = null, effort = null, runtime = "tmux", attachments = [] }) {
    if (!AGENTS.includes(agent)) throw Object.assign(new Error("agent must be claude, codex or gemini"), { status: 400 });
    if (cfg.hosted) {
      if (agent !== "codex") throw Object.assign(new Error("This workspace uses your own ChatGPT subscription."), { status: 403 });
      const login = await run(cfg.codexBinary, ["login", "status"], { timeout: 15000 });
      if (login.code !== 0 || !/Logged in using ChatGPT/i.test(login.stdout + login.stderr))
        throw Object.assign(new Error("Sign in to your own ChatGPT account in Machines & AI before starting. No other account or API key will be used."), { status: 409 });
    }
    // No project needed: a session starts in home (or the given directory)
    // and goes wherever the account can. A project only sets the start dir.
    const p = project ? projects.get(project) : projects.home;
    const startDir = cwd ? projects.resolveInside("root", String(cwd)).full : p.path;
    if (cwd && !fs.statSync(startDir).isDirectory()) throw Object.assign(new Error("cwd must be a directory"), { status: 400 });
    const startProject = cwd ? (projects.forPath(startDir) || null) : (p.virtual ? null : p);
    const placeName = startProject?.name || (startDir === projects.home.path ? "home" : path.basename(startDir) || "/");
    const live = list({ includeEnded: false }).filter((v) => v.managed && v.status !== "exited");
    if (live.length >= cfg.maxManagedAgents) throw Object.assign(new Error(`Already running ${live.length} agents from Musa Control (limit ${cfg.maxManagedAgents}). Stop one first.`), { status: 429 });
    const dup = startProject && list({ includeEnded: false }).find((v) => v.project === startProject.id && v.agent === agent && ["working", "approval", "idle"].includes(v.status) && v.pid);
    if (dup && !allowDuplicate && !resume) throw Object.assign(new Error(`${agentName(agent)} is already running in ${startProject?.name}. Open it, or confirm a second session.`), { status: 409, body: { duplicate: dup.id } });
    if (resume && list().some((v) => v.sessionId === resume && v.pid)) throw Object.assign(new Error("That session is already open in a running process."), { status: 409 });
    const agy = agent === "gemini" ? resolveBinary(cfg.antigravityBinary || "agy") : null;
    if (agy && !agy.includes("/")) throw Object.assign(new Error("Install Antigravity CLI (agy) on this machine first."), { status: 409 });
    if (agy && mode === "unattended") throw Object.assign(new Error("Choose an interactive Antigravity permission mode."), { status: 400 });
    if (agy && resume && !list().some((v) => v.agent === "gemini" && v.cwd === startDir && v.sessionId === resume))
      throw Object.assign(new Error("That Antigravity conversation does not belong to this project."), { status: 409 });
    const conflict = agy && list({ includeEnded: false }).find((v) => v.cwd === startDir && v.pid && v.agent === "gemini");
    if (conflict && mode !== "plan" && mode !== "read-only")
      throw Object.assign(new Error("An agent is already using this workspace. Open that session or start in a separate checkout."), { status: 409, body: { duplicate: conflict.id } });
    const id = crypto.randomUUID();
    const withScope = await scopesAvailable();
    if (withScope) db.raw.prepare("INSERT INTO session_scopes(owner) VALUES(?)").run(id);
    const pdir = previewDir ? previewDir(startProject?.id || "home") : null;
    if (pdir) fs.mkdirSync(pdir, { recursive: true });
    const binPath = { claude: cfg.claudeBinary, codex: cfg.codexBinary, gemini: agy }[agent];
    const binDir = path.dirname(binPath);
    const baseEnv = {
      PATH: [binDir, BIN_DIR, process.env.PATH].filter(Boolean).join(":"),
      // Inherited by every child, including ones that daemonize and leave the
      // process tree; end() sweeps for it so closing a tab leaves no orphans.
      [SESSION_MARKER]: id,
      ...(pdir ? { MUSA_PREVIEW_DIR: pdir } : {}),
      ...(providerEnv && !agy ? providerEnv(agent) : {}),
    };

    // ---------- Structured programmatic runtime ----------
    if (runtime === "structured") {
      const sessionObj = {
        key: `${agent}:${resume || id}`, agent, sessionId: resume || id, transcript: null,
        cwd: startDir, workdir: startDir, repo: projects.repoFor(startDir), cwdProject: startProject?.id || null, project: startProject?.id || null,
        title: autoTitle(prompt) || "New session", untitled: !prompt,
        lastPrompt: prompt || null, lastMessage: null, lastActivity: Date.now(), startedAt: Date.now(),
        model: model || null, effort: effort || null, turn: prompt ? "working" : "idle",
        counts: { edits: 0, commands: 0, images: 0, errors: 0 }, lastEvent: null,
        managed: { id, tmux: null, structured: true }, mode: "structured", pid: null, tmux: null,
      };
      const runner = createStructuredRunner({
        agent, id, prefix: withScope ? scopePrefix(id, "agent") : [], sessionId: resume || id, cwd: startDir, project: startProject?.id || null, binary: binPath,
        mode, model, effort, resume, env: baseEnv,
        onEvent: (ev) => {
          sessionObj.lastActivity = Date.now();
          record(sessionObj, { ...ev, ts: ev.ts || Date.now() }, { quiet: false });
          if (ev.kind === "agent.done") flushQueue(sessionObj.key).catch(() => {});
        },
        onApproval: (appr) => {
          if (appr) prompts.set(sessionObj.key, appr);
          else prompts.delete(sessionObj.key);
        },
        onState: (patch) => {
          if (patch.turn) sessionObj.turn = patch.turn;
          if (patch.model) sessionObj.model = patch.model;
          if (patch.effort) sessionObj.effort = patch.effort;
          if (patch.lastPrompt) sessionObj.lastPrompt = patch.lastPrompt;
          if (patch.lastMessage) sessionObj.lastMessage = patch.lastMessage;
          sessionObj.lastActivity = Date.now();
        },
        onExit: () => {
          structuredRunners.delete(sessionObj.key);
          prompts.delete(sessionObj.key);
          sessionObj.pid = null;
          sessionObj.turn = "idle";
          sessionObj.managed = null;
          try { db.raw.prepare("UPDATE managed_agents SET ended_at=? WHERE id=?").run(Date.now(), id); } catch {}
        },
      });
      let started;
      try { started = await runner.start(); }
      catch (error) {
        try { await runner.stop(); } catch {}
        if (withScope && await stopScopes(id)) db.raw.prepare("DELETE FROM session_scopes WHERE owner=?").run(id);
        await terminateTree(null, id);
        throw error;
      }
      sessionObj.pid = started.pid;
      sessionObj.sessionId = started.sessionId;
      sessionObj.key = started.key;
      sessions.set(sessionObj.key, sessionObj);
      structuredRunners.set(sessionObj.key, runner);
      metaUpsert.run(sessionObj.key, null, 0, model || null, effort || null, "structured", Date.now());
      db.raw.prepare("INSERT INTO managed_agents(id,agent,project,cwd,tmux,session_id,created_at,title) VALUES(?,?,?,?,?,?,?,?)")
        .run(id, agent, startProject?.id || "home", startDir, `structured:${id}`, sessionObj.sessionId, Date.now(), prompt.slice(0, 200) || null);
      events.emit({ kind: "agent.started", project: startProject?.id || null, session: sessionObj.key, title: `Started ${agentName(agent)} in ${placeName}${resume ? " (resumed)" : ""}`, detail: { runtime: "structured", prompt: prompt.slice(0, 2000), mode, model, effort } });
      // Route the first turn using the provider-assigned session ID, including
      // image attachments and tool output emitted before the initial RPC returns.
      if (prompt || attachments?.length) {
        const firstTurn = runner.send(prompt, attachments);
        if (agent === "gemini") {
          firstTurn.catch((err) => record(sessionObj, { kind: "agent.error", key: `launch-error:${id}`, title: err.message, detail: {} }, { quiet: false }));
        } else await firstTurn.catch((err) => record(sessionObj, {
          kind: "agent.error", key: `launch-error:${id}`, title: err.message, detail: {},
        }, { quiet: false }));
      }
      if (startProject) watcher?.activate(startProject.id).catch(() => {});
      return { id, tmux: null, sessionKey: sessionObj.key, runtime: "structured" };
    }

    // ---------- Interactive tmux TUI fallback runtime ----------
    const name = `mc-${agent}-${String(startProject?.id || "home").replace(/[^a-z0-9-]/gi, "-").slice(0, 24)}-${id.slice(0, 4)}`;
    let cmd;
    if (agent === "claude") {
      const args = [cfg.claudeBinary];
      if (resume) args.push("--resume", resume); else args.push("--session-id", id);
      if (mode === "unattended") args.push("--dangerously-skip-permissions");
      else if (["acceptEdits", "plan", "default"].includes(mode)) args.push("--permission-mode", mode);
      if (model) args.push("--model", model);
      if (effort) args.push("--effort", effort);
      if (prompt && !resume) args.push("--", prompt);
      cmd = args.map((a, i) => (i === 0 ? a : shq(a))).join(" ");
    } else if (agent === "gemini") {
      cmd = [agy, ...agyArgs({ resume, mode, model, prompt })].map(shq).join(" ");
    } else {
      const args = [cfg.codexBinary];
      if (resume) args.push("resume", resume);
      if (mode === "unattended") args.push("--dangerously-bypass-approvals-and-sandbox");
      else args.push("-a", "on-request", "-s", mode === "read-only" ? "read-only" : "workspace-write");
      if (model) args.push("-m", model);
      if (effort) args.push("-c", `model_reasoning_effort="${effort}"`);
      if (prompt && !resume) args.push(prompt);
      cmd = args.map((a, i) => (i === 0 ? a : shq(a))).join(" ");
    }
    if (withScope) cmd = scopePrefix(id, "agent").map(shq).join(" ") + " " + cmd;
    const env = { PATH: baseEnv.PATH };
    const keyEnv = providerEnv && !agy ? providerEnv(agent) : {};
    let pre = "";
    if (Object.keys(keyEnv).length) {
      const dir = path.join(cfg.dataDir, "run");
      fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
      const f = path.join(dir, `${id}.env`);
      fs.writeFileSync(f, Object.entries(keyEnv).map(([k, v]) => `${k}=${shq(v)}`).join("\n") + "\n", { mode: 0o600 });
      pre = `set -a; . ${shq(f)}; set +a; rm -f ${shq(f)}; `;
    }
    const previewEnv = `export ${SESSION_MARKER}=${shq(id)}; ` + (pdir ? `export MUSA_PREVIEW_DIR=${shq(pdir)}; ` : "");
    await tmux.newSession(name, startDir, `bash -lc ${shq(`${pre}${previewEnv}export PATH=${shq(env.PATH)}:"$PATH"; exec ${cmd}`)}`, { width: SIZE.w, height: SIZE.h });
    db.raw.prepare("INSERT INTO managed_agents(id,agent,project,cwd,tmux,session_id,created_at,title) VALUES(?,?,?,?,?,?,?,?)")
      .run(id, agent, startProject?.id || "home", startDir, name, agent === "claude" ? (resume || id) : resume, Date.now(), prompt.slice(0, 200) || null);
    const failure = await startupFailure(name);
    if (failure) {
      db.raw.prepare("UPDATE managed_agents SET ended_at=? WHERE id=?").run(Date.now(), id);
      await tmux.kill(name);
      events.emit({ kind: "agent.error", project: startProject?.id || null, session: null, title: `${agentName(agent)} didn't start in ${placeName}`, detail: { output: failure.output, exitCode: failure.status, tmux: name }, notify: false });
      throw Object.assign(new Error(`${agentName(agent)} exited straight away${failure.status != null ? ` (exit ${failure.status})` : ""}: ${failure.output.split("\n").filter(Boolean).slice(-3).join(" · ") || "no output"}`), { status: 502, body: { output: failure.output } });
    }
    const known = resume || agent === "claude" ? `${agent}:${resume || id}` : null;
    events.emit({ kind: "agent.started", project: startProject?.id || null, session: known, title: `Started ${agentName(agent)} in ${placeName}${resume ? " (resumed)" : ""}`, detail: { tmux: name, prompt: prompt.slice(0, 2000), mode, model, effort } });
    if (startProject) watcher?.activate(startProject.id).catch(() => {});
    setTimeout(() => pollProcesses().catch(() => {}), 1500);
    return { id, tmux: name, sessionKey: known, runtime: "tmux" };
  }

  async function send(id, text, { attachments = [] } = {}) {
    const s = get(id);
    if (s.untitled && String(text || "").trim()) {
      s.untitled = false;
      s.title = autoTitle(text) || s.title;
      events.emit({ kind: "agent.updated", project: s.project, session: s.key, title: `Named ${s.title}`, detail: { title: s.title, auto: true }, persist: false });
    }
    const runner = structuredRunners.get(s.key);
    if (runner) {
      if (prompts.get(s.key)) throw Object.assign(new Error("The agent is waiting for an approval answer first."), { status: 409 });
      return runner.send(text, attachments);
    }
    if (!s.tmux) throw Object.assign(new Error("This session isn't running in tmux, so Musa Control can only watch it."), { status: 409 });
    if (paused.has(s.key)) await resumeAgent(id); // a new instruction un-pauses
    if (prompts.get(id)) throw Object.assign(new Error("The agent is waiting for an approval answer first."), { status: 409 });
    const extra = [];
    for (const att of attachments || []) {
      if (!att?.path) continue;
      extra.push(`Attached file: ${att.path}`);
      if (localImagePath(att.path)) record(s, { kind: "agent.image", key: `attachment:${crypto.randomUUID()}`,
        ts: Date.now(), title: path.basename(att.path), detail: { path: att.path, source: "user" } }, { quiet: true });
    }
    const body = [String(text || "").trim(), ...extra].filter(Boolean).join("\n\n");
    await tmux.sendText(s.tmux.target, body);
    events.emit({ kind: "agent.instruction", project: s.project, session: s.key, title: `You: ${String(body).slice(0, 160)}`, detail: { text: String(body).slice(0, 20000), attachments: (attachments || []).map((a) => a.path).filter(Boolean) } });
    return { ok: true };
  }

  async function answer(id, { signature, option, via = null }) {
    const s = get(id);
    const runner = structuredRunners.get(s.key);
    if (runner) return runner.answer(signature, option);
    if (!s.tmux) throw Object.assign(new Error("Not controllable"), { status: 409 });
    const screen = await tmux.capture(s.tmux.target, { lines: s.antigravity ? 1 : 70 });
    const p = s.antigravity ? parseAgyPrompt(screen) : parsePrompt(screen);
    if (!p || p.signature !== signature) throw Object.assign(new Error("That prompt is no longer on screen. Refresh and check again."), { status: 409 });
    await tmux.sendKeys(s.tmux.target, keysFor(p, Number(option)));
    prompts.delete(id);
    const label = p.options[Number(option)]?.label;
    events.emit({ kind: "agent.approval_answered", project: s.project, session: s.key, title: `Answered "${label}" to: ${p.question}${via ? ` (from ${via})` : ""}`, detail: { question: p.question, option: label, context: p.context.slice(0, 2000), signature: p.signature, via } });
    setTimeout(() => pollPrompts().catch(() => {}), 700);
    return { ok: true, answered: label };
  }

  async function startupFailure(name, ms = Number(cfg.launchCheckMs ?? 2500)) {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      await new Promise((r) => setTimeout(r, 250));
      const info = await tmux.sessionInfo(name);
      if (!info) return { status: null, output: "The tmux session closed immediately." };
      if (info.dead) {
        const out = (await tmux.capture(name, { lines: 60 })) || "";
        return { status: info.status, output: out.split("\n").map((l) => l.trimEnd()).filter((l) => l && !/^Pane is dead/.test(l)).slice(-15).join("\n") };
      }
    }
    return null;
  }

  // Managed rows whose tmux session no longer exists are finished: without
  // this they count against the agent limit forever.
  async function reconcileManaged() {
    const names = new Set((await tmux.listSessions()).map((s) => s.name));
    for (const row of managedRows()) {
      if (String(row.tmux || "").startsWith("structured:")) continue;
      if (Date.now() - row.created_at < 10_000 || names.has(row.tmux)) continue;
      db.raw.prepare("UPDATE managed_agents SET ended_at=? WHERE id=?").run(Date.now(), row.id);
    }
    for (const row of managedRows()) {
      if (!names.has(row.tmux)) continue;
      const info = await tmux.sessionInfo(row.tmux).catch(() => null);
      if (info && info.attached === 0 && (info.width < SIZE.w - 20 || info.height < SIZE.h - 15)) await tmux.restoreSize(row.tmux, SIZE.w, SIZE.h).catch(() => {});
    }
  }

  async function interrupt(id) {
    const s = get(id);
    const runner = structuredRunners.get(s.key);
    if (runner) return runner.interrupt();
    if (!s.tmux) throw Object.assign(new Error("Not controllable"), { status: 409 });
    if (paused.has(s.key)) await resumeAgent(id);
    await tmux.sendKeys(s.tmux.target, ["Escape"]);
    events.emit({ kind: "agent.stopped", project: s.project, session: s.key, title: "Interrupted from Musa Control", detail: {} });
    return { ok: true };
  }

  // Pause freezes the agent and everything it started (SIGSTOP); nothing is
  // lost and resume continues exactly where it was. Model requests in flight
  // may time out while paused; the CLIs retry them.
  // Processes of this user whose environment carries the session marker:
  // catches `nohup server &` / setsid children that reparented to init.
  async function markedProcesses(marker) {
    if (process.platform !== "linux") return [];
    const needle = Buffer.from(`\0${SESSION_MARKER}=${marker}\0`);
    const uid = process.getuid?.();
    const out = [];
    let entries = [];
    entries = await fsp.readdir("/proc");
    for (const e of entries) {
      if (!/^\d+$/.test(e)) continue;
      const pid = +e;
      if (pid <= 1 || pid === process.pid) continue;
      try {
        if (uid != null && (await fsp.stat(`/proc/${e}`)).uid !== uid) continue;
        const env = await fsp.readFile(`/proc/${e}/environ`);
        if (Buffer.concat([Buffer.from([0]), env]).includes(needle)) out.push(pid);
      } catch {}
    }
    return out;
  }
  async function processTree(pid) {
    const r = await run("ps", ["-eo", "pid=,ppid="]);
    const kids = new Map();
    for (const line of r.stdout.split("\n")) {
      const m = line.trim().match(/^(\d+)\s+(\d+)$/);
      if (m) { if (!kids.has(+m[2])) kids.set(+m[2], []); kids.get(+m[2]).push(+m[1]); }
    }
    const out = [], stack = [pid];
    while (stack.length && out.length < 500) { const p = stack.pop(); out.push(p); stack.push(...(kids.get(p) || [])); }
    return out;
  }
  async function pause(id) {
    const s = get(id);
    if (!s.pid || (!s.tmux && !structuredRunners.has(s.key))) throw Object.assign(new Error("Only a running session can be paused."), { status: 409 });
    for (const pid of await processTree(s.pid)) { try { process.kill(pid, "SIGSTOP"); } catch {} }
    paused.add(s.key);
    events.emit({ kind: "agent.paused", project: s.project, session: s.key, title: "Paused from Musa Control", detail: {} });
    return { ok: true, status: "paused" };
  }
  async function resumeAgent(id) {
    const s = get(id);
    if (s.pid) for (const pid of (await processTree(s.pid)).reverse()) { try { process.kill(pid, "SIGCONT"); } catch {} }
    const was = paused.delete(s.key);
    if (was) events.emit({ kind: "agent.resumed", project: s.project, session: s.key, title: "Resumed from Musa Control", detail: {} });
    return { ok: true, status: statusOf(s).status };
  }

  function isPidAlive(pid) {
    if (!pid || pid <= 1) return false;
    try {
      process.kill(pid, 0);
      if (process.platform === "linux") return !/\) Z /.test(fs.readFileSync(`/proc/${pid}/stat`, "utf8"));
      return true;
    } catch (e) { return e.code !== "ESRCH" && e.code !== "ENOENT"; }
  }

  async function terminateTree(rootPid, marker = null) {
    const tree = rootPid && rootPid > 1 ? await processTree(rootPid) : [];
    const tagged = marker ? await markedProcesses(marker) : [];
    const pids = [...new Set([...tree, ...tagged])].filter((p) => p > 1 && p !== process.pid);
    if (!pids.length) return { killed: [], verified: true };
    // Resume first in case the session was paused (SIGSTOP blocks SIGTERM)
    for (const p of [...pids].reverse()) { try { process.kill(p, "SIGCONT"); } catch {} }
    for (const p of [...pids].reverse()) { try { process.kill(p, "SIGTERM"); } catch {} }

    const deadline = Date.now() + 1800;
    while (Date.now() < deadline) {
      if (!pids.some(isPidAlive)) return { killed: pids, verified: true };
      await new Promise((r) => setTimeout(r, 80));
    }

    // Escalate to SIGKILL for any stubborn session-owned child processes
    for (const p of [...pids].reverse()) {
      if (isPidAlive(p)) { try { process.kill(p, "SIGKILL"); } catch {} }
    }
    const killDeadline = Date.now() + 800;
    while (Date.now() < killDeadline) {
      if (!pids.some(isPidAlive)) return { killed: pids, verified: true };
      await new Promise((r) => setTimeout(r, 60));
    }
    return { killed: pids, verified: !pids.some(isPidAlive) };
  }

  // Strictly ends a session Musa Control owns: cancels active work, terminates
  // the session process tree and child processes, cleans up tmux/queues/state,
  // and verifies termination server-side before returning.
  function owner(s) {
    return s.managed?.id || db.raw.prepare(
      "SELECT id FROM managed_agents WHERE agent=? AND session_id=? ORDER BY created_at DESC LIMIT 1"
    ).get(s.agent, s.sessionId)?.id;
  }

  function liveOwner(id) {
    const s = get(id);
    if (!s.managed?.id || !s.pid || closing.has(s.key))
      throw Object.assign(new Error("Session is no longer active"), { status: 409 });
    return s;
  }

  async function desktopShell(id) {
    const s = liveOwner(id);
    if (shellStarts.has(s.key)) return shellStarts.get(s.key);
    const marker = s.managed.id;
    const name = `mc-desktop-${marker}`;
    const create = (async () => {
      if (!await tmux.hasSession(name)) {
        const directory = s.workdir || s.cwd;
        const historyDir = path.join(cfg.dataDir, "shell-history");
        await fsp.mkdir(historyDir, { recursive: true, mode: 0o700 });
        const shell = process.env.SHELL || os.userInfo().shell || "/bin/sh";
        const command = path.basename(shell) === "bash"
          ? `${shq(shell)} --rcfile ${shq(path.join(BIN_DIR, "desktop.bashrc"))} -i` : shq(shell);
        const prefix = scoped(marker) ? scopePrefix(marker, "shell").map(shq).join(" ") + " " : "";
        await tmux.newSession(name, directory, prefix + command,
          { env: { [SESSION_MARKER]: marker, MUSA_SHELL_HISTORY: path.join(historyDir, marker) } });
        await must("tmux", ["set-option", "-t", name, "status", "off", ";", "set-option", "-t", name, "remain-on-exit", "off"]);
      }
      liveOwner(id);
      if (!observers.has(name)) {
        const observer = observeShell(name, block => {
          if (closing.has(s.key)) return;
          const ref = crypto.randomUUID();
          events.emit({ kind: "terminal.command", session: s.key, title: block.command,
            detail: { ...block, ok: block.exitCode === 0, commandRef: ref } });
          const cwd = commandImageCwd(block.command, block.cwd);
          const lines = block.output.split(/\r?\n/).map(line => line.trim()).filter(line => line.length < 1024 && localImagePath(line));
          const candidates = new Set([...lines, ...imagePathsIn(block.output)]);
          for (const candidate of [...candidates].slice(0, 48)) {
            const full = resolveImagePath(candidate, cwd, cfg.home);
            if (full && fs.existsSync(full)) screenshots?.consider(full, { session: s.key,
              commandRef: ref, source: "shell", explicit: true, requireDimensions: true }).catch(() => {});
          }
        }, () => { if (observers.get(name) === observer) observers.delete(name); });
        observers.set(name, observer);
        await observer.ready;
        liveOwner(id);
      }
      return name;
    })();
    shellStarts.set(s.key, create);
    try { return await create; } finally { shellStarts.delete(s.key); }
  }

  async function isSessionProcess(pid) {
    if (process.platform !== "linux") return false;
    if (await processScope(pid)) return true;
    try {
      return (await fsp.readFile(`/proc/${pid}/environ`)).toString().split("\0").some(field => field.startsWith(SESSION_MARKER + "="));
    } catch { return true; }
  }

  async function ownsListener(id, pid) {
    const s = liveOwner(id);
    if (process.platform !== "linux") return (await processTree(s.pid)).includes(pid);
    if (await processScope(pid) === s.managed?.id && s.managed?.id) return true;
    try {
      const fields = (await fsp.readFile(`/proc/${pid}/environ`)).toString().split("\0");
      return fields.includes(`${SESSION_MARKER}=${s.managed.id}`);
    } catch { return false; }
  }

  function end(id) {
    const s = get(id);
    if (!closing.has(s.key)) {
      closing.set(s.key, finish(s).finally(() => closing.delete(s.key)));
    }
    return closing.get(s.key);
  }

  async function finish(s) {
    const marker = owner(s);
    if (!s.managed && (s.pid || s.tmux))
      throw Object.assign(new Error("Only sessions launched from Musa Control can be ended here."), { status: 403 });
    if (!marker) return { ok: true, terminated: true, verified: true, alreadyStopped: true };

    const runner = structuredRunners.get(s.key);
    const rootPid = runner?.pid || (s.managed ? s.pid : null);
    const agentPane = s.managed?.tmux;
    const names = [`mc-desktop-${marker}`];
    if (agentPane && !agentPane.startsWith("structured:")) names.push(agentPane);
    await shellStarts.get(s.key)?.catch(() => {});
    queues.delete(s.key);
    // Take the process snapshot before interrupting the runner: it can exit
    // and clear its in-memory ownership while the descendants keep working.
    const result = await terminateTree(rootPid, marker);
    for (const name of names) await tmux.kill(name);
    const scopesGone = !scoped(marker) || await stopScopes(marker);
    const remainder = await terminateTree(null, marker);
    const panesGone = await Promise.all(names.map(name => tmux.confirmGone(name)));
    const verified = scopesGone && result.verified && remainder.verified && panesGone.every(Boolean)
      && !(await markedProcesses(marker)).length;
    if (!verified) return { ok: false, terminated: false, verified: false };
    db.raw.prepare("DELETE FROM session_scopes WHERE owner=?").run(marker);
    await fsp.rm(path.join(cfg.dataDir, "shell-history", marker), { force: true });
    const count = new Set([...result.killed, ...remainder.killed]).size;
    if (!runner && !s.managed && count === 0) return { ok: true, terminated: true, verified, alreadyStopped: true };
    structuredRunners.delete(s.key);
    paused.delete(s.key);
    prompts.delete(s.key);
    db.raw.prepare("UPDATE managed_agents SET ended_at=? WHERE id=?").run(Date.now(), marker);
    s.managed = null; s.tmux = null; s.pid = null; s.turn = "idle";
    events.emit({ kind: "agent.ended", project: s.project, session: s.key,
      title: `Ended ${agentName(s.agent)} session`, detail: { verified, pidsKilled: count } });
    return { ok: true, terminated: true, verified, pidsKilled: count };
  }

  async function screen(id, { ansi = true, lines = 200 } = {}) {
    const s = get(id);
    if (!s.tmux && s.antigravity) return { text: clean((s.activityLines || []).join("\n\n"), 48000), controllable: false, activityOnly: true };
    if (!s.tmux) return { text: null, controllable: structuredRunners.has(s.key) };
    return { text: await tmux.capture(s.tmux.target, { ansi, lines }), controllable: true, tmux: s.tmux.session };
  }

  async function attachFile(project, name, buffer) {
    const p = projects.get(project);
    const dir = path.join(cfg.dataDir, "attachments", p.id);
    await fsp.mkdir(dir, { recursive: true });
    const safe = String(name || "attachment").replace(/[^\w.-]+/g, "_").slice(-80);
    const full = path.join(dir, `${crypto.randomUUID()}-${safe}`);
    await fsp.writeFile(full, buffer);
    return { path: full };
  }

  function modelsFor(provider) {
    const catalogs = { ...PROVIDER_MODELS };
    // Use the installed CLI's own account catalog when present. Reading it
    // starts no agent and consumes no model tokens.
    try {
      const file = path.join(process.env.CODEX_HOME || path.join(cfg.home, ".codex"), "models_cache.json");
      const cached = JSON.parse(fs.readFileSync(file, "utf8")).models;
      const models = cached.filter(model => model.visibility === "list" && typeof model.slug === "string")
        .map(model => ({ id: model.slug, label: model.display_name || model.slug, description: model.description || "" }));
      if (models.length) catalogs.codex = { ...catalogs.codex, defaultModel: models[0].id, models };
    } catch { /* Older CLI versions ship without a cached catalog. */ }
    return catalogs[provider] || catalogs;
  }

  async function start() {
    await pollTranscripts();
    await pollProcesses();
    await pollPrompts();
    timer = setInterval(() => pollTranscripts().catch(() => {}), 1000);
    procTimer = setInterval(() => pollProcesses().catch(() => {}), 4000);
    promptTimer = setInterval(() => pollPrompts().catch(() => {}), 1500);
  }
  function stop() {
    clearInterval(timer); clearInterval(procTimer); clearInterval(promptTimer);
    for (const runner of structuredRunners.values()) runner.stop().catch(() => {});
    structuredRunners.clear();
    for (const observer of observers.values()) observer.kill();
    observers.clear();
    db.set("transcript-offsets", offsets);
  }

  return { start, stop, list, get: (id) => view(get(id)), launch, send, queueMessage, removeQueued, updateMeta, modelsFor, answer, interrupt, pause, resume: resumeAgent, end, desktopShell, ownsListener, isSessionProcess, screen, attachFile, pollTranscripts, pollProcesses, pollPrompts, _sessions: sessions };
}
