// Project discovery: real directories on the VPS, never a hard-coded list.
// A project is a git repository (or configured folder) under one of the
// configured roots. Paths handed to the file API are always resolved through
// `resolveInside`, which refuses anything that escapes the project root.
import fs from "node:fs";
import path from "node:path";
import { expand } from "./config.js";

export const HOME_ID = "home";
export const ROOT_ID = "root";
const within = (base, p) => base === "/" ? p.startsWith("/") : p === base || p.startsWith(base + "/");

export function slug(name) {
  return String(name).toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "project";
}

function detectKind(dir) {
  const has = (f) => fs.existsSync(path.join(dir, f));
  if (has("project.godot")) return "godot";
  if (has("project.yml") || fs.readdirSync(dir).some((f) => f.endsWith(".xcodeproj"))) return "ios";
  if (has("app.json") && has("package.json")) return "expo";
  if (has("settings.gradle.kts") || has("settings.gradle")) return "android";
  if (has("package.json")) return "web";
  if (has("pyproject.toml") || has("requirements.txt")) return "python";
  return "folder";
}

function projectVersion(dir, kind) {
  for (const file of kind === "godot" ? ["project.godot"] : ["app.json", "package.json"]) {
    try {
      const source = fs.realpathSync(path.join(dir, file));
      if (!source.startsWith(dir + path.sep)) continue;
      if (fs.statSync(source).size > 512 * 1024) continue;
      const body = fs.readFileSync(source, "utf8");
      let value;
      if (file === "project.godot") value = body.match(/^config\/version\s*=\s*"([^"]+)"/m)?.[1];
      else {
        const json = JSON.parse(body);
        value = json.expo?.version ?? json.version;
      }
      if (typeof value === "string" && /^[0-9A-Za-z.+_-]{1,48}$/.test(value)) return value;
    } catch {}
  }
  return null;
}

function githubRepo(dir) {
  try {
    const conf = fs.readFileSync(path.join(dir, ".git", "config"), "utf8");
    const m = conf.match(/\[remote "origin"\][^[]*?url = (\S+)/);
    if (!m) return null;
    const g = m[1].match(/github\.com[:/]([^/]+)\/([^/.\s]+?)(\.git)?$/);
    return g && g[1] !== "YOUR_USERNAME" ? `${g[1]}/${g[2]}` : null;
  } catch { return null; }
}

function commands(dir, kind) {
  const out = [];
  try {
    const pkg = JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8"));
    for (const name of Object.keys(pkg.scripts || {})) out.push({ id: `npm:${name}`, label: `npm run ${name}`, command: `npm run ${name}` });
  } catch {}
  for (const sub of ["tools", "scripts"]) {
    try {
      for (const f of fs.readdirSync(path.join(dir, sub)).sort()) {
        if (f.endsWith(".sh")) out.push({ id: `${sub}:${f}`, label: `${sub}/${f}`, command: `bash ${sub}/${f}` });
      }
    } catch {}
  }
  if (kind === "godot" && fs.existsSync(path.join(dir, "tests", "run_tests.gd"))) {
    out.unshift({ id: "godot:tests", label: "Godot tests", command: "godot --headless --script tests/run_tests.gd" });
  }
  return out.slice(0, 60);
}

export function createProjects(cfg) {
  let cache = null, cachedAt = 0;
  const excluded = new Set(cfg.exclude.map((p) => path.resolve(expand(p))));

  function scan() {
    const found = new Map();
    const add = (dir, name) => {
      const real = fs.realpathSync(dir);
      if (excluded.has(real) || [...found.values()].some((p) => p.path === real)) return;
      let id = slug(name || path.basename(real));
      if (found.has(id)) id = slug(`${path.basename(path.dirname(real))}-${path.basename(real)}`);
      const kind = detectKind(real);
      const base = path.basename(real);
      found.set(id, {
        id, name: name || base, path: real, kind, version: projectVersion(real, kind), git: fs.existsSync(path.join(real, ".git")),
        github: githubRepo(real), previews: cfg.previews[base] || cfg.previews[id] || [],
      });
    };
    for (const root of cfg.roots) {
      const dir = expand(root.path);
      let entries = [];
      try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { continue; }
      for (const e of entries) {
        if (!e.isDirectory() || e.name.startsWith(".")) continue;
        const full = path.join(dir, e.name);
        if (root.requireGit && !fs.existsSync(path.join(full, ".git"))) continue;
        try { add(full); } catch {}
      }
    }
    for (const x of cfg.extra) { try { if (fs.existsSync(expand(x.path))) add(expand(x.path), x.name); } catch {} }
    return found;
  }

  function all() {
    if (!cache || Date.now() - cachedAt > 60_000) { cache = scan(); cachedAt = Date.now(); }
    return cache;
  }

  // Built-in locations that are not projects: the account's home directory
  // and the whole filesystem. Agent sessions start in home and may go
  // anywhere the account can; the desktop's Files, Code and Photos address
  // any path through "root". They are never listed, watched or proxied.
  const builtins = {
    home: { id: HOME_ID, name: "Home", path: fs.realpathSync(cfg.sessionHome || expand("~")), kind: "folder", version: null, git: false, github: null, previews: [], virtual: true },
    root: { id: ROOT_ID, name: "Computer", path: "/", kind: "folder", version: null, git: false, github: null, previews: [], virtual: true },
  };

  function get(id) {
    if (builtins[id]) return builtins[id];
    const p = all().get(id);
    if (!p && adhoc.has(id)) return adhoc.get(id);
    if (!p) throw Object.assign(new Error(`Unknown project ${id}`), { status: 404 });
    return p;
  }

  function details(id) {
    const p = get(id);
    return { ...p, commands: commands(p.path, p.kind) };
  }

  // Which project a filesystem path belongs to (deepest root wins).
  function forPath(file) {
    if (!file) return null;
    let best = null;
    for (const p of all().values()) {
      if ((file === p.path || file.startsWith(p.path + "/")) && (!best || p.path.length > best.path.length)) best = p;
    }
    return best;
  }

  function isSecret(rel) { return cfg.secretRegexps.some((r) => r.test(rel)); }

  // Git repositories found outside the configured roots (an agent working in
  // /srv/x or ~/scratch/y) get an ad-hoc project so Git and GitHub work there
  // too. Only directories that really contain .git qualify.
  const adhoc = new Map();
  function gitRootOf(dir) {
    let d = dir;
    for (let i = 0; i < 40 && d && d !== "/"; i++) {
      if (fs.existsSync(path.join(d, ".git"))) return d;
      d = path.dirname(d);
    }
    return null;
  }
  function repoFor(absPath) {
    let dir;
    try { dir = fs.realpathSync(absPath); } catch { return null; }
    try { if (!fs.statSync(dir).isDirectory()) dir = path.dirname(dir); } catch { return null; }
    const root = gitRootOf(dir);
    if (!root) return null;
    const known = [...all().values()].find((p) => p.path === root);
    if (known) return known;
    // Discovery exclusions do not hide an explicitly visited checkout.
    const existing = [...adhoc.values()].find((p) => p.path === root);
    if (existing) return existing;
    let id = "repo-" + slug(path.basename(root));
    if (all().has(id) || adhoc.has(id) || builtins[id]) id = slug(`repo-${path.basename(path.dirname(root))}-${path.basename(root)}`);
    const kind = detectKind(root);
    const p = { id, name: path.basename(root), path: root, kind, version: projectVersion(root, kind), git: true, github: githubRepo(root), previews: [], adhoc: true };
    adhoc.set(id, p);
    return p;
  }


  // Resolve a project-relative path, refusing escapes (.., symlinks out) and secrets.
  function resolveInside(id, rel = "", { mustExist = true, allowSecret = false } = {}) {
    const p = get(id);
    const clean = String(rel || "").replace(/^\/+/, "");
    if (id !== "root" && clean.split("/").includes("..")) throw Object.assign(new Error("Path escapes the project"), { status: 400 });
    const full = path.resolve(p.path, clean);
    if (!within(p.path, full)) throw Object.assign(new Error("Path escapes the project"), { status: 400 });
    if (!allowSecret && clean && isSecret(clean)) throw Object.assign(new Error("Secret files are not available through Musa Control"), { status: 403 });
    let real = full;
    if (fs.existsSync(full)) {
      real = fs.realpathSync(full);
      if (!within(p.path, real)) throw Object.assign(new Error("Symlink points outside the project"), { status: 403 });
    } else if (mustExist) {
      throw Object.assign(new Error("Not found"), { status: 404 });
    } else {
      const parent = fs.existsSync(path.dirname(full)) ? fs.realpathSync(path.dirname(full)) : null;
      if (parent && !within(p.path, parent)) throw Object.assign(new Error("Path escapes the project"), { status: 403 });
    }
    return { project: p, full: real, rel: path.relative(p.path, real) };
  }

  const isBuiltin = (id) => Boolean(builtins[id]);
  return { all, get, details, forPath, resolveInside, isSecret, repoFor, isBuiltin, home: builtins.home, refresh: () => { cache = null; } };
}
