# Live workspace update

The studio opens at the latest evidence and renders new transcript events immediately. The replay scrubber is removed from the agent screen. Code no longer uses the dissolve/scan shaders or a moving camera. The top panel retains the latest complete agent message while files, commands, test results and pictures change below it; longer text scrolls and supports selection.

The work-surface picker includes the workspace, remote browser/game desktop, agent screenshots and project preview. Follow switches surfaces on real transcript hints; choosing a surface manually disables Follow so logging in is not interrupted by the next event. Desktop Control takes one tap, with typing, paste, Tab, Enter and Escape available in full screen too. The display picker lists browser and Xvfb/game displays. `DISPLAY=:N` in a command selects that display; otherwise browser tools use the shared desktop. A headless browser or headless game has no visible desktop to stream. Screenshots appear only when the agent actually captures/opens them. This cannot stream a native iOS simulator from Linux.

New tasks default to the saved **Unattended · no approvals** choice. Claude uses `--dangerously-skip-permissions`, Codex uses `--dangerously-bypass-approvals-and-sandbox`, Gemini uses `--approval-mode yolo`. This permits commands and edits across the machine, including outside the project. The picker still offers asking, edit acceptance and planning/read-only modes. The API retains its asking default for existing clients. Running sessions keep the mode they started with; login, account trust, enterprise policy and human questions may still require input. No prompt auto-clicker was added.

## Tokens

Musa launches the installed agent CLI in tmux. It does not call a model to render the studio, summarize progress or drive the UI. Transcript reads, file requests, screenshots displayed on the device and VNC traffic add network/CPU work, but no model tokens. The same CLI, model, configuration, prompt and history should therefore have comparable model usage over Musa and SSH. This is an architectural comparison, not a measured claim of equal billing per run. Agent decisions, tool output, image input, retries and resumed context can change usage. Images explicitly sent to the agent still count as normal model input. No token savings are claimed.

## Verification

The gateway tests exercise actual tmux launches with capture-only fake CLIs, checking all three unattended modes, literal shell-safe prompts, and the unchanged API default. UI coverage checks a persistent narration panel, absence of the scrubber and switching to the desktop in both iPad orientations. iOS compilation and simulator rendering require the macOS GitHub runner; this Linux host cannot validate those locally.

## Studio dashboard and original Live Work

Studio is the primary native workspace. Overview links real gateway projects, recent edits, screenshots, resource health and builds. Agent conversations, quick file editing, Git and Builds, and remote desktop reuse their existing views and gateway permissions. Project versions appear when they can be read from local project metadata. They are local versions, not a claim about what is published.

The original web dashboard remains responsible for the authenticated VPS Chromium session, Playwright observer and command classifier, tmux shell, captured command output, and final verification. Its native adapter listens on a private Unix socket at `workspace/.musa-live-work/native/control.sock`. The personal Musa Control gateway requires normal paired-device authentication and validates same-user ownership and private permissions before connecting. Hosted and relayed connections cannot access the adapter. The socket has no generic command or proxy operation.

### Embedding and handoff

Open ChatGPT in the Live Work panel to use WebKit's scrolling, typing and text selection. The app maintains a dedicated persistent WebKit profile. Sign in with the same ChatGPT account and workspace used on the VPS. The gateway shares only a confirmed ChatGPT conversation address. It never sends the VPS browser's sign-in or cookies to the iPad. The VPS and iPad maintain independent browser sessions.

During automation, the native activity panel displays the observed transcript, command review and terminal evidence. The embedded browser can follow the confirmed conversation address. Use Reload conversation to fetch messages that have reached ChatGPT. The in-app takeover pauses automation before enabling browser input. Resume checks the same reloaded VPS conversation against the confirmed handoff. A manual change leaves the job paused so an old command cannot run against a different reply. Use in-app guidance when the server should deliver a message on the automated thread.

Identity providers may restrict embedded browser sign-in. The browser menu offers Safari and the existing VPS browser, including when a person needs to complete VPS verification. VNC remains the route for graphical applications. The existing web dashboard Voice flow remains available. Embedded voice relies on support in ChatGPT, WebKit and the device, and is subject to microphone permission.

### Deployment and validation

Deploy the web dashboard adapter and gateway revisions together. Both services must run as the same studio user and the dashboard must be able to write its existing Live Work state directory. A custom gateway socket can be set with `liveWork.socketPath`. The native route returns an unavailable state while the dashboard adapter is down. The browser profile and existing web workflows are independent of a gateway restart.

An isolated paired-device pilot verified the real `RFB 003.008` handshake on display :99. Chromium initially answered at browser level while its ChatGPT page did not answer renderer-level CDP requests. Restarting Chromium restored Playwright access and exposed a human verification screen. The adapter surfaces that requirement and avoids starting a task while the known check is present. The final conversation and command-result exchange needs a signed-in browser with the check completed. Simulator coverage does not establish account sign-in or WebKit voice behavior on a physical device.
