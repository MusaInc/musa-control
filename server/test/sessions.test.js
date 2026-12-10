// Project-free agent sessions: a new session needs only an agent, starts in
// the account's home, roams between repositories, names itself from the first
// message, and two sessions editing the same file are told about each other.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import WebSocket from "ws";
import { once } from "node:events";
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
    send({ type: "user", message: { content: content.filter(block => block.type === "tool_use")
      .map(block => ({ type: "tool_result", tool_use_id: block.id, content: "Completed", is_error: false })) } });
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
    claudeBinary: bin, codexBinary: process.env.MUSA_TEST_CODEX || bin, antigravityBinary: bin, services: [], authorizedKeysFile: path.join(tmp, "ak"),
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
  return { app, tmp, home, configured, loose, api, base, token: pair.token };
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
    viewA = await waitFor(async () => { const v = (await api("GET", `/api/agents/${encodeURIComponent(keyA)}`)).body; return v.repo?.path === loose ? v : null; });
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

    // A detached worktree starts at HEAD; dirty content and the branch stay in place.
    execFileSync("git", ["add", "a.txt"], { cwd: configured });
    execFileSync("git", ["-c", "user.name=Test", "-c", "user.email=test@localhost", "commit", "-qm", "base"], { cwd: configured });
    fs.writeFileSync(path.join(configured, "a.txt"), "unsaved by git\n");
    const worktree = await api("POST", `/api/agents/${encodeURIComponent(keyA)}/worktrees`, { checkout: configured });
    assert.equal(worktree.status, 200, JSON.stringify(worktree.body));
    assert.equal(fs.readFileSync(path.join(worktree.body.path, "a.txt"), "utf8"), "a\n");
    assert.equal(fs.readFileSync(path.join(configured, "a.txt"), "utf8"), "unsaved by git\n");
    assert.equal(execFileSync("git", ["branch", "--show-current"], { cwd: configured, encoding: "utf8" }).trim(), "main");

    const original = (await api("GET", "/api/projects/configured/file?path=a.txt")).body;
    const saves = await Promise.all(["first", "second"].map((text, i) => api("PUT",
      i ? "/api/projects/root/file" : "/api/projects/configured/file",
      { path: i ? path.join(configured, "a.txt").slice(1) : "a.txt", baseSha: original.sha, text })));
    assert.deepEqual(saves.map(r => r.status).sort(), [200, 409]);
    assert.equal(saves.find(r => r.status === 409).body.currentText, fs.readFileSync(path.join(configured, "a.txt"), "utf8"));

    // A second, independent session edits the same file: both are told.
    const b = await api("POST", "/api/agents", { agent: "claude", runtime: "structured", prompt: `edit ${looseFile}` });
    assert.equal(b.status, 200);
    const keyB = b.body.sessionKey;
    const conflictA = await waitFor(async () => (await api("GET", `/api/agents/${encodeURIComponent(keyA)}/timeline`)).body.find((e) => e.kind === "file.conflict"));
    const conflictB = await waitFor(async () => (await api("GET", `/api/agents/${encodeURIComponent(keyB)}/timeline`)).body.find((e) => e.kind === "file.conflict"));
    assert.ok(conflictA && conflictB, "both sessions get a conflict event");
    assert.equal(conflictA.detail.otherSession, keyB);
    assert.equal(conflictB.detail.path, looseFile);

    // Files anywhere through "root"; account dotfiles included; search is scoped.
    const listing = await api("GET", `/api/projects/root/files?path=${encodeURIComponent(home.slice(1))}`);
    assert.equal(listing.status, 200);
    assert.ok(listing.body.entries.some((e) => e.name === "notes"));
    assert.ok(listing.body.entries.some((e) => e.name === ".env"));
    assert.equal((await api("GET", `/api/projects/root/file?path=${encodeURIComponent(path.join(home, ".env").slice(1))}`)).status, 200);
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

test("desktop PTYs reconnect, refresh a printed render and close their own private listener", { skip: process.platform !== "linux" }, async () => {
  const { app, tmp, home, api, base, token } = await setup();
  const ids = [], sockets = [];
  const agent = process.env.MUSA_TEST_CODEX ? "codex" : "claude";
  const headers = { Authorization: "Bearer " + token };
  const connect = async id => {
    const ws = new WebSocket(base.replace("http:", "ws:") + "/api/terminal/ws?owner=" + encodeURIComponent(id), { headers });
    sockets.push(ws);
    let bytes = 0;
    ws.on("message", data => { bytes += data.length; });
    await once(ws, "open");
    assert.ok(await waitFor(() => bytes > 0), "attached to PTY");
    return ws;
  };
  try {
    for (let i = 0; i < 2; i++) {
      const session = await api("POST", "/api/agents", { agent, runtime: "structured", model: process.env.MUSA_TEST_MODEL });
      assert.equal(session.status, 200, JSON.stringify(session.body));
      ids.push(session.body.sessionKey);
    }
    const [a, b] = ids.map(id => "/api/agents/" + encodeURIComponent(id));
    if (process.env.MUSA_TEST_LIVE_EDIT === "1" && process.env.MUSA_TEST_CODEX) {
      const firstPath = path.join(home, "scratch", "loose-repo", "a.txt");
      const secondPath = path.join(home, "notes", "todo.md");
      execFileSync("git", ["init", "-q"], { cwd: path.dirname(secondPath) });
      for (const file of [firstPath, secondPath]) {
        const response = await api("POST", a + "/send", { text:
          `In this disposable acceptance workspace, use apply_patch to replace the single line a with verified in ${file}. Then finish.` });
        assert.equal(response.status, 200);
        const changed = await waitFor(async () => {
          const state = (await api("GET", a)).body;
          if (state.lastEvent?.kind === "agent.error") throw new Error("Live provider failed: " + state.lastEvent.title);
          return state.repo?.path === path.dirname(file) && fs.readFileSync(file, "utf8").trim() === "verified";
        }, 90000);
        assert.ok(changed, "live agent edited file and updated repository context");
        const before = fs.statSync(file).mtimeMs;
        const history = (await api("GET", a + "/timeline")).body;
        assert.ok(history.some(event => event.kind === "agent.edit" && event.detail.path === file));
        assert.equal(fs.statSync(file).mtimeMs, before);
        assert.equal((await api("GET", b)).body.workdir, home);
      }
    }
    const first = await connect(ids[0]);
    const second = await connect(ids[1]);
    if (process.env.MUSA_TEST_LIVE_EDIT === "1") {
      first.send(Buffer.from(`pwd > '${home}/shell-start.txt' && cd '${home}'\r`));
      assert.ok(await waitFor(() => fs.existsSync(path.join(home, "shell-start.txt"))));
      assert.equal(fs.readFileSync(path.join(home, "shell-start.txt"), "utf8").trim(), path.join(home, "notes"));
    }
    first.send(Buffer.from("stty size > size.txt\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "size.txt"))));
    first.send(JSON.stringify({ type: "resize", cols: 93, rows: 29 }));
    first.send(Buffer.from("stty size > resized.txt\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "resized.txt"))));
    assert.equal(fs.readFileSync(path.join(home, "resized.txt"), "utf8").trim(), "29 93");

    const scoped = app.db.raw.prepare("SELECT count(*) AS n FROM session_scopes").get().n > 0;
    const prefix = scoped ? "setsid env -i PATH=/usr/bin:/bin" : "setsid";
    first.send(Buffer.from(`${prefix} python3 -m http.server 0 --bind 127.0.0.1 </dev/null >service.log 2>&1 &\r`));
    console.log("Detached listener ownership:", scoped ? "user scope, cleared environment" : "inherited session marker");
    const server = await waitFor(async () => (await api("GET", a + "/previews")).body[0]);
    assert.ok(server, "found the shell's loopback listener");
    const route = "/proxy/" + server.port + "/size.txt";
    assert.equal((await api("GET", a + route)).status, 200);
    assert.equal((await api("GET", b + route)).status, 403);
    assert.equal((await fetch(base + a + route)).status, 401);
    first.close();
    await once(first, "close");
    const again = await connect(ids[0]);
    assert.equal((await api("GET", a + route)).status, 200);
    const images = async () => (await api("GET", a + "/timeline")).body.filter(e => e.kind === "screenshot.new");
    let last = "", previous, fileVersion;
    for (const color of ["red", "blue"]) {
      again.send(Buffer.from(`ffmpeg -loglevel error -y -f lavfi -i color=${color}:s=96x64 -frames:v 1 -threads 1 './my render.png' && printf '%s\\n' 'my render.png'\r`));
      const shot = await waitFor(async () => (await images()).find(e => e.detail.version !== last));
      assert.ok(shot, "observed printed relative path in real PTY");
      const history = (await api("GET", a + "/timeline")).body;
      const command = history.find(e => e.kind === "terminal.command" && e.detail.commandRef === shot.detail.commandRef);
      assert.ok(command?.detail.durationMs >= 0);
      assert.equal(command.detail.cwd, home);
      const files = await api("GET", a + "/commands/" + command.id + "/files");
      assert.ok(files.body.some(f => f.path === path.join(home, "my render.png")));
      assert.deepEqual((await api("GET", b + "/commands/" + command.id + "/files")).body, []);
      const fileRoute = "/api/projects/root/file?path=" + encodeURIComponent(shot.detail.path);
      const fileMeta = (await api("GET", fileRoute)).body;
      assert.ok(fileMeta.version && fileMeta.version !== fileVersion);
      fileVersion = fileMeta.version;
      last = shot.detail.version;
      const response = await fetch(base + "/api/screenshots/" + shot.detail.id + "/image?v=" + last, { headers });
      assert.equal(response.status, 200);
      const data = Buffer.from(await response.arrayBuffer());
      assert.deepEqual(data, fs.readFileSync(path.join(home, "my render.png")));
      if (previous) assert.notDeepEqual(data, previous);
      previous = data;
    }
    // Enter, Tab completion, arrow recall, Ctrl-C and a full-screen editor on the real PTY.
    again.send(Buffer.from("sleep 30\r"));
    await new Promise(resolve => setTimeout(resolve, 150));
    again.send(Buffer.from([3]));
    again.send(Buffer.from("printf tab > completion-target\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "completion-target"))));
    again.send(Buffer.from("cat completion-tar\t> completed.txt\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "completed.txt"))));
    assert.equal(fs.readFileSync(path.join(home, "completed.txt"), "utf8"), "tab");
    again.send(Buffer.from("printf x >> recall.txt\r"));
    again.send(Buffer.from("\x1b[A\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "recall.txt")) && fs.readFileSync(path.join(home, "recall.txt"), "utf8") === "xx"));
    again.send(Buffer.from("vi -u NONE -i NONE editor.txt\r"));
    await new Promise(resolve => setTimeout(resolve, 400));
    again.send(Buffer.from("iPTY edit\x1b:wq\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "editor.txt"))));
    assert.equal(fs.readFileSync(path.join(home, "editor.txt"), "utf8").trim(), "PTY edit");
    const rss = process.memoryUsage().rss;
    const started = Date.now();
    again.send(Buffer.from("seq 1 80000 && touch burst-done\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "burst-done")), 20000));
    console.log(`80000 lines: ${Date.now()-started} ms until shell completion; gateway/test RSS change ${((process.memoryUsage().rss-rss)/1048576).toFixed(1)} MiB`);

    const switchStarted = Date.now();
    for (let i = 0; i < 10; i++) {
      const connection = await connect(ids[i % 2]);
      connection.close();
      await once(connection, "close");
    }
    console.log(`10 alternating PTY reattachments: ${Date.now() - switchStarted} ms`);
    const results = await api("POST", a + "/end", { confirm: true });
    assert.equal(results.body.verified, true, JSON.stringify(results.body));
    assert.equal(await waitFor(async () => {
      try { await fetch("http://127.0.0.1:" + server.port); return false; } catch { return true; }
    }), true);
    second.send(Buffer.from("pwd > survivor.txt\r"));
    assert.ok(await waitFor(() => fs.existsSync(path.join(home, "survivor.txt"))));
    assert.equal(fs.readFileSync(path.join(home, "survivor.txt"), "utf8").trim(), home);
  } finally {
    for (const socket of sockets) socket.terminate();
    for (const id of ids) await api("POST", "/api/agents/" + encodeURIComponent(id) + "/end", { confirm: true });
    await app.stop();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
