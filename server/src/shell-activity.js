// A read-only tmux control client sees the pane before screen emulation.
// Only instrumented Bash command blocks become structured activity.
import { spawn } from "node:child_process";
import readline from "node:readline";
import { StringDecoder } from "node:string_decoder";

export function observeShell(name, completed, stopped) {
  const child = spawn("tmux", ["-C", "attach-session", "-f", "read-only,ignore-size", "-t", "=" + name],
    { stdio: ["pipe", "pipe", "ignore"] });
  let ready;
  child.ready = new Promise(resolve => { ready = resolve; });
  child.once("close", ready);
  const timeout = setTimeout(ready, 500);
  timeout.unref();
  const panes = new Map();
  child.stdout.setEncoding("latin1");
  const lines = readline.createInterface({ input: child.stdout });
  lines.on("line", line => {
    if (line.startsWith("%end ") || line.startsWith("%error ")) {
      clearTimeout(timeout);
      ready();
      return;
    }
    const match = /^%output (%\d+) (.*)$/.exec(line);
    if (!match) return;
    let pane = panes.get(match[1]);
    if (!pane) { pane = { decoder: new StringDecoder(), tail: "", block: null }; panes.set(match[1], pane); }
    // tmux escapes non-ASCII and control bytes as octal.
    const decoded = match[2].replace(/\\([0-7]{3})/g, (_, n) => String.fromCharCode(parseInt(n, 8)));
    const data = pane.tail + pane.decoder.write(Buffer.from(decoded, "latin1"));
    pane.tail = "";
    let offset = 0;
    const append = str => { if (pane.block) pane.block.output = (pane.block.output + str).slice(-24576); };
    while (offset < data.length) {
      const start = data.indexOf("\x1b", offset);
      if (start < 0) { append(data.slice(offset)); break; }
      append(data.slice(offset, start));
      const rest = data.slice(start);
      const prefix = "\x1b]133;";
      if (prefix.startsWith(rest) && rest.length < prefix.length) { pane.tail = rest; break; }
      if (!rest.startsWith(prefix)) { append("\x1b"); offset = start + 1; continue; }
      const end = rest.indexOf("\x07");
      if (end < 0) { if (rest.length < 8192) pane.tail = rest; break; }
      const mark = rest.slice(prefix.length, end);
      const begin = /^C;(\/[^\t\n]*)\t([\s\S]+)$/.exec(mark);
      if (begin) pane.block = { cwd: begin[1], command: begin[2], output: "", started: Date.now() };
      else if (/^D;\d+$/.test(mark) && pane.block) {
        completed({ ...pane.block, exitCode: Number(mark.slice(2)), durationMs: Date.now() - pane.block.started });
        pane.block = null;
      }
      offset = start + end + 1;
    }
  });
  child.on("error", () => {});
  child.once("close", stopped);
  return child;
}
