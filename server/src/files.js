// Project file API. Every path goes through projects.resolveInside, writes
// are optimistic-concurrency checked (the client sends the SHA it edited),
// and deletes move into a gateway trash so they can be restored.
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import crypto from "node:crypto";
import zlib from "node:zlib";
import { IMAGE_EXT } from "./image-paths.js";
import { run } from "./exec.js";

export const sha1 = (buf) => crypto.createHash("sha1").update(buf).digest("hex");
const TEXT_EXT = new Set(["js", "mjs", "cjs", "ts", "tsx", "jsx", "json", "md", "txt", "html", "css", "scss", "py", "gd", "gdshader",
  "gdshaderinc", "swift", "kt", "kts", "java", "sh", "yml", "yaml", "toml", "cfg", "ini", "xml", "plist", "svg", "sql", "rs", "go", "c",
  "h", "cpp", "hpp", "m", "mm", "rb", "php", "vue", "svelte", "tscn", "tres", "import", "godot", "gradle", "properties", "csv", "lock",
  "env.example", "conf", "service", "dockerfile", "makefile", "gitignore", "license", "glsl", "wgsl", "lua"]);
const MIME = { png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", webp: "image/webp", bmp: "image/bmp", tif: "image/tiff", tiff: "image/tiff", avif: "image/avif", svg: "image/svg+xml",
  mp4: "video/mp4", mov: "video/quicktime", webm: "video/webm", m4v: "video/mp4", pdf: "application/pdf", wav: "audio/wav", mp3: "audio/mpeg",
  json: "application/json", html: "text/html", txt: "text/plain", md: "text/markdown" };

export function extOf(name) { const b = path.basename(name).toLowerCase(); return b.includes(".") ? b.split(".").pop() : b; }
export function mimeOf(name) { return MIME[extOf(name)] || "application/octet-stream"; }
export function isImage(name) { return IMAGE_EXT.test(name); }

export function looksText(buf, name) {
  if (TEXT_EXT.has(extOf(name))) return !buf.subarray(0, 8000).includes(0);
  const sample = buf.subarray(0, 8000);
  if (sample.includes(0)) return false;
  let odd = 0; for (const b of sample) if (b < 9 || (b > 13 && b < 32)) odd++;
  return odd < sample.length * 0.02;
}

export function createFiles(cfg, projects, events, db) {
  const trash = path.join(cfg.dataDir, "trash");
  fs.mkdirSync(trash, { recursive: true });
  const ignored = new Set(cfg.ignoreDirs);

  // The Computer browser is the paired account's interactive filesystem.
  // Project watchers, static hosting and project-scoped APIs retain their own filters.
  const resolve = (id, rel, options = {}) =>
    projects.resolveInside(id, rel, { ...options, allowSecret: id === "root" });

  async function list(id, rel = "") {
    const { full, rel: r, project } = resolve(id, rel);
    const entries = await fsp.readdir(full, { withFileTypes: true });
    const out = [];
    for (const e of entries) {
      const childRel = path.posix.join(r, e.name);
      if (id !== "root" && projects.isSecret(childRel)) continue;
      let st; try { st = await fsp.stat(path.join(full, e.name)); } catch { continue; }
      out.push({ name: e.name, path: childRel, dir: st.isDirectory(), size: st.size, mtime: st.mtimeMs,
        ignored: st.isDirectory() && ignored.has(e.name), hidden: e.name.startsWith(".") });
    }
    out.sort((a, b) => (a.dir === b.dir ? a.name.localeCompare(b.name, undefined, { numeric: true }) : a.dir ? -1 : 1));
    return { project: project.id, path: r, entries: out };
  }

  async function read(id, rel) {
    const { full, rel: r } = resolve(id, rel);
    const file = await fsp.open(full, fs.constants.O_RDONLY | fs.constants.O_NONBLOCK);
    try {
      const st = await file.stat({ bigint: true });
      if (!st.isFile()) throw Object.assign(new Error("Open a regular file"), { status: 400 });
      const meta = { path: r, size: Number(st.size), mtime: Number(st.mtimeNs) / 1e6, mime: mimeOf(r),
        version: [st.dev, st.ino, st.size, st.mtimeNs, st.ctimeNs].join("-") };
      if (meta.size > cfg.watch.textLimitBytes * 4) return { ...meta, text: null, binary: true, tooLarge: true };
      const buf = await file.readFile();
      if (!looksText(buf, r)) return { ...meta, text: null, binary: true, sha: sha1(buf) };
      return { ...meta, text: buf.toString("utf8"), binary: false, sha: sha1(buf) };
    } finally { await file.close(); }
  }

  // baseSha: the SHA the client loaded. If the file changed since (an agent
  // wrote it), the write is refused with the current content so the client
  // can show a merge view instead of clobbering the agent's work.
  const writes = new Map();
  async function write(id, rel, text, baseSha, options = {}) {
    const key = resolve(id, rel, { mustExist: false }).full;
    const previous = writes.get(key) || Promise.resolve();
    const pending = previous.catch(() => {}).then(() => writeUnlocked(id, rel, text, baseSha, options));
    writes.set(key, pending);
    try { return await pending; }
    finally { if (writes.get(key) === pending) writes.delete(key); }
  }

  async function writeUnlocked(id, rel, text, baseSha, { force = false } = {}) {
    const { full, rel: r, project } = resolve(id, rel, { mustExist: false });
    let current = null;
    try { current = await fsp.readFile(full); } catch (e) { if (e.code !== "ENOENT") throw e; }
    if (current && !force && baseSha !== sha1(current)) {
      return { status: 409, body: { error: "The file changed on the server since you opened it.", currentSha: sha1(current), currentText: looksText(current, r) ? current.toString("utf8") : null } };
    }
    if (!current && baseSha && !force) return { status: 409, body: { error: "The file was deleted on the server.", currentSha: null } };
    if (current && db && !projects.isSecret(r)) {
      const latest = db.raw.prepare("SELECT sha FROM revisions WHERE project=? AND path=? ORDER BY id DESC LIMIT 1").get(project.id, r);
      if (latest?.sha !== sha1(current)) db.raw.prepare("INSERT INTO revisions(project,path,ts,sha,size,content,source) VALUES(?,?,?,?,?,?,?)")
        .run(project.id, r, Date.now(), sha1(current), current.length, zlib.gzipSync(current), "disk");
    }
    await fsp.mkdir(path.dirname(full), { recursive: true });
    const tmp = full + `.mc-${crypto.randomUUID()}.tmp`;
    try {
      await fsp.writeFile(tmp, text, { flag: "wx", mode: 0o600 });
      if (current) await fsp.chmod(tmp, (await fsp.stat(full)).mode);
      const latest = await fsp.readFile(full).catch(e => { if (e.code === "ENOENT") return null; throw e; });
      if (!force && (latest ? sha1(latest) : null) !== (current ? sha1(current) : null)) {
        return { status: 409, body: { error: "The file changed during save.", currentSha: latest ? sha1(latest) : null, currentText: latest && looksText(latest, r) ? latest.toString("utf8") : null } };
      }
      await fsp.rename(tmp, full);
    } finally {
      await fsp.unlink(tmp).catch(e => { if (e.code !== "ENOENT") throw e; });
    }
    const s = sha1(Buffer.from(text));
    if (db && !projects.isSecret(r)) {
      const latest = db.raw.prepare("SELECT sha FROM revisions WHERE project=? AND path=? ORDER BY id DESC LIMIT 1").get(project.id, r);
      if (latest?.sha !== s) db.raw.prepare("INSERT INTO revisions(project,path,ts,sha,size,content,source) VALUES(?,?,?,?,?,?,?)")
        .run(project.id, r, Date.now(), s, Buffer.byteLength(text), zlib.gzipSync(Buffer.from(text)), "user");
    }
    events.emit({ kind: "file.saved", project: project.id, title: `Saved ${r} from Musa Control`, detail: { path: r, sha: s, source: "user" } });
    return { status: 200, body: { path: r, sha: s } };
  }

  async function upload(id, rel, buffer) {
    const { full, rel: r, project } = resolve(id, rel, { mustExist: false });
    if (fs.existsSync(full)) throw Object.assign(new Error("A file with that name already exists"), { status: 409 });
    await fsp.mkdir(path.dirname(full), { recursive: true });
    try { await fsp.writeFile(full, buffer, { flag: "wx" }); }
    catch (error) {
      if (error.code === "EEXIST") throw Object.assign(new Error("A file with that name already exists"), { status: 409 });
      throw error;
    }
    events.emit({ kind: "file.uploaded", project: project.id, title: `Uploaded ${r}`, detail: { path: r, bytes: buffer.length } });
    return { path: r, sha: sha1(buffer) };
  }

  async function mkdir(id, rel) {
    const { full, rel: r } = resolve(id, rel, { mustExist: false });
    await fsp.mkdir(full, { recursive: true });
    return { path: r };
  }

  async function move(id, from, to, { copy = false } = {}) {
    const src = resolve(id, from);
    const dst = resolve(id, to, { mustExist: false });
    if (fs.existsSync(dst.full)) throw Object.assign(new Error("Destination already exists"), { status: 409 });
    await fsp.mkdir(path.dirname(dst.full), { recursive: true });
    if (copy) await fsp.cp(src.full, dst.full, { recursive: true, errorOnExist: true });
    else await fsp.rename(src.full, dst.full);
    events.emit({ kind: copy ? "file.copied" : "file.moved", project: src.project.id, title: `${copy ? "Copied" : "Moved"} ${src.rel} → ${dst.rel}`, detail: { from: src.rel, to: dst.rel } });
    return { from: src.rel, to: dst.rel };
  }

  // Deletion is recoverable: the entry moves to the gateway trash.
  async function remove(id, rel) {
    const { full, rel: r, project } = resolve(id, rel);
    if (!r) throw Object.assign(new Error("Refusing to delete the project root"), { status: 400 });
    const tid = `${Date.now()}-${crypto.randomBytes(4).toString("hex")}`;
    const dest = path.join(trash, tid);
    await fsp.mkdir(dest);
    await fsp.writeFile(path.join(dest, "meta.json"), JSON.stringify({ project: project.id, path: r, at: Date.now() }));
    await fsp.rename(full, path.join(dest, "item")).catch(async (e) => {
      if (e.code !== "EXDEV") throw e;
      await fsp.cp(full, path.join(dest, "item"), { recursive: true }); await fsp.rm(full, { recursive: true });
    });
    events.emit({ kind: "file.deleted", project: project.id, title: `Deleted ${r} (recoverable)`, detail: { path: r, trashId: tid } });
    return { path: r, trashId: tid };
  }

  async function trashList() {
    const out = [];
    for (const d of (await fsp.readdir(trash)).sort().reverse().slice(0, 200)) {
      try { out.push({ id: d, ...JSON.parse(await fsp.readFile(path.join(trash, d, "meta.json"), "utf8")) }); } catch {}
    }
    return out;
  }

  async function restore(trashId) {
    if (!/^[0-9]+-[0-9a-f]{8}$/.test(trashId)) throw Object.assign(new Error("Bad trash id"), { status: 400 });
    const dir = path.join(trash, trashId);
    const meta = JSON.parse(await fsp.readFile(path.join(dir, "meta.json"), "utf8"));
    const dst = resolve(meta.project, meta.path, { mustExist: false });
    if (fs.existsSync(dst.full)) throw Object.assign(new Error("Something already exists at the original path"), { status: 409 });
    await fsp.mkdir(path.dirname(dst.full), { recursive: true });
    await fsp.rename(path.join(dir, "item"), dst.full);
    await fsp.rm(dir, { recursive: true });
    return meta;
  }

  async function search(id, query, { mode = "content", limit = 200, regex = false, caseSensitive = false, wholeWord = false, includeIgnored = false, folder = "", extension = "", signal } = {}) {
    const { project } = resolve(id, "");
    // Search only the folder asked for (the whole computer is never scanned:
    // built-in locations default to the home directory).
    if (!folder && projects.isBuiltin?.(id)) folder = path.relative(project.path, projects.home.path);
    folder = String(folder || "").replace(/^\/+|\/+$/g, "");
    if (folder) resolve(id, folder);
    const target = folder || ".";
    const accepts = p => (id === "root" || !projects.isSecret(p)) && (!folder || p.startsWith(folder.replace(/\/$/, "") + "/")) && (!extension || p.endsWith("." + extension.replace(/^\./, "")));
    const globs = includeIgnored ? ["--no-ignore"] : [];
    for (const d of cfg.ignoreDirs) globs.push("-g", `!${d}/`);
    if (mode === "name") {
      let r = await run("rg", ["--files", "--hidden", "-g", "!.git/", ...globs, "--", target], { cwd: project.path, timeout: 15_000, signal });
      if (r.error?.includes("ENOENT")) {
        r = await run("git", ["ls-files", "--cached", "--others", ...(includeIgnored ? [] : ["--exclude-standard"])], { cwd: project.path, timeout: 15000, signal });
      }
      if (r.error) throw Object.assign(new Error("Filename search unavailable"), { status: 422 });
      const q = String(query).toLowerCase();
      const files = r.stdout.split("\n").map((f) => f.replace(/^\.\//, "")).filter((f) => f && f.toLowerCase().includes(q) && accepts(f)).slice(0, limit);
      return { mode, results: files.map((f) => ({ path: f })) };
    }
    const r = await run("rg", ["--json", ...(regex ? [] : ["--fixed-strings"]), caseSensitive ? "--case-sensitive" : "--ignore-case", ...(wholeWord ? ["--word-regexp"] : []), "--max-count", "20", "--max-filesize", "2M", "--hidden", "-g", "!.git/", ...globs, "--", String(query), target],
      { cwd: project.path, timeout: 20_000, signal });
    if (r.error?.includes("ENOENT")) {
      const fallback = await run("git", ["grep", "--untracked", ...(includeIgnored ? ["--no-exclude-standard"] : ["--exclude-standard"]), "-n", "-z", "-I", ...(regex ? ["-E"] : ["-F"]), ...(caseSensitive ? [] : ["-i"]), ...(wholeWord ? ["-w"] : []), "-e", String(query), "--", target], { cwd: project.path, timeout: 20000, signal });
      if (fallback.code > 1 || signal?.aborted || /ENOENT|maxBuffer/.test(fallback.error ?? "")) throw Object.assign(new Error("Remote search unavailable: install ripgrep, or use a Git project"), { status: 422 });
      const results = [];
      for (const match of fallback.stdout.matchAll(/([^\0]+)\0(\d+)\0([^\n]*)\n/g)) {
        const p = match[1].replace(/^\.\//, "");
        if (!accepts(p) || cfg.ignoreDirs.some(d => p.split("/").includes(d))) continue;
        try { resolve(id, p); } catch { continue; }
        if (mode === "symbols" && !/\b(func|function|class|struct|enum|interface|type|def|fn|protocol|let|const|var)\s/.test(match[3])) continue;
        results.push({ path: p, line: Number(match[2]), text: match[3] });
        if (results.length >= limit) break;
      }
      return { mode, results };
    }
    if (r.error || r.code > 1) throw Object.assign(new Error("Search failed. Check the expression and remote ripgrep installation."), { status: 422 });
    const results = [];
    for (const line of r.stdout.split("\n")) {
      if (!line.startsWith("{")) continue;
      const ev = JSON.parse(line);
      if (ev.type !== "match") continue;
      const p = ev.data.path.text.replace(/^\.\//, "");
      if (!accepts(p)) continue;
      if (mode === "symbols" && !/\b(func|function|class|struct|enum|interface|type|def|fn|protocol|let|const|var)\s/.test(ev.data.lines.text ?? "")) continue;
      results.push({ path: p, line: ev.data.line_number, text: ev.data.lines.text ?? "" });
      if (results.length >= limit) break;
    }
    return { mode, results };
  }

  // Publish thumbnails atomically so concurrent requests and retries never
  // serve an incomplete thumbnail left behind by a timed-out encoder.
  const thumbnails = new Map();
  async function thumbnail(full, width = 480) {
    const st = await fsp.stat(full);
    width = Math.max(32, Math.min(1600, Math.trunc(width) || 480));
    const key = sha1(`v2:${full}:${st.ino}:${st.size}:${st.mtimeMs}:${st.ctimeMs}:${width}`);
    const dir = path.join(cfg.dataDir, "thumbs");
    await fsp.mkdir(dir, { recursive: true, mode: 0o700 });
    const out = path.join(dir, key + ".jpg");
    if (fs.existsSync(out)) return out;
    if (!thumbnails.has(key)) {
      const temp = path.join(dir, `.${crypto.randomUUID()}.jpg`);
      const pending = (async () => {
        try {
          const r = await run("ffmpeg", ["-loglevel", "error", "-threads", "1", "-i", full, "-vf",
            `scale=w='min(${width},iw)':h='min(${width},ih)':force_original_aspect_ratio=decrease`,
            "-frames:v", "1", "-q:v", "5", temp], { timeout: 20_000 });
          if (r.code !== 0 || !fs.existsSync(temp)) throw Object.assign(new Error("Image preview could not be generated"), { status: 422 });
          await fsp.rename(temp, out);
          return out;
        } finally {
          thumbnails.delete(key);
          await fsp.unlink(temp).catch(() => {});
        }
      })();
      thumbnails.set(key, pending);
    }
    return thumbnails.get(key);
  }

  return { list, read, write, upload, mkdir, move, remove, trashList, restore, search, thumbnail };
}
