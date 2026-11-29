# Musa Control studio automation

## Infrastructure investigation

Musa Control already pairs SwiftUI clients with its authenticated Node gateway. Claude, Codex and Gemini use their existing authenticated CLI environments. Transcripts, gateway events, tmux, Git diffs and Xvfb/x11vnc/noVNC support interactive work and live observation. The adjacent dashboard already has the Workforce queue for supervised agent work, Git worktrees, and a Python capability runner for short analyses. Workforce can own agent handovers and reference deterministic results by job ID. Its interfaces are described in the workspace's docs/automation.md and docs/python-skills.md.

| Game | Checkout examined | Existing entry points |
| --- | --- | --- |
| WorldState | CityEmpire at 91e3ad7. CityEmpire-engine is at 6db1bfd on testflight/worldstate-0.26.0. | Inherited and native Godot suites, world and vehicle audits, aerial captures, Blender character and vehicle pipelines and TestFlight CI. |
| CitySwing | CitySwing at 5b6ac0f, with local shader edits. | Godot suite, cleanup capture, contact sheets, collision and camera probes, render statistics, Blender generators, Web/Linux exports and TestFlight CI. |
| NEVER STOP | NeverStop at 25412da, with local shader edits. | Godot suite, separate gameplay pass, LCS startup and network tests, benchmarks, captures, Web/Linux exports and TestFlight CI. |
| Motion Sports | MotionSports at bd16a80, with local tennis and motion edits. | Godot suite, motion recognition, bowling and tennis tests, shot tooling, native iOS checks and TestFlight CI. |

Fifteen top-level Godot directories include parallel WorldState worktrees and a CitySwing cleanup checkout. The automation catalog exposes four primary games. Android and JavaScript projects including Reso, PoolNight, Four in a Row and SnakesLadders remain discoverable through the gateway. WorldState's inherited tests and related vehicle and shader paths in WorldState, CitySwing and NEVER STOP are candidates for Git- and behavior-based lineage checks.

The host exposed eight CPUs, about 16 GiB of RAM, Godot 4.5.1, Blender 4.5.3 and FFmpeg. Available RAM and load varied substantially. The virtual DRM device had no utilization data. Headless Linux runs measure the server. Actual iOS performance requires instrumentation on physical devices. Existing macOS CI handles archive, signing and TestFlight with CI-held credentials.

## Phase 1 architecture

The authenticated gateway and CLI submit named operations to SQLite WAL and return a job ID. An independent Python worker owns restart recovery, scheduling and execution. Jobs record a full Git commit, tool version and code fingerprint, validated inputs and dependencies. Priority, due time, health and one-job-per-project admission control apply. The native Tools workspace provides catalog browsing, inputs, progress, controls and evidence. Its navigation badge tracks active jobs.

Bubblewrap isolates processes and files. A seccomp filter blocks socket creation and io_uring. Committed source is staged independently of live checkouts. The runtime sees the tool code, the snapshot and a temporary home and output directory. Gateway state and workstation credentials stay outside. Review source before registering execution, and keep secrets out of commits and evidence.

The systemd template caps aggregate CPU, memory and process count. The worker checks host pressure, bounds wall time and file size, cleans scratch, and retains registered artifacts for 30 days by default. Reports and job metadata survive artifact expiry. Use dedicated service identities, project grants and quota-backed storage before expanding beyond the personal gateway or adding large artifacts.

| Tool ID | Evidence |
| --- | --- |
| project.inventory | Tracked file and byte counts, entry points, test and tool counts, asset formats. |
| godot.regression | Import and test timings, optional name filter, pass/fail counts, source locations and JSONL logs. |
| godot.audit | Inventory and the full registered tests/run_tests.gd suite. |
| blender.inspect | Mesh counts, vertices, triangles, UV presence, materials and world bounds for 1–64 assets in a committed directory. |

The audit flags unclassified Godot errors even when the runner exits zero. Recognized editor listener messages from network isolation are counted separately and retained in logs. Gameplay passes, networking scenarios and visual captures have separate launch requirements.

## CLI, API and rollout

```sh
python3 -B server/automation/studio.py catalog
printf '%s\n' '{"tool":"godot.regression","project":"cityswing","inputs":{"filter":"test_touch"}}' |
  python3 -B server/automation/studio.py enqueue
python3 -B server/automation/studio.py get JOB_ID
python3 -B server/automation/studio.py jobs --project cityswing
python3 -B server/automation/studio.py artifact JOB_ID regression.json
```

Requests accept a full commit SHA (defaults to HEAD), priority from −10 to 10, notBefore in Unix seconds, and dependsOn containing existing job IDs. Use health, pause, resume, cancel and retry for queue management. Pause applies to queued jobs. Cancellation tears down a running sandbox. Restart recovery marks running attempts interrupted and preserves queued work. Retry creates a new record on the original commit and revision. For a failed dependency, submit new downstream work pointing to its successful attempt.

The bearer-authenticated gateway exposes GET /api/automation/{catalog,health,jobs}, POST /api/automation/jobs, GET /api/automation/jobs/{id}, POST /api/automation/jobs/{id}/actions/{action}, and GET /api/automation/jobs/{id}/artifacts/{name}. Automation is opt-in on the personal Linux gateway. The CLI is available to agents with existing service-user shell access. Registration is a normal code review. Declare schemas, permissions and limits in catalog.py, add a handler in studio_tools.py, and use sdk.py for progress, subprocesses and evidence. Drain the queue before deploying new tool code. Jobs whose fingerprints differ require resubmission.

1. Use a disk-backed private data directory and run studio.py worker independently of the gateway. Requirements are Python 3.12+, Git, Bubblewrap with user namespaces, libseccomp and util-linux prlimit. Install Godot and Blender under the service user's ~/.local/bin or in a system binary directory.
2. Install deploy/musa-control-automation.service using the same user and checkout substitutions as the gateway. For custom locations, set MUSA_AUTOMATION_DATA and MUSA_AUTOMATION_PROJECTS on the worker and matching automation.dataDir and automation.projectRoot in the gateway config.
3. Set automation.enabled to true on the personal pilot gateway. Verify worker health, queue an inventory from the iPad, disconnect and reconnect to retrieve evidence. Build the app and validate on physical TestFlight hardware before broad rollout.

## Phases 2–6

| Phase | Implementation and acceptance |
| --- | --- |
| 2 · Consolidation | Adapt CitySwing capture and contact sheets, NEVER STOP gameplay/LCS verification and an unsigned export. Register reversible Blender presets. Produce a real visual comparison and build artifact. Keep signed macOS CI and explicit approval for publishing. |
| 3 · Development intelligence | Incrementally index Git blobs, symbols and source relationships in SQLite FTS. Add scoped briefings, error fingerprints, verified knowledge and a deduplicated defect queue. Verify a briefing and trace an imported defect to its report. |
| 4 · Visual station | Extend native views for comparative images, zoom, annotations and recordings. Add hash-based asset catalogs and benchmark history. Compare reproducible runs within the same hardware and renderer class. |
| 5 · Quality Compounding | Track shared technology and asset versions, compatibility and selective adoption. Reuse Workforce and worktrees for agent handovers. Trace one suspect defect across projects and verify a selective fix. Add MCP against the stable tool and evidence interface. |
| 6 · Production reliability | Add dedicated service identities, granular permissions and quotas. Drill interruption, reboot and artifact recovery. Verify the TestFlight pilot on physical devices and rehearse a release with approval. |

Keep existing publishing workflows in service during rollout. Measure time, compute, evidence size, outcomes and provider-reported tokens using equivalent tasks with and without automation. Deterministic runs use zero model calls. Quantifying savings requires a matched baseline.

## Pilot evidence

- WorldState inventory at 91e3ad7 completed.
- CitySwing's touch regression at 5b6ac0f passed all eight selected tests. Clean import took about 14 seconds and the test command took about 3 seconds.
- A headless Blender run inspected all 13 GLB files under CitySwing's assets/vehicles at 5b6ac0f.
- NEVER STOP's full audit at 25412da reported 53 passing tests. The audit retained runtime diagnostics and flagged the run. The source includes a deliberate corrupt-save test. Investigate the resource and allocator cleanup messages separately.
- Motion Sports at bd16a80 failed during clean import, with a missing TennisHUD type at tennis_game.gd lines 69 and 131. The adapter detected the failure despite Godot returning exit code zero.
- A CitySwing regression job was interrupted by killing the worker. After restart the job was marked interrupted. A retry on the same commit passed all eight selected tests and its artifact was retrievable.
