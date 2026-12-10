import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import bcrypt from "bcryptjs";
import { createServer } from "../src/server.js";

function makeFakeBin(dir, name, jsBody) {
  const file = path.join(dir, name);
  fs.writeFileSync(file, `#!/usr/bin/env node\n${jsBody}\n`, { mode: 0o755 });
  return file;
}

async function setupServer() {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "mc-struct-"));
  const projDir = path.join(tmp, "projects", "demo");
  const binDir = path.join(tmp, "bin");
  fs.mkdirSync(projDir, { recursive: true });
  fs.writeFileSync(path.join(projDir, "package.json"), JSON.stringify({ name: "demo", version: "1.0.0" }));
  fs.mkdirSync(binDir, { recursive: true });
  const hashFile = path.join(tmp, "pass.hash");
  fs.writeFileSync(hashFile, bcrypt.hashSync("secret-pw", 4));

  // Mock Claude Code stream-json binary
  const claudeBin = makeFakeBin(binDir, "claude", `
    const readline = require("node:readline");
    const rl = readline.createInterface({ input: process.stdin });
    const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
    rl.on("line", (line) => {
      const m = JSON.parse(line);
      if (m.type === "control_request" && m.request?.subtype === "initialize") {
        send({ type: "control_response", response: { subtype: "success", request_id: m.request_id, response: {} } });
      } else if (m.type === "control_request" && m.request?.subtype === "interrupt") {
        send({ type: "result", is_error: false, duration_ms: 100, result: "interrupted" });
      } else if (m.type === "user") {
        const hasImg = Array.isArray(m.message?.content) && m.message.content.some((c) => c.type === "image");
        send({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: "Working " } } });
        send({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: "now." } } });
        send({ type: "assistant", uuid: "u1", message: { model: "claude-sonnet-4-6", content: [
          { type: "text", text: hasImg ? "Saw image and working now." : "Working now." },
          { type: "tool_use", id: "t1", name: "Edit", input: { file_path: ${JSON.stringify(path.join(projDir, "app.js"))}, old_string: "const a = 1;", new_string: "const a = 2;" } },
          { type: "tool_use", id: "t2", name: "Bash", input: { command: "git status", description: "Check git status" } },
        ] } });
        send({ type: "control_request", request_id: "req_1", request: { subtype: "can_use_tool", tool_name: "Bash", input: { command: "npm test" }, description: "Run tests" } });
      } else if (m.type === "control_response" && m.response?.request_id === "req_1") {
        send({ type: "user", message: { role: "user", content: [
          { type: "tool_result", tool_use_id: "t1", content: "File updated", is_error: false },
          { type: "tool_result", tool_use_id: "t2", content: "On branch main", is_error: false },
        ] } });
        send({ type: "result", is_error: false, duration_ms: 1200, result: "All done!" });
      }
    });
  `);

  // Mock Codex app-server binary
  const codexBin = makeFakeBin(binDir, "codex", `
    const readline = require("node:readline");
    const rl = readline.createInterface({ input: process.stdin });
    const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
    rl.on("line", (line) => {
      const m = JSON.parse(line);
      if (m.method === "initialize") {
        // A dev server the agent backgrounds: its shell exits at once, so the
        // sleep reparents out of the agent's process tree (like nohup ... &).
        require("node:child_process").execSync("sh -c 'sleep 300 >/dev/null 2>&1 & echo $! > " + ${JSON.stringify(path.join(tmp, "orphan.pid"))} + "'");
        send({ jsonrpc: "2.0", id: m.id, result: { serverInfo: { name: "codex" } } });
      }
      else if (m.method === "thread/start") send({ jsonrpc: "2.0", id: m.id, result: { thread: { id: "thr_demo_1" } } });
      else if (m.method === "turn/start") {
        send({ jsonrpc: "2.0", id: m.id, result: { turn: { id: "turn_1" } } });
        send({ jsonrpc: "2.0", method: "turn/started", params: { turn: { id: "turn_1" } } });
        send({ jsonrpc: "2.0", method: "item/agentMessage/delta", params: { delta: "Hello from Codex" } });
        send({ jsonrpc: "2.0", method: "item/commandExecution/outputDelta", params: { itemId: "cmd_1", delta: "PASS 1/1\\n" } });
        send({ jsonrpc: "2.0", id: 99, method: "item/commandExecution/requestApproval", params: { command: ["npm", "test"], reason: "Run suite" } });
      } else if (m.id === 99 && m.result) {
        send({ jsonrpc: "2.0", method: "item/completed", params: { item: { type: "agentMessage", id: "am_1", text: "Hello from Codex" } } });
        send({ jsonrpc: "2.0", method: "item/completed", params: { item: { type: "fileChange", id: "fc_1", changes: [{ path: ${JSON.stringify(path.join(projDir, "index.ts"))}, kind: "update", diff: "@@ -1 +1 @@\\n-a\\n+b" }] } } });
        send({ jsonrpc: "2.0", method: "turn/completed", params: { turn: { id: "turn_1", status: "completed" } } });
      }
    });
  `);

  // Mock Antigravity ACP binary
  const agyBin = makeFakeBin(binDir, "agy", `
    const readline = require("node:readline");
    const rl = readline.createInterface({ input: process.stdin });
    const send = (o) => process.stdout.write(JSON.stringify(o) + "\\n");
    rl.on("line", (line) => {
      const m = JSON.parse(line);
      if (m.method === "initialize") send({ jsonrpc: "2.0", id: m.id, result: { protocolVersion: 1 } });
      else if (m.method === "session/new") send({ jsonrpc: "2.0", id: m.id, result: { sessionId: "agy_sess_1" } });
      else if (m.method === "session/set_model" || m.method === "session/set_mode") send({ jsonrpc: "2.0", id: m.id, result: {} });
      else if (m.method === "session/prompt") {
        send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "agy_sess_1", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "Gemini structured reply." } } } });
        send({ jsonrpc: "2.0", id: 77, method: "session/request_permission", params: { toolCall: { title: "Run build" }, options: [{ optionId: "allow_once", name: "Allow once", kind: "allow_once" }, { optionId: "reject_once", name: "Reject", kind: "reject_once" }] } });
        global.__promptId = m.id;
      } else if (m.id === 77 && m.result) {
        send({ jsonrpc: "2.0", id: global.__promptId, result: { stopReason: "end_turn" } });
      }
    });
  `);

  const app = createServer({
    port: 0,
    host: "127.0.0.1",
    dataDir: path.join(tmp, "data"),
    passwordHashFile: hashFile,
    roots: [{ path: path.join(tmp, "projects"), depth: 1, requireGit: false }],
    extra: [],
    exclude: [],
    claudeProjectsDir: path.join(tmp, "claude"),
    codexSessionsDir: path.join(tmp, "codex"),
    geminiDir: path.join(tmp, "gemini"),
    claudeBinary: claudeBin,
    codexBinary: codexBin,
    antigravityBinary: agyBin,
    services: [],
  });
  const addr = await app.start();
  const base = `http://127.0.0.1:${addr.port}`;
  const pairRes = await fetch(`${base}/api/pair`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ password: "secret-pw", deviceName: "Test iPad" }),
  });
  const { token } = await pairRes.json();
  const api = async (method, p, body) => {
    const r = await fetch(`${base}${p}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    return { status: r.status, body: await r.json().catch(() => null) };
  };
  return { app, tmp, projDir, base, token, api };
}

async function waitFor(fn, ms = 4000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const v = await fn();
    if (v) return v;
    await new Promise((r) => setTimeout(r, 40));
  }
  throw new Error("Timed out waiting for condition");
}

test("structured Claude runner streams deltas, diffs, git ops, approvals, rename/archive, and image attachments", async () => {
  const { app, tmp, projDir, api } = await setupServer();
  try {
    // 1x1 PNG attachment
    const pngPath = path.join(projDir, "shot.png");
    fs.writeFileSync(pngPath, Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aN9cAAAAASUVORK5CYII=", "base64"));

    const models = await api("GET", "/api/providers/models");
    assert.equal(models.status, 200);
    assert.ok(models.body.claude.models.length >= 2);

    const launch = await api("POST", "/api/agents", {
      agent: "claude", project: "demo", prompt: "Inspect screenshot",
      runtime: "structured", model: "sonnet", effort: "high",
      attachments: [{ path: pngPath }],
    });
    assert.equal(launch.status, 200);
    assert.equal(launch.body.runtime, "structured");
    const key = launch.body.sessionKey;

    // Wait for approval request
    const waiting = await waitFor(async () => {
      const a = (await api("GET", `/api/agents/${encodeURIComponent(key)}`)).body;
      return a?.approval ? a : null;
    });
    assert.equal(waiting.status, "approval");
    assert.equal(waiting.runtime, "structured");

    // Queue a follow-up while waiting
    const qRes = await api("POST", `/api/agents/${encodeURIComponent(key)}/queue`, { text: "Queued follow-up" });
    assert.equal(qRes.status, 200);
    assert.equal(qRes.body.queued.length, 1);
    const qid = qRes.body.queued[0].id;
    const delQ = await api("DELETE", `/api/agents/${encodeURIComponent(key)}/queue/${qid}`);
    assert.equal(delQ.status, 200);
    assert.equal(delQ.body.queued.length, 0);

    // Answer approval
    const ans = await api("POST", `/api/agents/${encodeURIComponent(key)}/approval`, { signature: waiting.approval.signature, option: 0 });
    assert.equal(ans.status, 200);

    // Wait for turn completion
    const tl = await waitFor(async () => {
      const t = (await api("GET", `/api/agents/${encodeURIComponent(key)}/timeline`)).body;
      return t.some((e) => e.kind === "agent.done") ? t : null;
    });
    assert.ok(tl.some((e) => e.kind === "agent.message" && e.detail.text.includes("Saw image")));
    assert.ok(tl.some((e) => e.kind === "agent.edit" && e.detail.diff?.includes("-const a = 1;")));
    assert.ok(tl.some((e) => e.kind === "agent.git" && e.detail.command === "git status"));

    // Rename & archive via PATCH
    const patched = await api("PATCH", `/api/agents/${encodeURIComponent(key)}`, { title: "Screenshot Bugfix", archived: true });
    assert.equal(patched.status, 200);
    assert.equal(patched.body.title, "Screenshot Bugfix");
    assert.equal(patched.body.archived, true);

    const activeOnly = await api("GET", "/api/agents?archived=0");
    assert.ok(!activeOnly.body.some((a) => a.id === key));

    await api("POST", `/api/agents/${encodeURIComponent(key)}/end`, { confirm: true });
  } finally {
    await app.stop();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test("structured Codex app-server and Antigravity ACP runners handle approvals and completion", async () => {
  const { app, tmp, api } = await setupServer();
  try {
    // Codex
    const cx = await api("POST", "/api/agents", { agent: "codex", project: "demo", prompt: "Fix index", runtime: "structured", effort: "high" });
    assert.equal(cx.status, 200);
    const cxKey = cx.body.sessionKey;
    const cxWait = await waitFor(async () => {
      const a = (await api("GET", `/api/agents/${encodeURIComponent(cxKey)}`)).body;
      return a?.approval ? a : null;
    });
    await api("POST", `/api/agents/${encodeURIComponent(cxKey)}/approval`, { signature: cxWait.approval.signature, option: 0 });
    const cxTl = await waitFor(async () => {
      const t = (await api("GET", `/api/agents/${encodeURIComponent(cxKey)}/timeline`)).body;
      return t.some((e) => e.kind === "agent.done") ? t : null;
    });
    assert.ok(cxTl.some((e) => e.kind === "agent.message" && e.detail.text === "Hello from Codex"));
    assert.ok(cxTl.some((e) => e.kind === "agent.edit" && e.detail.diff?.includes("+b") && e.detail.follow?.view === "diff"));
    const cxEnd = await api("POST", `/api/agents/${encodeURIComponent(cxKey)}/end`, { confirm: true });
    assert.equal(cxEnd.status, 200);
    assert.equal(cxEnd.body.terminated, true);
    assert.equal(cxEnd.body.verified, true);
    if (process.platform === "linux") {
      const orphan = Number(fs.readFileSync(path.join(tmp, "orphan.pid"), "utf8"));
      let alive = true;
      try { process.kill(orphan, 0); } catch { alive = false; }
      if (alive) try { process.kill(orphan, "SIGKILL"); } catch {}
      assert.equal(alive, false, "a child that left the process tree is still running after the session ended");
    }
    // Ending an already-stopped session cleanly confirms no process remains
    const cxEndAgain = await api("POST", `/api/agents/${encodeURIComponent(cxKey)}/end`, { confirm: true });
    assert.equal(cxEndAgain.status, 200);
    assert.equal(cxEndAgain.body.alreadyStopped, true);

    // Antigravity ACP
    const ag = await api("POST", "/api/agents", { agent: "gemini", project: "demo", prompt: "Build scene", runtime: "structured", model: "gemini-4-neon-high" });
    assert.equal(ag.status, 200);
    const agKey = ag.body.sessionKey;
    const agWait = await waitFor(async () => {
      const a = (await api("GET", `/api/agents/${encodeURIComponent(agKey)}`)).body;
      return a?.approval ? a : null;
    });
    await api("POST", `/api/agents/${encodeURIComponent(agKey)}/approval`, { signature: agWait.approval.signature, option: 0 });
    const agTl = await waitFor(async () => {
      const t = (await api("GET", `/api/agents/${encodeURIComponent(agKey)}/timeline`)).body;
      return t.some((e) => e.kind === "agent.done") ? t : null;
    });
    assert.ok(agTl.some((e) => e.kind === "agent.message" && e.detail.text.includes("Gemini structured reply")));
    const agEnd = await api("POST", `/api/agents/${encodeURIComponent(agKey)}/end`, { confirm: true });
    assert.equal(agEnd.status, 200);
    assert.equal(agEnd.body.terminated, true);
    assert.equal(agEnd.body.verified, true);
  } finally {
    await app.stop();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
