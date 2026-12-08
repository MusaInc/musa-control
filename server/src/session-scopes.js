// A user systemd scope follows descendants across setsid, reparenting and
// environment changes. No privileged service or system configuration is needed.
import fs from "node:fs";
import { run } from "./exec.js";

const runtime = process.env.XDG_RUNTIME_DIR || `/run/user/${process.getuid?.()}`;
const manager = ["env", `XDG_RUNTIME_DIR=${runtime}`, "systemctl", "--user"];
let availability;
export function scopesAvailable() {
  if (process.platform !== "linux" || !fs.existsSync(runtime + "/systemd/private")) return false;
  availability ??= run(manager[0], [...manager.slice(1), "show", "--property=Version", "--value"], { timeout: 2000 })
    .then(result => result.code === 0 && Boolean(result.stdout.trim()));
  return availability;
}

function unit(owner, role) { return `musa-control-${owner}-${role}.scope`; }

export function scopePrefix(owner, role) {
  return ["env", `XDG_RUNTIME_DIR=${runtime}`, "systemd-run", "--user", "--scope", "--quiet", "--collect",
    "--property=TimeoutStopSec=3s", "--unit=" + unit(owner, role), "--"];
}

export async function stopScopes(owner) {
  const results = await Promise.all(["agent", "shell"].map(async role => {
    const name = unit(owner, role);
    await run(manager[0], [...manager.slice(1), "stop", name], { timeout: 8000 });
    const check = await run(manager[0], [...manager.slice(1), "show", "--property=LoadState,ActiveState", name], { timeout: 2000 });
    return /^LoadState=not-found$/m.test(check.stdout) || /^ActiveState=inactive$/m.test(check.stdout);
  }));
  return results.every(Boolean);
}

export async function processScope(pid) {
  try {
    const group = await fs.promises.readFile(`/proc/${pid}/cgroup`, "utf8");
    return /\/musa-control-([a-f0-9-]{36})-(?:agent|shell)\.scope(?:\/|$)/m.exec(group)?.[1];
  } catch { return undefined; }
}
