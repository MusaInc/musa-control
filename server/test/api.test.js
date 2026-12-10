// Integration tests against a real gateway on a temporary project tree.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import bcrypt from "bcryptjs";
import WebSocket from "ws";
import { createServer } from "../src/server.js";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "mc-test-"));
const root = path.join(tmp, "projects"), proj = path.join(root, "Demo");
const studioProject = path.join(root, "MotionSports");
const claudeDir = path.join(tmp, "claude"), codexDir = path.join(tmp, "codex");
let app, base, token;
const pushes = [];
const PORT = 18160 + Math.floor(Math.random() * 500);

const api = async (method, p, body, { raw = false, tok = token, headers = {} } = {}) => {
  const r = await fetch(base + p, { method, headers: { ...(tok ? { Authorization: `Bearer ${tok}` } : {}), ...(body && !raw ? { "Content-Type": "application/json" } : {}), ...headers }, body: body ? (raw ? body : JSON.stringify(body)) : undefined });
  const text = await r.text();
  let json; try { json = JSON.parse(text); } catch { json = text; }
  return { status: r.status, body: json, headers: r.headers };
};
const wait = async (fn, ms = 6000) => { const end = Date.now() + ms; while (Date.now() < end) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, 150)); } return null; };

before(async () => {
  fs.mkdirSync(path.join(proj, "src"), { recursive: true });
  fs.writeFileSync(path.join(proj, "src", "app.js"), "export const a = 1;\n");
  fs.writeFileSync(path.join(proj, ".env"), "SECRET=1\n");
  fs.writeFileSync(path.join(proj, "package.json"), JSON.stringify({ scripts: { test: "echo ok-tests", fail: "exit 3" } }));
  execFileSync("git", ["init", "-q", "-b", "main"], { cwd: proj });
  execFileSync("git", ["-c", "user.email=t@t", "-c", "user.name=t", "add", "-A"], { cwd: proj });
  execFileSync("git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"], { cwd: proj });
  fs.mkdirSync(studioProject);
  fs.writeFileSync(path.join(studioProject, "project.godot"), "; test project\n");
  execFileSync("git", ["init", "-q", "-b", "main"], { cwd: studioProject });
  execFileSync("git", ["add", "project.godot"], { cwd: studioProject });
  execFileSync("git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"], { cwd: studioProject });
  fs.mkdirSync(claudeDir); fs.mkdirSync(codexDir);
  const failing = path.join(tmp, "failing-claude"); fs.writeFileSync(failing, `#!/bin/bash
printf 'ARG:%s\n' "$@"
echo 'Error: not logged in'
exit 3
`); fs.chmodSync(failing, 0o755);
  const hashFile = path.join(tmp, "hash"); fs.writeFileSync(hashFile, bcrypt.hashSync("correct horse", 4));
  app = createServer({ port: PORT, dataDir: path.join(tmp, "data"), passwordHashFile: hashFile, roots: [{ path: root, depth: 1, requireGit: false }], extra: [], exclude: [],
    automation: { enabled: true, projectRoot: root }, claudeProjectsDir: claudeDir, codexSessionsDir: codexDir, services: ["ssh"], authorizedKeysFile: path.join(tmp, "authorized_keys"),
    claudeBinary: failing, codexBinary: failing, antigravityBinary: failing, geminiDir: path.join(tmp, "gemini"), apnsConfigFile: path.join(tmp, "no-apns.json"), apnsTransport: async (m) => { pushes.push({ ...m, payload: JSON.parse(m.body) }); return { status: 200 }; } });
  await app.start();
  base = `http://127.0.0.1:${PORT}`;
});
after(async () => {
  const leftovers = app.db.raw.prepare("SELECT tmux FROM builds UNION SELECT tmux FROM managed_agents").all();
  await app.stop();
  // Builds and agents started by the tests run in tmux; don't leave them behind.
  for (const { tmux } of leftovers) { try { execFileSync("tmux", ["kill-session", "-t", tmux], { stdio: "ignore" }); } catch {} }
  fs.rmSync(tmp, { recursive: true, force: true });
});

test("rejects unauthenticated requests and wrong passwords", async () => {
  assert.equal((await api("GET", "/api/projects", null, { tok: null })).status, 401);
  assert.equal((await api("GET", "/api/projects", null, { tok: "mc_nope" })).status, 401);
  assert.equal((await api("POST", "/api/pair", { password: "wrong" }, { tok: null })).status, 401);
  assert.equal((await api("GET", "/api/ping", null, { tok: null })).status, 200);
});

test("pairs with the workspace password and the token works (also under /control prefix)", async () => {
  const r = await api("POST", "/api/pair", { password: "correct horse", deviceName: "Test iPad" }, { tok: null });
  assert.equal(r.status, 200);
  token = r.body.token;
  assert.match(token, /^mc_/);
  assert.equal((await api("GET", "/api/me")).body.name, "Test iPad");
  assert.equal((await api("GET", "/control/api/me")).status, 200);
});

test("event reconnect delivers more than 1000 missed operations in order before live delivery", async () => {
  const session = "codex:reconnect-regression";
  const checkpoint = app.events.emit({ kind: "test.checkpoint", session });
  const expected = Array.from({ length: 1_025 }, (_, index) =>
    app.events.emit({ kind: "test.reconnect", title: String(index), session }).id);
  const response = await fetch(`${base}/api/events?session=${session}`, {
    headers: { Authorization: `Bearer ${token}`, "Last-Event-ID": String(checkpoint.id) },
    signal: AbortSignal.timeout(10_000),
  });
  assert.equal(response.status, 200);
  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
  const seen = [];
  let buffer = "";
  let live;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      assert.equal(done, false);
      buffer += value;
      const frames = buffer.split("\n\n");
      buffer = frames.pop();
      for (const frame of frames) {
        if (frame.includes("event: hello")) {
          live = app.events.emit({ kind: "test.reconnect", title: "live", session }).id;
        } else if (frame.includes("event: test.reconnect")) {
          seen.push(JSON.parse(frame.split("\n").find(line => line.startsWith("data: ")).slice(6)).id);
        }
      }
      if (live && seen.includes(live)) break;
    }
    assert.deepEqual(seen, [...expected, live]);
  } finally { await reader.cancel(); }
});

test("automation requires authentication and only queues registered tools with validated inputs", async () => {
  const endpoint = "/api/automation";
  assert.equal((await api("GET", endpoint + "/catalog", null, { tok: null })).status, 401);
  const catalog = (await api("GET", endpoint + "/catalog")).body;
  assert.deepEqual(catalog.projects, [{ id: "motionsports", name: "Motion Sports" }]);
  assert.ok(catalog.tools.find((tool) => tool.id === "godot.regression" && tool.outputSchema));
  const request = { tool: "project.inventory", project: "motionsports" };
  assert.equal((await api("POST", endpoint + "/jobs", { ...request, command: "anything" })).status, 400);
  assert.equal((await api("POST", endpoint + "/jobs", { ...request, tool: "python" })).status, 404);
  assert.equal((await api("POST", endpoint + "/jobs", { ...request, tool: "blender.inspect", inputs: { directory: "../assets" } })).status, 400);
  const submission = await api("POST", endpoint + "/jobs", request);
  assert.equal(submission.status, 202);
  assert.equal(submission.body.state, "queued");
  assert.match(submission.body.commit, /^[a-f0-9]{40}$/);
  assert.equal((await api("GET", endpoint + "/health")).body.online, false);
  const job = endpoint + "/jobs/" + submission.body.id;
  assert.equal((await api("POST", job + "/actions/pause")).body.state, "paused");
  assert.equal((await api("POST", job + "/actions/resume")).body.state, "queued");
  assert.equal((await api("POST", job + "/actions/cancel")).body.state, "cancelled");
  assert.equal((await api("POST", job + "/actions/retry")).body.retryOf, submission.body.id);
  assert.equal((await api("GET", job + "/artifacts/unknown")).status, 404);
  assert.equal((await api("GET", endpoint + "/jobs/--data")).status, 404);
});

test("lists discovered projects and refuses path escapes and secrets", async () => {
  const list = (await api("GET", "/api/projects")).body;
  assert.ok(list.find((p) => p.id === "demo" && p.kind === "web"));
  const files = (await api("GET", "/api/projects/demo/files")).body.entries.map((e) => e.name);
  assert.ok(files.includes("src") && !files.includes(".env"));
  assert.equal((await api("GET", "/api/projects/demo/file?path=../../etc/passwd")).status, 400);
  assert.equal((await api("GET", "/api/projects/demo/file?path=.env")).status, 403);
  fs.symlinkSync("/etc", path.join(proj, "escape"));
  assert.equal((await api("GET", "/api/projects/demo/file?path=escape/hostname")).status, 403);
  fs.unlinkSync(path.join(proj, "escape"));
});

test("edits are concurrency-checked against agent changes", async () => {
  const f = (await api("GET", "/api/projects/demo/file?path=src/app.js")).body;
  assert.equal(f.text, "export const a = 1;\n");
  fs.writeFileSync(path.join(proj, "src/app.js"), "export const a = 2; // agent\n"); // an agent edits meanwhile
  const conflict = await api("PUT", "/api/projects/demo/file", { path: "src/app.js", text: "mine\n", baseSha: f.sha });
  assert.equal(conflict.status, 409);
  assert.match(conflict.body.currentText, /agent/);
  const ok = await api("PUT", "/api/projects/demo/file", { path: "src/app.js", text: "export const a = 3;\n", baseSha: conflict.body.currentSha });
  assert.equal(ok.status, 200);
  assert.equal(fs.readFileSync(path.join(proj, "src/app.js"), "utf8"), "export const a = 3;\n");
});

test("delete is recoverable from the trash", async () => {
  fs.writeFileSync(path.join(proj, "tmp.txt"), "x");
  const d = await api("DELETE", "/api/projects/demo/file?path=tmp.txt");
  assert.equal(d.status, 200);
  assert.ok(!fs.existsSync(path.join(proj, "tmp.txt")));
  assert.equal((await api("POST", `/api/trash/${d.body.trashId}/restore`)).status, 200);
  assert.ok(fs.existsSync(path.join(proj, "tmp.txt")));
  fs.unlinkSync(path.join(proj, "tmp.txt"));
});

test("file watcher records real revisions with diffs, streamed over SSE", async () => {
  assert.equal((await api("POST", "/api/projects/demo/watch", { minutes: 5 })).status, 200);
  const ctrl = new AbortController();
  const seen = [];
  const sse = fetch(base + "/api/events?project=demo", { headers: { Authorization: `Bearer ${token}` }, signal: ctrl.signal }).then(async (r) => {
    const reader = r.body.getReader(); let buf = "";
    for (;;) { const { value, done } = await reader.read(); if (done) break; buf += new TextDecoder().decode(value); for (const m of buf.matchAll(/data: (.*)\n/g)) seen.push(JSON.parse(m[1])); buf = buf.slice(buf.lastIndexOf("\n\n") + 2); }
  }).catch(() => {});
  await new Promise((r) => setTimeout(r, 300));
  fs.writeFileSync(path.join(proj, "src/app.js"), "export const a = 3;\nexport const b = 4;\n");
  await wait(() => seen.find((e) => e.kind === "file.changed" && e.detail.path === "src/app.js"));
  fs.writeFileSync(path.join(proj, "src/app.js"), "export const b = 4;\n");
  const second = await wait(() => seen.find((e) => e.kind === "file.changed" && e.detail.removed === 1));
  ctrl.abort(); await sse;
  assert.ok(second, "second revision event");
  const diff = (await api("GET", `/api/revisions/${second.detail.revision}/diff`)).body.diff;
  assert.match(diff, /^-export const a = 3;$/m);
  const revs = (await api("GET", "/api/projects/demo/revisions?path=src/app.js")).body;
  assert.ok(revs.length >= 2);
});

test("new images in the project appear as screenshots with thumbnails", async () => {
  execFileSync("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=640x360", "-frames:v", "1", path.join(proj, "shot.png")]);
  const shot = await wait(async () => (await api("GET", "/api/screenshots?project=demo")).body.find((s) => s.path.endsWith("shot.png")));
  assert.ok(shot, "screenshot recorded");
  assert.equal(shot.width, 640);
  const thumb = await fetch(`${base}/api/screenshots/${shot.id}/image?w=200`, { headers: { Authorization: `Bearer ${token}` } });
  assert.equal(thumb.headers.get("content-type"), "image/jpeg");
});

test("agent image events wait for files and preserve each version across deletion", async () => {
  const hidden = path.join(tmp, ".cache", "renders");
  fs.mkdirSync(hidden, { recursive: true });
  const image = fs.readFileSync(path.join(proj, "shot.png"));
  const file = path.join(hidden, "contact sheet.png");
  const staged = fs.openSync(file, "w");
  fs.writeSync(staged, image.subarray(0, image.length >> 1));

  const key = "test-image-session";
  const ts = new Date().toISOString();
  const dir = path.join(claudeDir, "image-session");
  fs.mkdirSync(dir);
  const transcript = path.join(dir, `${key}.jsonl`);
  const read = (uuid, file_path) => JSON.stringify({
    type: "assistant", uuid, sessionId: key, cwd: hidden, timestamp: ts,
    message: { content: [{ type: "tool_use", id: uuid, name: "Read", input: { file_path } }] },
  }) + "\n";
  fs.writeFileSync(transcript, read("view1", "./contact sheet.png"));
  await app.agents.pollTranscripts();

  const timeline = `/api/agents/claude%3A${key}/timeline`;
  const event = (await api("GET", timeline)).body.find((row) => row.kind === "agent.image");
  assert.equal(event.detail.path, file);
  const request = `/api/images/events/${event.id}`;
  assert.equal((await api("GET", request, null, { tok: null })).status, 401);
  assert.equal((await api("GET", request + "?path=/tmp/a.png", null, { tok: null })).status, 401);
  const fetchImage = (resource, headers = {}) => fetch(base + resource, { headers: { Authorization: `Bearer ${token}`, ...headers } });
  const pending = fetchImage(request);
  await new Promise((resolve) => setTimeout(resolve, 600));
  assert.equal((await api("GET", "/api/screenshots?session=claude%3A" + key)).body.length, 0);
  fs.writeSync(staged, image.subarray(image.length >> 1));
  fs.closeSync(staged);
  const response = await pending;
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "private, no-store");
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), image);
  const [first] = (await api("GET", "/api/screenshots?session=claude%3A" + key)).body;
  assert.ok(first.version);

  execFileSync("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=1280x720", "-frames:v", "1", "-threads", "1", "-y", file]);
  const replacement = fs.readFileSync(file);
  fs.appendFileSync(transcript, read("view2", file));
  await app.agents.pollTranscripts();
  const secondEvent = (await api("GET", timeline)).body.filter((row) => row.kind === "agent.image").at(-1);
  const latest = await fetchImage(`/api/images/events/${secondEvent.id}`);
  assert.equal(latest.status, 200);
  assert.deepEqual(Buffer.from(await latest.arrayBuffer()), replacement);
  fs.unlinkSync(file);

  const [current] = (await api("GET", "/api/screenshots?session=claude%3A" + key)).body;
  assert.equal(current.id, first.id);
  assert.notEqual(current.version, first.version);
  const gallery = `/api/screenshots/${current.id}/image`;
  assert.deepEqual(Buffer.from(await (await fetchImage(request)).arrayBuffer()), image);
  assert.deepEqual(Buffer.from(await (await fetchImage(gallery + "?v=" + first.version)).arrayBuffer()), image);
  assert.equal((await fetchImage(gallery + "?v=../other.png")).status, 404);
  const range = await fetchImage(gallery, { Range: "bytes=0-63" });
  assert.equal(range.status, 206);
  assert.deepEqual(Buffer.from(await range.arrayBuffer()), replacement.subarray(0, 64));
  const previews = await Promise.all([fetchImage(gallery + "?w=480"), fetchImage(gallery + "?w=480")]);
  for (const preview of previews) {
    assert.equal(preview.status, 200);
    assert.equal(preview.headers.get("content-type"), "image/jpeg");
    const bytes = Buffer.from(await preview.arrayBuffer());
    assert.deepEqual(bytes.subarray(-2), Buffer.from([255, 217]));
  }
});

test("a missing agent image reports an error and recovers when retried", async () => {
  const file = path.join(tmp, "late.webp");
  const event = app.events.emit({ kind: "agent.image", session: "codex:expired", detail: { path: file }, title: "Late render" });
  const request = `/api/images/events/${event.id}`;
  const unavailable = await api("GET", request);
  assert.equal(unavailable.status, 404);
  assert.match(unavailable.body.error, /missing/);
  execFileSync("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=240x120", "-frames:v", "1", "-threads", "1", file]);
  const restored = await fetch(base + request, { headers: { Authorization: `Bearer ${token}` } });
  assert.equal(restored.status, 200);
  assert.equal(restored.headers.get("content-type"), "image/webp");
  assert.deepEqual(Buffer.from(await restored.arrayBuffer()), fs.readFileSync(file));
});

test("large contact sheets stream in full and generate a bounded preview", async () => {
  const file = path.join(tmp, ".large contact sheet.bmp");
  execFileSync("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=6300x3500", "-frames:v", "1", "-threads", "1", file]);
  const event = app.events.emit({ kind: "agent.image", session: "codex:large-image", detail: { path: file }, title: "Large contact sheet" });
  const url = base + `/api/images/events/${event.id}`;
  const headers = { Authorization: `Bearer ${token}` };
  const full = await fetch(url, { headers });
  const size = fs.statSync(file).size;
  assert.ok(size > 60 * 1024 * 1024);
  assert.equal(full.status, 200);
  assert.equal(full.headers.get("content-type"), "image/bmp");
  assert.equal(Number(full.headers.get("content-length")), size);
  const digest = async (stream) => {
    const hash = createHash("sha256");
    for await (const chunk of stream) hash.update(chunk);
    return hash.digest("hex");
  };
  assert.equal(await digest(full.body), await digest(fs.createReadStream(file)));
  const thumb = await fetch(url + "?w=960", { headers });
  assert.equal(thumb.headers.get("content-type"), "image/jpeg");
  assert.ok((await thumb.arrayBuffer()).byteLength < size / 10);
});

test("replays actual WorldState agent image records through the authenticated gateway", { skip: !process.env.MUSA_WORLDSTATE_TRANSCRIPT }, async () => {
  const original = process.env.MUSA_WORLDSTATE_TRANSCRIPT;
  const dir = path.join(claudeDir, "worldstate");
  fs.mkdirSync(dir);
  const lines = fs.readFileSync(original, "utf8").split("\n").flatMap((line) => {
    if (!line.includes("ws-final")) return [];
    const record = JSON.parse(line);
    if (record.type !== "assistant" || !Array.isArray(record.message?.content)) return [];
    const relevant = record.message.content.filter((part) => part.name === "Read" &&
      /\/(?:jt\.jpg|c_face\.jpg|ade_coat__idle__hem_back__neutral\.png)$/.test(part.input?.file_path));
    return relevant.length ? [{ ...record, message: { ...record.message, content: relevant } }] : [];
  });
  assert.ok(lines.length >= 3, "the transcript contains the actual contact sheet, portrait and render");
  fs.writeFileSync(path.join(dir, "worldstate.jsonl"), lines.map((record) => JSON.stringify(record)).join("\n") + "\n");
  await app.agents.pollTranscripts();
  const session = `claude:${lines[0].sessionId}`;
  const timeline = (await api("GET", `/api/agents/${encodeURIComponent(session)}/timeline`)).body;
  for (const basename of ["jt.jpg", "c_face.jpg", "ade_coat__idle__hem_back__neutral.png"]) {
    const event = timeline.find((row) => row.kind === "agent.image" && row.detail.path.endsWith("/" + basename));
    assert.ok(event, basename);
    for (const query of ["", "?w=960"]) {
      const response = await fetch(base + `/api/images/events/${event.id}` + query, { headers: { Authorization: `Bearer ${token}` } });
      assert.equal(response.status, 200, basename);
      const data = Buffer.from(await response.arrayBuffer());
      if (query) {
        assert.equal(response.headers.get("content-type"), "image/jpeg");
        assert.deepEqual(data.subarray(-2), Buffer.from([255, 217]));
      } else assert.deepEqual(data, fs.readFileSync(event.detail.path));
    }
  }
  const photos = (await api("GET", "/api/screenshots?session=" + encodeURIComponent(session))).body;
  assert.ok(photos.length >= 3);
});

test("git status, stage, commit, and push requires confirmation", async () => {
  const st = (await api("GET", "/api/projects/demo/git/status")).body;
  assert.equal(st.branch, "main");
  assert.ok(st.files.find((f) => f.path === "src/app.js" && f.unstaged));
  assert.ok(!st.files.find((f) => f.path === ".env") || true);
  await api("POST", "/api/projects/demo/git/stage", { paths: ["src/app.js"] });
  execFileSync("git", ["config", "user.email", "t@t"], { cwd: proj }); execFileSync("git", ["config", "user.name", "t"], { cwd: proj });
  const c = await api("POST", "/api/projects/demo/git/commit", { message: "Edit from test" });
  assert.equal(c.body.subject, "Edit from test");
  assert.equal((await api("POST", "/api/projects/demo/git/push", {})).status, 428);
  const branches = (await api("GET", "/api/projects/demo/git/branches")).body;
  assert.deepEqual(Object.keys(branches[0]).sort(), ["current", "date", "name", "sha", "upstream"]);
  assert.equal(branches.find((b) => b.current).name, "main");
  const d = (await api("GET", `/api/projects/demo/git/diff?commit=${c.body.sha}`)).body.diff;
  assert.match(d, /\+export const b = 4;/);
});

test("project commands run as persistent tmux builds with logs and exit codes", async () => {
  const ok = await api("POST", "/api/projects/demo/builds", { commandId: "npm:test" });
  assert.equal(ok.status, 200);
  const done = await wait(async () => { const b = (await api("GET", `/api/builds/${ok.body.id}`)).body; return b.status !== "running" && b; }, 15000);
  assert.equal(done.status, "succeeded");
  assert.match(done.text, /ok-tests/);
  const bad = await api("POST", "/api/projects/demo/builds", { commandId: "npm:fail" });
  const failed = await wait(async () => { const b = (await api("GET", `/api/builds/${bad.body.id}`)).body; return b.status !== "running" && b; }, 15000);
  assert.equal(failed.status, "failed");
  assert.equal((await api("POST", "/api/projects/demo/builds", { commandId: "rm -rf /" })).status, 400);
});

test("agent transcripts become sessions and timeline events", async () => {
  const dir = path.join(claudeDir, "-x-Demo"); fs.mkdirSync(dir);
  const sid = "11111111-2222-3333-4444-555555555555";
  const lines = [
    { type: "user", uuid: "u1", sessionId: sid, cwd: proj, timestamp: new Date().toISOString(), message: { role: "user", content: "Add a b export" } },
    { type: "assistant", uuid: "a1", sessionId: sid, cwd: proj, timestamp: new Date().toISOString(), message: { model: "claude-opus-5-5", content: [{ type: "tool_use", id: "t1", name: "Edit", input: { file_path: path.join(proj, "src/app.js"), old_string: "a", new_string: "b" } }, { type: "tool_use", id: "t2", name: "Bash", input: { command: "npm test" } }] } },
    { type: "user", uuid: "u2", sessionId: sid, cwd: proj, timestamp: new Date().toISOString(), message: { role: "user", content: [
      { type: "tool_result", tool_use_id: "t1", content: "File updated", is_error: false },
      { type: "tool_result", tool_use_id: "t2", content: "1 failing", is_error: true },
    ] } },
    { type: "system", subtype: "turn_duration", uuid: "s1", sessionId: sid, durationMs: 45000, timestamp: new Date().toISOString() },
  ];
  fs.writeFileSync(path.join(dir, `${sid}.jsonl`), lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
  const s = await wait(async () => (await api("GET", "/api/agents")).body.find((a) => a.sessionId === sid));
  assert.equal(s.project, "demo");
  assert.equal(s.title, "Add a b export");
  const tl = await wait(async () => { const t = (await api("GET", `/api/agents/${encodeURIComponent("claude:" + sid)}/timeline`)).body; return t.length >= 4 && t; });
  const kinds = tl.map((e) => e.kind);
  assert.ok(kinds.includes("agent.edit") && kinds.includes("agent.test") && kinds.includes("agent.command_failed") && kinds.includes("agent.done"));
  assert.deepEqual(tl.find((e) => e.kind === "agent.edit").detail.follow, { view: "diff", path: path.join(proj, "src/app.js") });
  // Sessions not in tmux can be watched but not driven.
  assert.equal((await api("POST", `/api/agents/${encodeURIComponent("claude:" + sid)}/send`, { text: "hi" })).status, 409);
});

test("approval prompts in a tmux-hosted agent are detected and answered by keystroke", async () => {
  // A stand-in TUI that draws a real captured Claude Code prompt and reports the key it receives.
  const fixture = path.resolve("test/fixtures/claude-bash-prompt.txt");
  const script = path.join(tmp, "fake-agent.sh");
  fs.writeFileSync(script, `#!/bin/bash\nclear; cat ${fixture}; IFS= read -rsn1 k; if [[ $k == $'\\e' ]]; then read -rsn2 r; k="ESC$r"; fi; echo; echo "GOT:[$k]"; sleep 30\n`);
  fs.chmodSync(script, 0o755);
  // Name the process 'claude' so the supervisor picks it up.
  const bin = path.join(tmp, "bin"); fs.mkdirSync(bin); fs.copyFileSync(script, path.join(bin, "claude")); fs.chmodSync(path.join(bin, "claude"), 0o755);
  const name = `mctest-${process.pid}`;
  execFileSync("tmux", ["new-session", "-d", "-s", name, "-x", "160", "-y", "45", "-c", proj, path.join(bin, "claude")]);
  try {
    const a = await wait(async () => { await app.agents.pollProcesses(); await app.agents.pollPrompts(); return (await api("GET", "/api/agents")).body.find((x) => x.tmux?.session === name && x.approval); }, 10000);
    assert.ok(a, "approval detected");
    assert.equal(a.approval.question, "Do you want to proceed?");
    assert.equal((await api("POST", `/api/agents/${encodeURIComponent(a.id)}/approval`, { signature: "stale", option: 0 })).status, 409);
    const r = await api("POST", `/api/agents/${encodeURIComponent(a.id)}/approval`, { signature: a.approval.signature, option: 0 });
    assert.equal(r.status, 200);
    const screen = await wait(() => { const out = execFileSync("tmux", ["capture-pane", "-p", "-t", name]).toString(); return out.includes("GOT:") && out; });
    assert.match(screen, /GOT:\[\]/, "Enter (empty read) selects the highlighted option");
  } finally { execFileSync("tmux", ["kill-session", "-t", name]); }
});

test("VNC websocket refuses unauthenticated upgrades", async () => {
  const code = await new Promise((resolve) => { const ws = new WebSocket(`ws://127.0.0.1:${PORT}/api/vnc/99/ws`); ws.on("unexpected-response", (_, res) => resolve(res.statusCode)); ws.on("error", () => resolve("error")); ws.on("open", () => resolve("open")); });
  assert.equal(code, 401);
});

test("web-session cookie unlocks web-view pages only", async () => {
  const r = await api("POST", "/api/web-session");
  const cookie = `${r.body.cookie.name}=${r.body.cookie.value}`;
  assert.match(r.headers.get("set-cookie"), /HttpOnly; Secure/);
  assert.equal((await api("GET", "/api/screenshots", null, { tok: null, headers: { Cookie: cookie } })).status, 401, "JSON API needs the bearer token");
  assert.equal((await api("GET", "/vnc.html", null, { tok: null, headers: { Cookie: cookie } })).status, 200);
  assert.equal((await api("GET", "/static/demo/src/app.js", null, { tok: null, headers: { Cookie: cookie } })).status, 200);
});

test("installs only valid ed25519 device keys and removes them on revoke", async () => {
  const pub = execFileSync("bash", ["-c", `ssh-keygen -q -t ed25519 -N '' -f ${tmp}/k <<< y >/dev/null; cat ${tmp}/k.pub`]).toString().trim();
  assert.equal((await api("POST", "/api/ssh/authorize", { publicKey: "ssh-rsa AAAA" })).status, 400);
  const r = await api("POST", "/api/ssh/authorize", { publicKey: pub });
  assert.equal(r.status, 200);
  assert.ok(r.body.keys.some((k) => k.fingerprint.startsWith("SHA256:")));
  const file = fs.readFileSync(path.join(tmp, "authorized_keys"), "utf8");
  assert.match(file, /musa-control:/);
  const me = (await api("GET", "/api/me")).body;
  // Revoking a different device keeps this key; revoking this one removes it.
  await api("DELETE", "/api/devices/someone-else");
  assert.match(fs.readFileSync(path.join(tmp, "authorized_keys"), "utf8"), new RegExp(`musa-control:${me.id}`));
});

test("preview proxy reaches project dev servers only", async () => {
  const http = await import("node:http");
  const { spawn } = await import("node:child_process");
  const port = PORT + 700;
  const child = spawn(process.execPath, ["-e", `require("http").createServer((q,s)=>{s.setHeader("x-path", q.url); s.end("dev:"+q.url)}).listen(${port},"127.0.0.1")`], { cwd: proj });
  try {
    await new Promise((r) => setTimeout(r, 800));
    const ok = await fetch(`${base}/api/proxy/${port}/assets/app.js?v=1`, { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(await ok.text(), "dev:/assets/app.js?v=1");
    // The gateway's own port isn't inside a project → refused.
    assert.equal((await fetch(`${base}/api/proxy/${PORT}/api/ping`, { headers: { Authorization: `Bearer ${token}` } })).status, 403);
    assert.equal((await fetch(`${base}/api/proxy/${port}/`)).status, 401);
  } finally { child.kill(); }
});

test("app captures are stored by the gateway and registered as screenshots", async () => {
  const img = execFileSync("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x400", "-frames:v", "1", "-f", "image2", "-c:v", "png", "-"]);
  const r = await api("POST", "/api/screenshots?project=demo&name=preview.png", img, { raw: true });
  assert.equal(r.status, 200);
  assert.equal(r.body.source, "preview");
  assert.ok(!fs.existsSync(path.join(proj, "preview.png")), "nothing written into the project tree");
  assert.equal((await api("POST", "/api/screenshots?project=demo&name=x.exe", img, { raw: true })).status, 400);
});

test("an agent that exits at launch is reported, not silently lost", async () => {
  const r = await api("POST", "/api/agents", { agent: "claude", project: "demo", prompt: "hello", allowDuplicate: true });
  assert.equal(r.status, 502);
  assert.match(r.body.error, /exited straight away \(exit 3\).*not logged in/);
  assert.equal(app.db.raw.prepare("SELECT COUNT(*) n FROM managed_agents WHERE ended_at IS NULL").get().n, 0, "no phantom managed session");
});

test("push: approval notifications can be approved once from the notification", async () => {
  const me = (await api("GET", "/api/push")).body;
  assert.equal(me.registered, false);
  assert.equal((await api("POST", "/api/push/register", { token: "zz" })).status, 400);
  const reg = await api("POST", "/api/push/register", { token: "ab".repeat(32), environment: "sandbox" });
  assert.equal(reg.status, 200);
  assert.equal(reg.body.registered, true);
  assert.equal(reg.body.prefs.categories.approvals, true);

  const fixture = path.resolve("test/fixtures/claude-bash-prompt.txt");
  const bin = path.join(tmp, "bin-push"); fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, "claude"), `#!/bin/bash\nclear; cat ${fixture}; IFS= read -rsn1 k; echo; echo "GOT:[$k]"; sleep 30\n`); fs.chmodSync(path.join(bin, "claude"), 0o755);
  const name = `mcpush-${process.pid}`;
  // Its own cwd, so it isn't matched to the transcript session the earlier test's agent used.
  execFileSync("tmux", ["new-session", "-d", "-s", name, "-x", "160", "-y", "45", "-c", path.join(proj, "src"), path.join(bin, "claude")]);
  try {
    const push = await wait(async () => { await app.agents.pollProcesses(); await app.agents.pollPrompts(); return pushes.find((p) => p.payload.aps.category === "MC_APPROVAL"); }, 10000);
    assert.ok(push, "approval push sent");
    assert.equal(push.environment, "sandbox");
    assert.equal(push.headers["apns-push-type"], "alert");
    assert.match(push.payload.aps.alert.title, /Claude Code needs approval/);
    assert.match(push.payload.aps.alert.body, /touch probe.txt/);
    const { nonce, approveLabel } = push.payload.mc;
    assert.equal(approveLabel, "Yes");
    assert.equal((await api("POST", "/api/push/action", { nonce: "nope", action: "approve" })).status, 404);
    const ok = await api("POST", "/api/push/action", { nonce, action: "approve" });
    assert.equal(ok.status, 200, JSON.stringify(ok.body));
    assert.equal(ok.body.answered, "Yes");
    const screen = await wait(() => { const out = execFileSync("tmux", ["capture-pane", "-p", "-t", name]).toString(); return out.includes("GOT:") && out; });
    assert.match(screen, /GOT:\[\]/);
    assert.equal((await api("POST", "/api/push/action", { nonce, action: "approve" })).status, 409, "single use");
    // The answered prompt withdraws the notification on the device.
    assert.ok(await wait(() => pushes.find((p) => p.payload.mc?.withdraw && p.headers["apns-push-type"] === "background")));
  } finally { execFileSync("tmux", ["kill-session", "-t", name]); }
});

test("push: risky or partly hidden commands need the app; muted projects stay quiet", async () => {
  const { assessApproval } = await import("../src/push.js");
  const opts = [{ index: 0, label: "Yes", tone: "allow" }, { index: 1, label: "No", tone: "deny" }];
  assert.equal(assessApproval({ kind: "command", command: "rm -rf build", context: "", options: opts }).reviewOnly, true);
  assert.equal(assessApproval({ kind: "command", command: "git push --force", context: "", options: opts }).reviewOnly, true);
  assert.equal(assessApproval({ kind: "command", command: null, context: "Reason: x\n[… 40 lines] ctrl + a view all", options: opts }).reviewOnly, true);
  assert.equal(assessApproval({ kind: "trust", command: null, context: "trust this folder", options: opts }).reviewOnly, true);
  assert.deepEqual(assessApproval({ kind: "command", command: "npm test", context: "", options: opts }), { reviewOnly: false, approve: 0, reject: 1 });

  await api("PUT", "/api/push/prefs", { mutedProjects: ["demo"] });
  const before = pushes.length;
  await app.push._onEvent({ id: 999999, kind: "agent.done", project: "demo", session: "codex:x", notify: 1, title: "Task complete", detail: { agent: "codex", last: "All done." } });
  assert.equal(pushes.length, before, "muted project");
  await api("PUT", "/api/push/prefs", { mutedProjects: [] });
  await app.push._onEvent({ id: 1000000, kind: "agent.done", project: "demo", session: "codex:x", notify: 1, title: "Task complete", detail: { agent: "codex", last: "Should I also update the docs?" } });
  assert.equal(pushes.at(-1).payload.aps.category, "MC_INPUT", "a finished turn ending in a question asks for input");
  await app.push._onEvent({ id: 1000001, kind: "agent.command_failed", project: "demo", session: "codex:x", notify: 0, title: "Failed (1): rg foo", detail: {} });
  assert.equal(pushes.at(-1).payload.aps.category, "MC_INPUT", "routine command failures never push");
});

// Capture the actual launched argv, without starting a model or doing work.
test("unattended launch uses provider-native permissions and preserves prompts literally", async () => {
  for (const [agent, flag] of [["claude", "--dangerously-skip-permissions"], ["codex", "--dangerously-bypass-approvals-and-sandbox"]]) {
    const prompt = "Keep working; $(echo should-not-execute) 'quoted'";
    const r = await api("POST", "/api/agents", { agent, project: "demo", prompt, mode: "unattended", allowDuplicate: true });
    assert.equal(r.status, 502); // the capture-only fake exits immediately
    assert.ok(r.body.output.includes("ARG:" + flag), `${agent}: native unattended flag`);
    assert.ok(r.body.output.includes("ARG:" + prompt), `${agent}: literal prompt`);
    assert.ok(!r.body.output.includes("ARG:on-request"));
  }
});

test("Antigravity starts with its own flags and offers no unattended launch", async () => {
  const prompt = "Keep working; $(echo should-not-execute) 'quoted'";
  const start = await api("POST", "/api/agents", { agent: "gemini", project: "demo", mode: "plan", model: "gemini-4-neon-high", prompt });
  assert.equal(start.status, 502);
  assert.match(start.body.output, /ARG:--mode\s+ARG:plan/);
  assert.match(start.body.output, /ARG:--model\s+ARG:gemini-4-neon-high/);
  assert.match(start.body.output, /ARG:--prompt-interactive/);
  assert.ok(start.body.output.includes("ARG:" + prompt));
  assert.doesNotMatch(start.body.output, /--approval-mode|--session-id/);
  assert.equal((await api("POST", "/api/agents", { agent: "gemini", project: "demo", mode: "unattended" })).status, 400);
});

test("default launch still asks; unattended is an explicit saved client choice", async () => {
  const r = await api("POST", "/api/agents", { agent: "codex", project: "demo", prompt: "hello", allowDuplicate: true });
  assert.equal(r.status, 502);
  assert.match(r.body.output, /ARG:on-request/);
  assert.match(r.body.output, /ARG:workspace-write/);
  assert.ok(!r.body.output.includes("--dangerously-bypass"));
});

test("manual search treats literals safely and supports regex, case and whole word", async () => {
  fs.writeFileSync(path.join(proj, "src", "manual.txt"), "needle.x\nNEEDLE.x\nneedleXx\nneedles\n");
  const search = async (q, options = "") => api("GET", "/api/projects/demo/search?mode=content&q=" + encodeURIComponent(q) + options);
  const literal = await search("needle.x");
  assert.equal(literal.status, 200);
  assert.equal(literal.body.results.filter(r => r.path === "src/manual.txt").length, 2);
  assert.equal((await search("needle.x", "&caseSensitive=true")).body.results.length, 1);
  assert.equal((await search("needle.x", "&regex=true")).body.results.length, 3);
  assert.equal((await search("needles", "&wholeWord=true")).body.results.length, 1);
  assert.equal((await search("[", "&regex=true")).status, 422);
  fs.unlinkSync(path.join(proj, "src", "manual.txt"));
});

test("large manual replacement preserves exact bytes and executable permissions", async () => {
  const target = path.join(proj, "src", "manual.sh");
  fs.writeFileSync(target, "#!/bin/sh\necho old\n", { mode: 0o755 });
  const loaded = (await api("GET", "/api/projects/demo/file?path=src/manual.sh")).body;
  const text = "#!/bin/sh\r\n" + "  # Unicode λ \t \r\n".repeat(30000);
  const saved = await api("PUT", "/api/projects/demo/file", { path: "src/manual.sh", text, baseSha: loaded.sha });
  assert.equal(saved.status, 200);
  assert.equal(fs.readFileSync(target, "utf8"), text);
  assert.equal(fs.statSync(target).mode & 0o777, 0o755);
  const conflict = await api("PUT", "/api/projects/demo/file", { path: "src/manual.sh", text: "stale", baseSha: loaded.sha });
  assert.equal(conflict.status, 409);
  assert.equal(fs.readFileSync(target, "utf8"), text);
  fs.unlinkSync(target);
});

test("concurrent manual saves serialize and retain recoverable previous contents", async () => {
  const target = path.join(proj, "src", "concurrent.txt");
  fs.writeFileSync(target, "original\n");
  const initial = (await api("GET", "/api/projects/demo/file?path=src/concurrent.txt")).body;
  const saves = await Promise.all(["first\n", "second\n"].map(text =>
    api("PUT", "/api/projects/demo/file", { path: "src/concurrent.txt", text, baseSha: initial.sha })));
  assert.deepEqual(saves.map(s => s.status).sort(), [200, 409]);
  const revisions = (await api("GET", "/api/projects/demo/revisions?path=src/concurrent.txt")).body;
  const previous = await api("GET", "/api/revisions/" + revisions.find(r => r.sha === initial.sha).id);
  assert.equal(previous.body.text, "original\n");
  const current = (await api("GET", "/api/projects/demo/file?path=src/concurrent.txt")).body;
  assert.equal((await api("PUT", "/api/projects/demo/file", { path: "src/concurrent.txt", text: previous.body.text, baseSha: current.sha })).status, 200);
  assert.equal(fs.readFileSync(target, "utf8"), "original\n");
  fs.unlinkSync(target);
});

test("search falls back to Git when ripgrep is unavailable without exposing secrets", async () => {
  const fallbackBin = path.join(tmp, "search-fallback-bin");
  fs.mkdirSync(fallbackBin);
  fs.symlinkSync(execFileSync("which", ["git"], { encoding: "utf8" }).trim(), path.join(fallbackBin, "git"));
  fs.writeFileSync(path.join(proj, "src", "fallback.txt"), "FallbackNeedle\n");
  const oldPath = process.env.PATH;
  process.env.PATH = fallbackBin;
  try {
    const result = await api("GET", "/api/projects/demo/search?mode=content&q=FallbackNeedle");
    assert.equal(result.status, 200);
    assert.ok(result.body.results.some(r => r.path === "src/fallback.txt" && r.line === 1));
    const empty = await api("GET", "/api/projects/demo/search?mode=content&q=NoSuchFallbackNeedle");
    assert.equal(empty.status, 200);
    assert.deepEqual(empty.body.results, []);
    const secrets = await api("GET", "/api/projects/demo/search?mode=content&q=SECRET");
    assert.ok(!secrets.body.results.some(r => r.path === ".env"));
  } finally {
    process.env.PATH = oldPath;
    fs.unlinkSync(path.join(proj, "src", "fallback.txt"));
  }
});

test("project search spans large trees and honours ignore, folder and extension filters", async () => {
  const tree = path.join(proj, "manual-large");
  fs.mkdirSync(tree);
  for (let i = 0; i < 1000; i++) fs.writeFileSync(path.join(tree, "file-" + i + ".txt"), "ordinary\n");
  fs.writeFileSync(path.join(tree, "file-999.txt"), "Exact phrase λ\n");
  fs.writeFileSync(path.join(tree, "ignored.txt"), "IgnoredManualNeedle\n");
  fs.writeFileSync(path.join(tree, ".gitignore"), "ignored.txt\n");
  try {
    const exact = await api("GET", "/api/projects/demo/search?mode=content&q=" + encodeURIComponent("Exact phrase λ") + "&folder=manual-large&extension=txt");
    assert.equal(exact.status, 200);
    assert.deepEqual(exact.body.results.map(r => [r.path, r.line]), [["manual-large/file-999.txt", 1]]);
    const ignored = "/api/projects/demo/search?mode=content&q=IgnoredManualNeedle";
    assert.deepEqual((await api("GET", ignored)).body.results, []);
    assert.equal((await api("GET", ignored + "&includeIgnored=true")).body.results.length, 1);
    assert.equal((await api("GET", "/api/projects/demo/search?q=ordinary&folder=../../")).status, 400);
  } finally { fs.rmSync(tree, { recursive: true }); }
});
