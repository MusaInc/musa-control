// Archive screenshots from the project watcher and recorded agent activity.
// The HTTP API serves a screenshot or event ID, never a caller-supplied path.
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import { createHash, randomUUID } from "node:crypto";
import { pipeline } from "node:stream/promises";
import { setTimeout as sleep } from "node:timers/promises";
import { extOf } from "./files.js";
import { resolveImagePath } from "./image-paths.js";
import { run } from "./exec.js";

const maxBytes = 256 * 1024 * 1024;
const error = (status, message) => Object.assign(new Error(message), { status });
const stamp = (st) => [st.dev, st.ino, st.size, st.mtimeNs, st.ctimeNs].join(":");
const imageInput = ["-protocol_whitelist", "file",
  "-format_whitelist", "image2,png_pipe,apng,jpeg_pipe,mjpeg,webp_pipe,gif,bmp_pipe,tiff_pipe,mov"];
const codecs = {
  png: ["png", "apng"], jpg: ["mjpeg"], jpeg: ["mjpeg"], webp: ["webp"],
  gif: ["gif"], bmp: ["bmp"], tif: ["tiff"], tiff: ["tiff"], avif: ["av1"],
};

async function inspect(file, ext, size) {
  // Some decoders accept truncated images and render only the rows they found.
  const tail = Buffer.alloc(Math.min(size, 4096));
  const head = Buffer.alloc(32);
  const fd = await fsp.open(file, "r");
  try {
    await fd.read(head, 0, head.length, 0);
    await fd.read(tail, 0, tail.length, size - tail.length);
  } finally { await fd.close(); }
  const signature = {
    png: () => head.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex")),
    jpg: () => head.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff])),
    gif: () => /^GIF8[79]a/.test(head.toString("ascii", 0, 6)),
    webp: () => head.toString("ascii", 0, 4) === "RIFF" && head.toString("ascii", 8, 12) === "WEBP",
    bmp: () => head.toString("ascii", 0, 2) === "BM",
    tif: () => [0x49492a00, 0x4d4d002a, 0x49492b00, 0x4d4d002b].includes(head.readUInt32BE(0)),
    avif: () => head.toString("ascii", 4, 8) === "ftyp" && /avi[fs]/.test(head.toString("ascii", 8)),
  };
  if (!signature[ext === "jpeg" ? "jpg" : ext === "tiff" ? "tif" : ext]?.()) {
    throw error(422, "Image format is unreadable or does not match the filename");
  }
  if ((ext === "png" && !tail.subarray(-12).equals(Buffer.from("0000000049454e44ae426082", "hex"))) ||
      (["jpg", "jpeg"].includes(ext) && !tail.includes(Buffer.from([0xff, 0xd9]))) ||
      (ext === "gif" && tail.at(-1) !== 0x3b) ||
      (ext === "webp" && head.readUInt32LE(4) + 8 !== size) ||
      (ext === "bmp" && head.readUInt32LE(2) !== size)) {
    throw error(425, "Image file is incomplete");
  }
  if (ext === "webp" && head.toString("ascii", 12, 16) === "VP8X" && (head[20] & 2) !== 0) {
    return { width: head.readUIntLE(24, 3) + 1, height: head.readUIntLE(27, 3) + 1 };
  }
  const probe = await run("ffprobe", ["-v", "error", ...imageInput, "-select_streams", "v:0", "-show_entries", "stream=codec_name,width,height", "-of", "json", file], { timeout: 8000 });
  // The companion can run without FFmpeg. Use the validated image envelope
  // and let ImageIO decode the original if a preview encoder is unavailable.
  if (probe.error?.includes("ENOENT")) {
    if (ext === "png") return { width: head.readUInt32BE(16), height: head.readUInt32BE(20) };
    if (ext === "gif") return { width: head.readUInt16LE(6), height: head.readUInt16LE(8) };
    if (ext === "bmp" && head.readUInt32LE(14) >= 40) return { width: head.readInt32LE(18), height: Math.abs(head.readInt32LE(22)) };
    return { width: null, height: null };
  }
  const image = probe.code === 0 ? JSON.parse(probe.stdout).streams?.[0] : null;
  if (!image?.width || !image.height || !codecs[ext]?.includes(image.codec_name)) throw error(422, "Image format is unreadable or does not match the filename");
  const decoded = await run("ffmpeg", ["-v", "error", "-xerror", "-threads", "1", ...imageInput, "-i", file, "-frames:v", "1", "-f", "null", "-"], { timeout: 12000 });
  if (decoded.code !== 0 && !decoded.error?.includes("ENOENT")) throw error(422, "Image data could not be decoded");
  return image;
}

export function createScreenshots(cfg, db, projects, events) {
  const dir = path.join(cfg.dataDir, "image-archive");
  const insert = db.raw.prepare("INSERT OR IGNORE INTO screenshots(ts,project,session,path,width,height,bytes,source) VALUES(?,?,?,?,?,?,?,?)");
  const update = db.raw.prepare("UPDATE screenshots SET ts=?, project=COALESCE(?,project), session=COALESCE(?,session), bytes=?, width=?, height=?, source=? WHERE id=?");
  const byPath = db.raw.prepare("SELECT * FROM screenshots WHERE path=?");
  const archive = db.raw.prepare("INSERT OR REPLACE INTO screenshot_files(screenshot, file) VALUES(?,?)");
  const link = db.raw.prepare("INSERT OR IGNORE INTO event_images(event, file) VALUES(?,?)");
  const eventFile = db.raw.prepare("SELECT file FROM event_images WHERE event=?");
  const getEvent = db.raw.prepare("SELECT * FROM events WHERE id=? AND kind='agent.image'");
  const version = db.raw.prepare("INSERT OR IGNORE INTO screenshot_versions(screenshot, file) VALUES(?,?)");
  const shotVersion = db.raw.prepare("SELECT file FROM screenshot_versions WHERE screenshot=? AND file=?");
  const shotFile = db.raw.prepare("SELECT file FROM screenshot_files WHERE screenshot=?");
  const inflight = new Map();
  const eventInflight = new Map();
  const queue = [];
  let active = 0;

  async function limited(work) {
    if (active >= 4) await new Promise((resolve) => queue.push(resolve));
    else active++;
    try { return await work(); }
    finally {
      const next = queue.shift();
      if (next) next();
      else active--;
    }
  }

  async function snapshot(real, expected, ext, file) {
    const dest = path.join(dir, file);
    await fsp.mkdir(dir, { recursive: true, mode: 0o700 });
    const temp = path.join(dir, `.${randomUUID()}.${ext}`);
    const fd = await fsp.open(real, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
    try {
      if (stamp(await fd.stat({ bigint: true })) !== stamp(expected)) throw error(425, "Image is still being written");
      await pipeline(fd.createReadStream({ autoClose: false, end: Number(expected.size) - 1 }), fs.createWriteStream(temp, { flags: "wx", mode: 0o600 }));
      if (stamp(await fd.stat({ bigint: true })) !== stamp(expected) || (await fsp.stat(temp, { bigint: true })).size !== expected.size) {
        throw error(425, "Image is still being written");
      }
      const image = await inspect(temp, ext, Number(expected.size));
      await fsp.rename(temp, dest);
      return image;
    } finally {
      await fd.close();
      await fsp.unlink(temp).catch(() => {});
    }
  }

  async function capture(full, meta) {
    const real = await fsp.realpath(full);
    const explicit = meta.explicit;
    const insideData = real === cfg.dataDir || real.startsWith(cfg.dataDir + "/");
    const localCapture = ["captures", "attachments"].some((part) => real.startsWith(path.join(cfg.dataDir, part) + "/"));
    if (projects.isSecret(full) || projects.isSecret(real) || (insideData && !localCapture) ||
        (!explicit && (!([cfg.home, "/tmp", "/srv"].some((root) => real.startsWith(root + "/"))) ||
          /\/(\.cache|thumbs|node_modules|\.git)\//.test(real)))) {
      throw error(403, "Image path is unavailable to this session");
    }
    const st = await fsp.stat(real, { bigint: true });
    if (!st.isFile()) throw error(422, "Image path does not refer to a file");
    if (st.size === 0n) throw error(425, "Image file is empty");
    const automatic = !explicit && ["project", "agent", "antigravity"].includes(meta.source);
    if (automatic && st.size < 2000n) throw error(415, "Image is too small for automatic collection");
    if (st.size > maxBytes) throw error(413, "Image exceeds the 256 MB download limit");
    if (Date.now() - Number(st.mtimeMs) < 400) throw error(425, "Image is still being written");
    const ext = extOf(full);
    const file = createHash("sha256").update(real + ":" + stamp(st)).digest("hex") + "." + ext;
    const prev = byPath.get(real);
    const saved = prev && shotFile.get(prev.id)?.file === file && fs.existsSync(path.join(dir, file));
    if (saved && (!meta.session || prev.session === meta.session) && (!meta.project || prev.project === meta.project)) {
      return { row: prev, file };
    }
    if (!saved && !inflight.has(file)) {
      const pending = limited(() => snapshot(real, st, ext, file)).finally(() => inflight.delete(file));
      inflight.set(file, pending);
    }
    const { width, height } = saved ? prev : await inflight.get(file);
    if ((meta.requireDimensions && (!width || !height)) || (automatic && width && width < 64)) {
      throw error(415, "Image dimensions are unsuitable for automatic collection");
    }
    const project = meta.project || projects.forPath(real)?.id || null;
    const session = meta.session || null;
    const source = meta.source || "project";
    const ts = meta.ts ?? Number(st.mtimeNs) / 1e6;
    const existing = byPath.get(real);
    const current = existing && shotFile.get(existing.id)?.file;
    // A watcher and transcript can see the same version concurrently. Keep the
    // session attribution and avoid emitting a second Photos update.
    if (current === file && (!session || existing.session === session) && (!project || existing.project === project)) return { row: existing, file };
    if (existing && current && existing.ts > ts && current !== file) return { row: existing, file };
    if (existing) update.run(ts, project, session, Number(st.size), width, height, session || !existing.session ? source : existing.source, existing.id);
    else insert.run(ts, project, session, real, width, height, Number(st.size), source);
    const row = byPath.get(real);
    archive.run(row.id, file);
    version.run(row.id, file);
    const event = events.emit({
      kind: "screenshot.new", project: row.project, session: row.session, ts: row.ts, title: `${existing ? "Updated" : "New"} image ${path.basename(real)}`,
      detail: { id: row.id, path: real, width, height, source: row.source, ...(meta.commandRef ? { commandRef: meta.commandRef } : {}), version: file },
      dedupe: `shot:${row.id}:${file}:${row.session || ""}`,
    });
    if (event?.id) link.run(event.id, file);
    return { row, file };
  }

  async function retrieve(full, meta) {
    let last;
    for (const delay of [0, 450, 900, 1800, 2800]) {
      if (delay) await sleep(delay);
      try { return await capture(full, meta); }
      catch (err) {
        last = err;
        if ([403, 413, 415].includes(err.status) || ["EACCES", "EPERM"].includes(err.code)) break;
      }
    }
    if (last.status) throw last;
    if (last.code === "ENOENT") throw error(404, "Image file is missing or has been removed");
    if (["EACCES", "EPERM", "ELOOP"].includes(last.code)) throw error(403, "Image file could not be accessed");
    console.error("image archive failed", last);
    throw error(503, "Image could not be saved to the archive");
  }

  async function consider(value, meta = {}) {
    const full = resolveImagePath(value, meta.cwd, cfg.home);
    if (!full) return null;
    try { return (await retrieve(full, meta)).row; }
    catch { return null; }
  }

  async function forEvent(id, cwd) {
    const ev = getEvent.get(Number(id));
    if (!ev) throw error(404, "Image event could not be found");
    const saved = eventFile.get(ev.id);
    if (saved && fs.existsSync(path.join(dir, saved.file))) return path.join(dir, saved.file);
    if (!eventInflight.has(ev.id)) {
      const detail = JSON.parse(ev.detail);
      const full = resolveImagePath(detail.path, detail.cwd || (typeof cwd === "function" ? cwd(ev.session) : cwd), cfg.home);
      if (!full) throw error(422, "Image path could not be resolved for this session");
      const pending = (async () => {
        const captured = await retrieve(full, { project: ev.project, session: ev.session,
          source: detail.source === "user" ? "user" : "agent", explicit: detail.source !== "user" });
        link.run(ev.id, captured.file);
        return path.join(dir, captured.file);
      })().finally(() => eventInflight.delete(ev.id));
      eventInflight.set(ev.id, pending);
    }
    return eventInflight.get(ev.id);
  }

  function list({ project, session, limit = 200, before } = {}) {
    const where = [], args = [];
    if (project) { where.push("s.project=?"); args.push(project); }
    if (session) { where.push("s.session=?"); args.push(session); }
    if (before) { where.push("s.id<?"); args.push(Number(before)); }
    return db.raw.prepare(`SELECT s.*, f.file AS version FROM screenshots s LEFT JOIN screenshot_files f ON s.id=f.screenshot ${where.length ? "WHERE " + where.join(" AND ") : ""} ORDER BY s.ts DESC LIMIT ?`).all(...args, Math.min(limit, 500));
  }

  function get(id) { return db.raw.prepare("SELECT * FROM screenshots WHERE id=?").get(Number(id)); }
  async function forScreenshot(id, requestedVersion) {
    const s = get(id);
    if (!s) throw error(404, "Screenshot could not be found");
    if (requestedVersion) {
      const match = shotVersion.get(s.id, requestedVersion);
      if (match && fs.existsSync(path.join(dir, match.file))) return path.join(dir, match.file);
      throw error(404, "This screenshot version is unavailable");
    }
    const saved = shotFile.get(s.id)?.file;
    if (saved && fs.existsSync(path.join(dir, saved))) return path.join(dir, saved);
    const result = await retrieve(s.path, { ...s, explicit: true });
    return path.join(dir, result.file);
  }

  function annotate(id, note) { db.raw.prepare("UPDATE screenshots SET note=? WHERE id=?").run(String(note || "").slice(0, 4000), Number(id)); return get(id); }

  // Prior versions recorded image events before attempting capture. Restore
  // recent files from that history so Photos can show them on startup.
  async function recoverRecent(cwd) {
    const rows = db.raw.prepare(`SELECT e.id, e.session, e.detail FROM events e
      WHERE e.kind = 'agent.image' AND e.ts >= ? AND NOT EXISTS (SELECT 1 FROM event_images i WHERE i.event=e.id)
      ORDER BY e.id DESC LIMIT 500`).all(Date.now() - 7 * 86400_000);
    for (const row of rows) {
      const detail = JSON.parse(row.detail);
      const full = resolveImagePath(detail.path, detail.cwd || cwd(row.session), cfg.home);
      if (full && fs.existsSync(full)) await forEvent(row.id, cwd).catch(() => {});
    }
  }

  async function prune() {
    const references = db.raw.prepare("SELECT file FROM event_images UNION SELECT file FROM screenshot_files").all();
    const keep = new Set(references.map((r) => r.file));
    const files = await fsp.readdir(dir, { withFileTypes: true }).catch(() => []);
    for (const file of files) {
      if (!file.isFile() || keep.has(file.name)) continue;
      const full = path.join(dir, file.name);
      const st = await fsp.stat(full).catch(() => null);
      if (st && Date.now() - st.mtimeMs > 24 * 3600_000) await fsp.unlink(full).catch(() => {});
    }
  }

  return { consider, forEvent, forScreenshot, list, get, annotate, recoverRecent, prune };
}
