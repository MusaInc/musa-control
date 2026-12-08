# Session desktop handoff

The implementation is on `workspace-overhaul`. The two-session acceptance run used an isolated gateway instance on the VPS, real Codex app-server processes, tmux PTYs and disposable Git checkouts. Production rollout and Apple device sign-off are pending.

## Baseline

At `d4e8b7b`, the gateway suite passed 61 checks with one optional image fixture skipped in 36.1 seconds. The tab chooser already supported starting from home. The desktop Shell selected from a machine-wide TerminalStore, Files and Code shared document state, and the active desktop view was destroyed on tab switches. The browser authorized dev servers by checkout. Project-wide events could also enter another tab’s history.

## Implementation

- Desktop shells now attach over the authenticated gateway to a tmux pane owned by the tab. Bash command records carry the starting directory, bounded output, elapsed time and exit status. Other shells retain the raw PTY. Explicit close stops and verifies the user systemd scopes, sweeps the process tree and inherited session marker, removes the pane and checks termination before dismissing the tab.
- The iOS desktop keeps visited views and per-tab document state. Code retains drafts and checks the loaded SHA at save. The Computer file browser uses the account’s filesystem permissions. A shared-checkout warning offers a new detached worktree at HEAD.
- Command output can open files and archived renders. The Photos viewer supports a thumbnail while the original loads, selection of a newer render, and original-file export. Chat can page backwards through its history. History stepping suppresses live navigation callbacks. The CLI’s local model catalog supplies Codex choices when available.
- Terminal and Chat can open confirmed session listeners in Browser. The gateway checks ownership before forwarding. The iPhone entry point uses the same desktop tabs with one focused app. Existing layout records and legacy machine-terminal preferences remain readable.

## VPS results

| Check | Observation |
| --- | --- |
| Agent context | Two real Codex sessions started at the test account home. One used apply_patch in two repositories. Both edit events had the expected paths, the first session’s reported repository changed, and the second remained at home. |
| PTY and renders | Checked 93 × 29 resize, Enter, Ctrl-C, Tab completion, arrow recall and an Escape/save cycle in vi. Two renders printed the same relative filename containing a space. The authenticated image downloads matched their respective source bytes. |
| Ownership | A detached loopback HTTP server survived disconnect and reattach. A request through the other session received 403. An unauthenticated request received 401. Explicit close removed the listener and the other shell continued accepting input. |
| Concurrent work | Simultaneous saves through checkout and Computer paths produced one success and one 409 carrying the winning content. The new worktree contained HEAD while the original branch and dirty file stayed intact. |
| Output | In the final two-runtime run, shell completion after an 80,000-line burst was observed at 121 ms with 120 ms polling. Combined gateway and test-process RSS rose 7.8 MiB over that interval. Ten alternating PTY reattachments took 1.328 seconds total. |
| Checks | 63 gateway tests passed, including original WorldState image records. All 18 cloud tests and 3 Python automation tests passed. The existing packaging workflow produced the companion archive. |

## Release status

The native changes have been syntax-checked on Linux. Xcode compilation, iPad and iPhone interaction tests, real Photos permission flows, hardware-keyboard behavior, iOS memory and frame times, and a signed IPA remain unverified. The existing private signing mirror and macOS workflow are available. The approved release path is the private mirror with TestFlight upload disabled.

The VPS test used systemd user scopes. A detached HTTP server that cleared its environment remained identifiable and was removed on close. Hosts without a user systemd manager fall back to the process tree and inherited marker. Reparented descendants that also clear the marker fall outside that fallback. Browser HTTP forwarding was exercised against a real server. Browser HMR and desktop-only remote-control interaction still need device verification.
