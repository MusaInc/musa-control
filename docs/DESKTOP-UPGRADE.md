# Session desktop handoff

The implementation is on `workspace-overhaul`. The two-session acceptance run used an isolated gateway instance on the VPS, real Codex app-server processes, tmux PTYs and disposable Git checkouts. The private macOS workflow produced a signed iOS build. Production rollout and physical-device sign-off are pending.

## Baseline

At `d4e8b7b`, the gateway suite passed 61 checks with one optional image fixture skipped in 36.1 seconds. The tab chooser already supported starting from home. The desktop Shell selected from a machine-wide TerminalStore, Files and Code shared document state, and the active desktop view was destroyed on tab switches. The browser authorized dev servers by checkout. Project-wide events could also enter another tab’s history.

## Implementation

- Desktop shells now attach over the authenticated gateway to a tmux pane owned by the tab. Bash command records carry the starting directory, bounded output, elapsed time and exit status. Other shells retain the raw PTY. Explicit close stops and verifies the user systemd scopes, sweeps the process tree and inherited session marker, removes the pane and checks termination before dismissing the tab.
- The iOS desktop keeps visited views and per-tab document state. Code retains drafts and checks the loaded SHA at save. The Computer file browser uses the account’s filesystem permissions. A shared-checkout warning offers a new detached worktree at HEAD.
- Command output can open files and archived renders. The Photos viewer supports a thumbnail while the original loads, selection of a newer render, and original-file export. Chat can page backwards through its history. History stepping suppresses live navigation callbacks. The CLI’s local model catalog supplies Codex choices when available.
- Terminal and Chat can open confirmed session listeners in Browser. The gateway checks ownership before forwarding. The iPhone entry point uses the same desktop tabs with one focused app. Existing layout records and legacy machine-terminal preferences remain readable.

## Image failure and reproduction

The failing path involved a command printing a bare relative filename with a space, followed by another render overwriting that filename. The desktop now records the command's starting directory, checks its referenced files, archives each confirmed image, and gives each version its own URL. An open historical image can keep showing the original bytes. Files uses the current file's version for its raw-image request. Photos can show the thumbnail while loading the original and retry a failed download.

The regression prints `my render.png` from a real Bash PTY after generating a red frame, then prints it again after replacing it with a blue frame. It resolves both through the command file route, reads the authenticated image bytes and checks the archived version after replacement. Separate gateway checks exercise delayed writes, missing images, retry, and original agent image records.

For a real-provider run, set `MUSA_TEST_CODEX` to the authenticated Codex binary and `MUSA_TEST_MODEL` to an available model. Set `MUSA_TEST_LIVE_EDIT=1` to run the two-repository edit demonstration. From `server/`, run `npm test`. The real-provider edit demonstration uses ordinary agent turns. Follow and replay add no model requests.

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

The private mirror built and exported Musa Control 0.6.1 (33) from `0400c2a` with Xcode 26. The export uses App Store distribution and contains the companion bundle. TestFlight upload was disabled. The IPA SHA-256 is `2d426153f1cf2a089b18eb3f2dd52410617454ced3a3de3c034d6b4b861f23a6`. [Private build, screenshots and export](https://github.com/abdulmusa9812-bot/MusaControl/actions/runs/48070831785)

All 45 native unit tests, 11 iPad UI tests and 3 iPhone UI tests passed. The iPad Pro 13-inch (M4) simulator exercised window tiling and snapping, the agent chooser, tab switching, Browser input, manual takeover and resume. The iPhone 16 Pro Max simulator exercised the chooser and focused apps. A regression found that an inactive tab could expose a disabled address field. Each desktop now retains its hosting controller and only the selected controller is mounted. A UI assertion checks that exactly one Terminal dock button is reachable after switching. The native replay regression verifies that history stepping dispatches no desktop navigation.

| iPad simulator measurement | Three measured iterations |
| --- | --- |
| 8,000 ANSI-colored lines fed to the terminal emulator | 99 ms mean. The test host's mean peak physical memory was 67.9 MB. This measures emulator ingestion, excluding network transfer and screen presentation. |
| Ten UI-driven switches between two warmed desktops | 5.684 s mean, including XCTest tap synthesis and idle waits. Mean app peak physical memory was 118.2 MB, with a mean change of +0.21 MB per ten switches. |

Simulator UI tests used recorded gateway fixtures. The live two-agent VPS test exercised the gateway independently. A physical iPad connected to this VPS, Photos save permissions, a hardware keyboard and device frame times remain unverified. The production gateway was not restarted.

The VPS test used systemd user scopes. A detached HTTP server that cleared its environment remained identifiable and was removed on close. Hosts without a user systemd manager fall back to the process tree and inherited marker. Reparented descendants that also clear the marker fall outside that fallback. Browser HTTP forwarding was exercised against a real server. Browser HMR and desktop-only remote-control interaction still need device verification.
