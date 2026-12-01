import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";

const formats = "png|jpe?g|webp|gif|bmp|tiff?|avif";
export const IMAGE_EXT = new RegExp(`\\.(?:${formats})$`, "i");

export function localImagePath(value) {
  if (typeof value !== "string" || value.includes("\0")) return null;
  try {
    if (value.startsWith("file://")) value = fileURLToPath(value);
  } catch { return null; }
  return IMAGE_EXT.test(value) && !/^[\w+.-]+:/.test(value) ? value : null;
}

export function resolveImagePath(value, cwd, home) {
  const local = localImagePath(value);
  if (!local) return null;
  if (local.startsWith("~/")) return path.join(home, local.slice(2));
  if (path.isAbsolute(local)) return path.normalize(local);
  return cwd && path.isAbsolute(cwd) ? path.resolve(cwd, local) : null;
}

export function imagePathsIn(text, { linksOnly = false } = {}) {
  const found = new Set();
  const add = (value) => {
    const local = localImagePath(value.trim().replace(/\\([ ()])/g, "$1"));
    if (local && !/[*%$?]/.test(local)) found.add(local);
  };
  const clean = String(text || "").replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "");
  const rest = clean.replace(new RegExp(`\\]\\(<?([^\\n<>]+?\\.(?:${formats}))>?\\)`, "gi"), (_, value) => {
    add(value);
    return " ";
  });
  if (!linksOnly) {
    const embeddedImage = new RegExp(`\\.(?:${formats})(?=\\s|,)`, "i");
    const lines = rest.split("\n").map((line) => {
      const printed = line.trim().replace(/^(?:saved(?: [\w-]+){0,2} to|rendered to|wrote(?: image)? to|output(?: image)?[:=]|path:)\s*/i, "");
      if (!/^(?:~?\/|\.\.?\/)/.test(printed) || /["'`<>|;]|\s(?:and|or)\s/.test(printed) || embeddedImage.test(printed) || !localImagePath(printed)) return line;
      add(printed);
      return " ";
    }).join("\n");
    const unquoted = lines.replace(/(["'`])([^"'`\n]+)\1/g, (match, quote, value) => {
      if (!localImagePath(value)) return match;
      add(value);
      return " ";
    });
    const tokens = new RegExp(`(?:^|[\\s=:(\\[|;,])((?:file://)?(?:[^\\s"'\`<>|;()\\[\\]{}\\\\]|\\\\ )+?\\.(?:${formats}))(?=$|[\\s"'\`<>|;()\\[\\],.:])`, "gim");
    for (const match of unquoted.matchAll(tokens)) add(match[1]);
  }
  return [...found].slice(0, 100);
}

export function commandImageCwd(command, cwd) {
  // Common shell prefix emitted by the agents. Never evaluate shell text.
  const dir = /(?:^| -lc ["']?)\s*cd\s+(?:"([^"]+)"|'([^']+)'|([^\s;&|]+))\s*(?:&&|;|\n)/.exec(command || "");
  const value = dir?.[1] || dir?.[2] || dir?.[3];
  if (!value || /[$`*?]/.test(value)) return cwd;
  if (value.startsWith("~/")) return path.join(os.homedir(), value.slice(2));
  if (path.isAbsolute(value)) return path.normalize(value);
  return cwd && path.isAbsolute(cwd) ? path.resolve(cwd, value) : cwd;
}

export function imageEvents(paths, key, ts, { via = "command", cwd, candidate = false } = {}) {
  return paths.map((file) => ({
    kind: "agent.image", key: `${key}:${file}`, ts,
    title: `${via === "view" || via === "read" ? "Viewed" : "Captured"} ${path.basename(file)}`,
    detail: { path: file, via, ...(cwd ? { cwd } : {}), ...(candidate ? { candidate: true } : {}) },
    follow: { view: "screenshot", path: file },
  }));
}

export function commandImageEvents(command, output, key, ts, cwd, commandRef = key) {
  const base = commandImageCwd(command, cwd);
  const reported = imagePathsIn(output);
  const named = imagePathsIn(command).filter((file) => !reported.includes(file));
  return [
    ...imageEvents(reported, key, ts, { cwd: base }),
    ...imageEvents(named, key, ts, { cwd: base, candidate: true }),
  ].map((event) => ({ ...event, detail: { ...event.detail, commandRef } }));
}
