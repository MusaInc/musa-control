// Project-free agent sessions: a new session needs only an agent, starts in
// the account's home, roams between repositories, names itself from the first
// message, and two sessions editing the same file are told about each other.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import bcrypt from "bcryptjs";
import { createServer } from "../src/server.js";
import { autoTitle } from "../src/agents.js";

const PORT = 19160 + Math.floor(Math.random() * 400);

// A stream-json Claude stand-in. Each user message is a list of steps:
// "edit <abs path>" (an Edit tool call) and "cd <dir>" (a Bash call).
const FAKE_CLAUDE = `#!/usr/bin/env node
const readline = require("node:readline");
const rl = readline.createInterface({ input: process.stdin });
const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
let n = 0;
rl.on("line", (line) => {
  const m = JSON.parse(line);
  if (m.type === "control_request" && m.request?.subtype === "initialize") {
    send({ type: "control_response", response: { subtype: "success", request_id: m.request_id, response: {} } });
  } else if (m.type === "user") {
    const c = m.message?.content;
    const text = typeof c === "string" ? c : (c || []).filter((x) => x.type === "text").map((x) => x.text).join(" ");
    const content = [{ type: "text", text: "On it." }];
    for (const step of text.split(";").map((s) => s.trim())) {
      const [verb, arg] = step.split(/\\s+/, 2);
      n++;
      if (verb === "edit") content.push({ type: "tool_use", id: "e" + n, name: "Edit", input: { file_path: arg, old_string: "a", new_string: "b" } });
      if (verb === "cd") content.push({ type: "tool_use", id: "c" + n, name: "Bash", input: { command: "cd " + arg + " && ls", description: "List" } });
    }
    send({ type: "assistant", uuid: "u" + n, message: { model: "claude-sonnet-4-6", content } });
    send({ type: "result", is_error: false, duration_ms: 50, result: "Done" });
  }
});
`;

async function setup() {
  const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "mc-sess-")));
  const home = path.join(tmp, "home");
  const configured = path.join(tmp, "projects", "Configured");
  const loose = path.join(home, "scratch", "loose-repo");
  for (const d of [configured, loose, path.join(home, "notes")]) fs.mkdirSync(d, { recursive: true });
  for (const d of [configured, loose]) {
    fs.writeFileSync(path.join(d, "a.txt"), "a\n");
    execFileSync("git", ["init", "-q", "-b", "main"], { cwd: d });
  }
  fs.writeFileSync(path.join(home, "notes", "todo.md"), "a\n");
  fs.writeFileSync(path.join(home, ".env"), "SECRET=1\n");
  const bin = path.join(tmp, "claude");
  fs.writeFileSync(bin, FAKE_CLAUDE, { mode: 0o755 });
  const hashFile = path.join(tmp, "hash");
  fs.writeFileSync(hashFile, bcrypt.hashSync("pw", 4));
  const app = createServer({
    port: PORT, dataDir: path.join(tmp, "data"), passwordHashFile: hashFile, sessionHome: home,
    roots: [{ path: path.join(tmp, "projects"), depth: 1, requireGit: false }], extra: [], exclude: [],
    claudeProjectsDir: path.join(tmp, "cp"), codexSessionsDir: path.join(tmp, "cs"), geminiDir: path.join(tmp, "g"),
    claudeBinary: bin, codexBinary: bin, antigravityBinary: bin, services: [], authorizedKeysFile: path.join(tmp, "ak"),
    apnsConfigFile: path.join(tmp, "none.json"),
  });
  await app.start();
  const base = `http://127.0.0.1:${PORT}`;
  const pair = await (await fetch(base + "/api/pair", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ password: "pw", name: "test" }) })).json();
  const api = async (method, p, body) => {
    const r = await fetch(base + p, { method, headers: { Authorization: `Bearer ${pair.token}`, ...(body ? { "Content-Type": "application/json" } : {}) }, body: body ? JSON.stringify(body) : undefined });
    const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; }
    return { status: r.status, body: j };
  };
  return { app, tmp, home, configured, loose, api };
}

const waitFor = async (fn, ms = 8000) => { const end = Date.now() + ms; while (Date.now() < end) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, 120)); } return null; };

test("autoTitle names a conversation from its first request", () => {
  assert.equal(autoTitle("Can you fix the login redirect bug in the web app? It loops."), "Fix the login redirect bug in the web app");
  assert.equal(autoTitle("hey, please add dark mode to settings"), "Add dark mode to settings");
  assert.equal(autoTitle(""), null);
  assert.ok(autoTitle("x".repeat(200)).length <= 49);
});

test("a session needs no project: starts in home, roams repos, names itself, reports conflicts", async () => {
  const { app, tmp, home, configured, loose, api } = await setup();
  try {
    // Started with only an agent: no project, cwd = home.
    const a = await api("POST", "/api/agents", { agent: "claude", runtime: "structured" });
    assert.equal(a.status, 200, JSON.stringify(a.body));
    const keyA = a.body.sessionKey;
    let viewA = (await api("GET", `/api/agents/${encodeURIComponent(keyA)}`)).body;
    assert.equal(viewA.cwd, home);
    assert.equal(viewA.project, null);
    assert.equal(viewA.title, "New session");

    // First message names it; it then works in a repo outside every configured root.
    const looseFile = path.join(loose, "a.txt");
    assert.equal((await api("POST", `/api/agents/${encodeURIComponent(keyA)}/send`, { text: `edit ${looseFile}` })).status, 200);
    viewA = await waitFor(async () => { const v = (await api("GET", `/api/agents/${encodeURIComponent(keyA)}`)).body; return v.repo ? v : null; });
    assert.ok(viewA.title.startsWith("Edit /") && viewA.title.length <= 48, viewA.title);
    assert.equal(viewA.workdir, loose);
    assert.equal(viewA.repo.path, loose);
    assert.ok(viewA.repo.id.startsWith("repo-"));
    // The ad-hoc repository works with the Git API like a configured project.
    const st = await api("GET", `/api/projects/${viewA.repo.id}/git/status`);
    assert.equal(st.status, 200, JSON.stringify(st.body));

    // Same conversation moves to another repository (configured) with cd.
    await api("POST", `/api/agents/${encodeURIComponent(keyA)}/send`, { text: `cd ${configured}` });
    viewA = await waitFor(async () => { const v = (await api("GET", `/api/agents/${encodeURIComponent(keyA)}`)).body; return v.workdir === configured ? v : null; });
    assert.ok(viewA, "workdir follows cd");
    assert.equal(viewA.repo.id, "configured");

    // A second, independent session edits the same file: both are told.
    const b = await api("POST", "/api/agents", { agent: "claude", runtime: "structured", prompt: `edit ${looseFile}` });
    assert.equal(b.status, 200);
    const keyB = b.body.sessionKey;
    const conflictA = await waitFor(async () => (await api("GET", `/api/agents/${encodeURIComponent(keyA)}/timeline`)).body.find((e) => e.kind === "file.conflict"));
    const conflictB = await waitFor(async () => (await api("GET", `/api/agents/${encodeURIComponent(keyB)}/timeline`)).body.find((e) => e.kind === "file.conflict"));
    assert.ok(conflictA && conflictB, "both sessions get a conflict event");
    assert.equal(conflictA.detail.otherSession, keyB);
    assert.equal(conflictB.detail.path, looseFile);

    // Files anywhere through "root"; secrets still refused; search is scoped.
    const listing = await api("GET", `/api/projects/root/files?path=${encodeURIComponent(home.slice(1))}`);
    assert.equal(listing.status, 200);
    assert.ok(listing.body.entries.some((e) => e.name === "notes"));
    assert.ok(!listing.body.entries.some((e) => e.name === ".env"));
    assert.equal((await api("GET", `/api/projects/root/file?path=${encodeURIComponent(path.join(home, ".env").slice(1))}`)).status, 403);
    const found = await api("GET", `/api/projects/root/search?q=todo&mode=name`);
    assert.equal(found.status, 200);
    assert.ok(found.body.results.some((r) => r.path === path.join(home, "notes", "todo.md").slice(1)), JSON.stringify(found.body));
    const loc = await api("GET", `/api/fs/locate?path=${encodeURIComponent(looseFile)}`);
    assert.equal(loc.body.dir, loose);
    assert.equal(loc.body.repo.path, loose);
    assert.equal((await api("GET", "/api/fs/locate")).body.home, home);
    // Home is never watched or statically served.
    assert.equal((await api("GET", "/static/home/notes/todo.md")).status, 403);

    // Closing one session ends only that one.
    const endA = await api("POST", `/api/agents/${encodeURIComponent(keyA)}/end`, { confirm: true });
    assert.equal(endA.status, 200);
    assert.equal(endA.body.verified, true);
    const after = (await api("GET", `/api/agents/${encodeURIComponent(keyB)}`)).body;
    assert.ok(after.pid, "the other session keeps running");
    await api("POST", `/api/agents/${encodeURIComponent(keyB)}/end`, { confirm: true });
  } finally {
    await app.stop();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
