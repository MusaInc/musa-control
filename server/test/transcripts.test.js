import test from "node:test";
import assert from "node:assert/strict";
import { parseClaudeLine, parseCodexLine, parseGeminiLine } from "../src/transcripts.js";

test("transcripts: GUI commands (Blender, browsers, DISPLAY) tag follow.view = vnc", () => {
  const st = {};
  const evs = parseClaudeLine(JSON.stringify({
    type: "assistant", uuid: "u1", timestamp: "2026-11-27T12:00:00Z",
    message: { content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "DISPLAY=:99 blender -b scene.blend -o /tmp/frame_01.png -f 1" } }] }
  }), st);
  assert.equal(evs.length, 1);
  assert.equal(evs[0].kind, "agent.command");
  assert.equal(evs[0].follow?.view, "vnc");
  assert.equal(evs[0].detail?.guiApp, "blender");
});

test("transcripts: Codex and Gemini commands extract generated render/chart images", () => {
  const codexEvs = parseCodexLine(JSON.stringify({
    type: "event_msg", timestamp: "2026-11-27T12:01:00Z", ordinal: 1,
    payload: {
      type: "item_completed",
      item: {
        id: "cmd1", type: "CommandExecution",
        command: ["bash", "-lc", "python3 plot.py"],
        exit_code: 0,
        aggregated_output: "Saved plot to /home/abdul/proj/out/chart.png and /home/abdul/proj/out/contact_sheet.jpg\n",
      }
    }
  }), {});
  assert.deepEqual(codexEvs.map((e) => e.kind), ["agent.command", "agent.image", "agent.image"]);
  assert.equal(codexEvs[1].detail.path, "/home/abdul/proj/out/chart.png");
  assert.equal(codexEvs[2].detail.path, "/home/abdul/proj/out/contact_sheet.jpg");

  const geminiEvs = parseGeminiLine(JSON.stringify({
    id: "g1", type: "gemini", timestamp: "2026-11-27T12:02:00Z", content: "",
    toolCalls: [
      { id: "tc1", name: "run_shell_command", args: { command: "blender -b -P render.py" }, status: "success", resultDisplay: "Rendered /tmp/preview.webp\nExit Code: 0" },
      { id: "tc2", name: "read_file", args: { file_path: "/home/abdul/proj/main.py" }, status: "success" }
    ]
  }), {});
  assert.deepEqual(geminiEvs.map((e) => e.kind), ["agent.command", "agent.image", "agent.read"]);
  assert.equal(geminiEvs[0].follow?.view, "vnc");
  assert.equal(geminiEvs[1].detail.path, "/tmp/preview.webp");
  assert.equal(geminiEvs[2].detail.path, "/home/abdul/proj/main.py");
});

test("images preserve shell working directories, hidden paths, spaces and provider tool paths", () => {
  const state = {};
  const tool = { type: "tool_use", id: "c1", name: "Bash", input: { command: "cd ~/.cache/ws-final && render --out './contact sheet.png'" } };
  parseClaudeLine(JSON.stringify({ type: "assistant", cwd: "/workspace/Game", message: { content: [tool] } }), state);
  const claude = parseClaudeLine(JSON.stringify({ type: "user", message: {
    content: [{ type: "tool_result", tool_use_id: "c1", content: "Rendered './contact sheet.png' and /opt/game/render.webp" }],
  } }), state).filter((event) => event.kind === "agent.image");
  assert.deepEqual(claude.map((event) => event.detail.path), ["./contact sheet.png", "/opt/game/render.webp"]);
  assert.match(claude[0].detail.cwd, /\/\.cache\/ws-final$/);
  assert.equal(claude[0].detail.commandRef, "c1");

  const printed = parseGeminiLine(JSON.stringify({
    id: "g-print", type: "gemini", toolCalls: [{ id: "p", name: "run_shell_command", args: { command: "render" },
      status: "success", resultDisplay: "Saved image to /tmp/scene/contact sheet.jpg" }],
  }), {});
  assert.equal(printed.find((event) => event.kind === "agent.image").detail.path, "/tmp/scene/contact sheet.jpg");

  const codexState = {};
  parseCodexLine(JSON.stringify({ type: "session_meta", payload: { cwd: "/workspace/Game" } }), codexState);
  const [codex] = parseCodexLine(JSON.stringify({ type: "response_item", payload: {
    type: "function_call", name: "view_image", call_id: "v1", arguments: JSON.stringify({ path: "file:///tmp/first%20frame.png" }),
  } }), codexState);
  assert.equal(codex.detail.path, "/tmp/first frame.png");
  assert.equal(codex.detail.cwd, "/workspace/Game");

  const gemini = parseGeminiLine(JSON.stringify({
    id: "g1", type: "gemini", toolCalls: [
      { id: "1", name: "read_file", args: { absolute_path: "~/.cache/ws-final/jt.jpg" }, status: "success" },
      { id: "2", name: "run_shell_command", args: { command: "render", dir_path: "out" }, status: "success",
        result: [{ functionResponse: { response: { output: "Saved: .hidden/a.avif" } } }] },
    ],
  }), { cwd: "/workspace/Game" }).filter((event) => event.kind === "agent.image");
  assert.deepEqual(gemini.map((event) => event.detail.path), ["~/.cache/ws-final/jt.jpg", ".hidden/a.avif"]);
  assert.equal(gemini[1].detail.cwd, "/workspace/Game/out");
});

test("transcripts: web fetches and browser navigations carry the real URL for the Browser app", () => {
  const line = (name, input) => JSON.stringify({
    type: "assistant", uuid: `u-${name}`, timestamp: "2026-12-03T12:00:00Z",
    message: { content: [{ type: "tool_use", id: `t-${name}`, name, input }] },
  });
  const fetch = parseClaudeLine(line("WebFetch", { url: "https://developer.apple.com/documentation/swiftui", prompt: "summarise" }), {});
  assert.deepEqual(fetch[0].follow, { view: "web", url: "https://developer.apple.com/documentation/swiftui" });
  const nav = parseClaudeLine(line("mcp__playwright__browser_navigate", { url: "http://localhost:5173/" }), {});
  assert.deepEqual(nav[0].follow, { view: "web", url: "http://localhost:5173/" });
  const search = parseClaudeLine(line("WebSearch", { query: "swiftui window drag performance" }), {});
  assert.deepEqual(search[0].follow, { view: "web", query: "swiftui window drag performance" });
  // Browser tools without a URL still go to the remote desktop; non-http URLs are never shown.
  assert.equal(parseClaudeLine(line("mcp__playwright__browser_click", { element: "Submit" }), {})[0].follow.view, "vnc");
  assert.equal(parseClaudeLine(line("SomeTool", { url: "file:///etc/passwd" }), {})[0].follow.view, "activity");
});
