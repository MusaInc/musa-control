import SwiftUI
import WebKit

/// Routes each `DesktopAppKind` window to its real, functional application view
/// backed by the tab's independent `LiveActivityEngine`, project, and agent session.
struct DesktopAppContentView: View {
    let kind: DesktopAppKind
    let tab: AgentDesktopTab

    var body: some View {
        switch kind {
        case .code:
            DesktopCodeApp(tab: tab)
        case .terminal:
            DesktopTerminalApp(tab: tab)
        case .files:
            DesktopFilesApp(tab: tab)
        case .photos:
            DesktopPhotosApp(tab: tab)
        case .github:
            DesktopGitHubApp(tab: tab)
        case .browser:
            DesktopBrowserApp(tab: tab)
        case .chat:
            DesktopChatApp(tab: tab)
        case .remoteDesktop:
            DesktopRemoteApp(tab: tab)
        }
    }
}

// MARK: - 1. Code App (Live Animated Editor + Search + Manual Edit with Concurrent Warning)

private struct DesktopCodeApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    @State private var mode: String = "live" // "live" | "manual"

    private var agent: Agent? { app.agent(tab.sessionId) }
    private var projectId: String { tab.projectId ?? agent?.project ?? app.activeProjectId ?? "" }

    private var hasConcurrentEditRisk: Bool {
        guard mode == "manual",
              agent?.status == "working",
              let agentFile = tab.agentActiveFilePath,
              let manualOpen = FilesState.shared.openPath[projectId] else { return false }
        return agentFile.hasSuffix(manualOpen) || manualOpen.hasSuffix((agentFile as NSString).lastPathComponent)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Mode", selection: $mode) {
                    Text("Live Agent").tag("live")
                    Text("Manual Edit").tag("manual")
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .onChange(of: mode) { _, next in
                    if next == "manual" {
                        tab.takeManualControl()
                        syncCurrentFileToManualEditor()
                    }
                }

                Spacer()

                if mode == "live" && tab.engine.activeSurface == .codeSearch {
                    Button {
                        tab.engine.activeSurface = .codeEditor
                    } label: {
                        Label("Back to Editor", systemImage: "doc.text")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if hasConcurrentEditRisk {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.yellow)
                    Text("Agent is actively modifying \((tab.agentActiveFilePath ?? "this file") as NSString).lastPathComponent — manual saves may conflict.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Spacer()
                    Button("Watch Live") { mode = "live"; tab.returnToAgentControl() }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.yellow.opacity(0.16))
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.yellow.opacity(0.4)).frame(height: 1) }
            }

            if mode == "manual" {
                if !projectId.isEmpty {
                    FileViewerPanel(projectId: projectId)
                } else {
                    EmptyNote(icon: "doc.text", text: "No project selected")
                }
            } else if tab.engine.activeSurface == .codeSearch {
                LiveCodeSearchView(engine: tab.engine, action: tab.engine.currentAction)
            } else {
                LiveCodeEditorView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Theme.bg)
    }

    private func syncCurrentFileToManualEditor() {
        guard !projectId.isEmpty else { return }
        app.filesProject = projectId
        if let first = tab.engine.openFiles.first {
            let rel = app.locate(first.path)?.rel ?? first.path
            FilesState.shared.open(project: projectId, path: rel)
        }
    }
}

// MARK: - 2. Terminal App (Live Agent Stream + Real Interactive SSH Shell)

private struct DesktopTerminalApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var mode: String = "stream" // "stream" | "ssh"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Terminal", selection: $mode) {
                    Text("Agent Output").tag("stream")
                    Text("Interactive SSH").tag("ssh")
                }
                .pickerStyle(.segmented)
                .frame(width: 230)
                .onChange(of: mode) { _, next in
                    if next == "ssh" { tab.takeManualControl() }
                }

                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color(Theme.terminalBg))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }

            if mode == "ssh" {
                TerminalSectionView()
            } else {
                LiveTerminalStageView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Color(Theme.terminalBg))
    }
}

// MARK: - 3. Files App (Finder-Inspired Browser Auto-Following Agent Files)

private struct DesktopFilesApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    private var projectId: String {
        tab.projectId ?? app.agent(tab.sessionId)?.project ?? app.activeProjectId ?? ""
    }

    var body: some View {
        Group {
            if !projectId.isEmpty {
                FilesSectionView()
                    .onAppear {
                        app.filesProject = projectId
                    }
                    .onChange(of: tab.engine.currentAction?.id) { _, _ in
                        guard tab.controlMode == .agent, let act = tab.engine.currentAction else { return }
                        if case .openFile(_, let p, let line, _) = act.payload {
                            let rel = app.locate(p)?.rel ?? p
                            FilesState.shared.open(project: projectId, path: rel, line: line)
                        } else if case .editFile(_, let p, _, _, _, _, _) = act.payload {
                            let rel = app.locate(p)?.rel ?? p
                            FilesState.shared.open(project: projectId, path: rel)
                        }
                    }
            } else {
                EmptyNote(icon: "folder", text: "No project directory", detail: "Select a project when creating a tab to browse its files.")
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - 4. Photos App (Live Agent Visuals + Full Screenshot Gallery)

private struct DesktopPhotosApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var mode: String = "live" // "live" | "gallery"

    private var projectId: String {
        tab.projectId ?? app.agent(tab.sessionId)?.project ?? app.activeProjectId ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Photos", selection: $mode) {
                    Text("Live Session").tag("live")
                    Text("All Captures").tag("gallery")
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if mode == "gallery" {
                ScreenshotGallery(project: projectId.isEmpty ? nil : projectId)
            } else {
                LiveVisualStageView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - 5. GitHub App (Git Status, Commits, Branches, Builds, Actions & PRs)

private struct DesktopGitHubApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var subTab = "changes"

    private var projectId: String {
        tab.projectId ?? app.agent(tab.sessionId)?.project ?? app.activeProjectId ?? ""
    }
    private var project: Project? { app.project(projectId) }

    private var tabs: [(value: String, title: String)] {
        var t: [(value: String, title: String)] = [
            ("changes", "Changes"),
            ("history", "Commits"),
            ("branches", "Branches"),
            ("builds", "Builds"),
        ]
        if project?.github != nil {
            t += [("ci", "Actions"), ("prs", "PRs")]
        }
        return t
    }

    var body: some View {
        VStack(spacing: 0) {
            if !projectId.isEmpty {
                ChipPicker(options: tabs, selection: $subTab)
                    .background(Theme.surface)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

                Group {
                    switch subTab {
                    case "history": GitHistory(projectId: projectId)
                    case "branches": GitBranches(projectId: projectId)
                    case "builds": BuildsPanel(projectId: projectId)
                    case "ci":
                        if let repo = project?.github { CIRuns(repo: repo) }
                        else { EmptyNote(icon: "bolt.circle", text: "No GitHub repository linked") }
                    case "prs":
                        if let repo = project?.github { PullRequests(repo: repo) }
                        else { EmptyNote(icon: "arrow.triangle.pull", text: "No GitHub repository linked") }
                    default: GitPanel(projectId: projectId)
                    }
                }
                .id("\(projectId)/\(subTab)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyNote(icon: "arrow.triangle.branch", text: "No Git repository", detail: "Open a project tab to inspect repository status, diffs and GitHub Actions.")
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - 6. Browser App (Real Browsing + Agent Navigations + Local Previews)

private struct DesktopBrowserApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    @State private var controller = PreviewController()
    @State private var editing: String = ""
    @FocusState private var addressFocused: Bool

    private var browser: DesktopBrowserState { tab.browser }
    private var agentName: String { app.agent(tab.sessionId)?.agentName ?? "The agent" }
    private var projectId: String {
        tab.projectId ?? app.agent(tab.sessionId)?.project ?? app.activeProjectId ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let held = browser.heldAgentURL {
                notice(icon: "hand.raised.fill", tint: Theme.yellow,
                       text: "\(agentName) opened a link that looks single-use (it carries a code or token), so it was not reopened here.",
                       action: "Open anyway") {
                    tab.takeManualControl()
                    browser.open(held, by: .user)
                }
                .accessibilityIdentifier("browser.held")
            }
            if case .agent = browser.source, !browser.showingPreview {
                notice(icon: "safari", tint: Theme.accent,
                       text: "Opened by \(agentName) · reloaded on this \(Device.name) from the agent's own navigation",
                       action: nil, perform: nil)
                    .accessibilityIdentifier("browser.agentSource")
            }
            if let e = controller.error, !browser.showingPreview {
                Text(e).font(Theme.caption).foregroundStyle(Theme.red).padding(.horizontal, 10).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            content
        }
        .background(Theme.bg)
        .onAppear { editing = browser.address }
        .onChange(of: browser.address) { _, next in if !addressFocused { editing = next } }
        .onChange(of: controller.currentURL) { _, next in
            guard !addressFocused, let next else { return }
            editing = Self.display(next)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            IconButton(systemName: "chevron.left", help: "Back", tint: controller.canGoBack ? Theme.textDim : Theme.textFaint.opacity(0.4)) {
                tab.takeManualControl(); controller.goBack()
            }
            .disabled(!controller.canGoBack || browser.showingPreview)
            IconButton(systemName: "chevron.right", help: "Forward", tint: controller.canGoForward ? Theme.textDim : Theme.textFaint.opacity(0.4)) {
                tab.takeManualControl(); controller.goForward()
            }
            .disabled(!controller.canGoForward || browser.showingPreview)
            IconButton(systemName: controller.loading ? "xmark" : "arrow.clockwise", help: controller.loading ? "Stop" : "Reload (⌘R)") {
                if controller.loading { controller.webView?.stopLoading() } else { controller.reload() }
            }
            .keyboardShortcut("r", modifiers: .command)

            HStack(spacing: 6) {
                Image(systemName: browser.url?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                TextField("Search or enter address", text: $editing)
                    .font(.system(size: 12.5))
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { go(editing) }
                    .accessibilityIdentifier("browser.address")
                if controller.loading {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(addressFocused ? Theme.accent.opacity(0.6) : Theme.line, lineWidth: 1))

            Menu {
                if !tab.engine.webVisits.isEmpty {
                    Section("Opened by \(agentName)") {
                        ForEach(tab.engine.webVisits.reversed()) { v in
                            if let u = v.url {
                                Button { tab.takeManualControl(); browser.open(u, by: .user) } label: {
                                    Label(Self.shortURL(u), systemImage: "safari")
                                }
                            } else if let q = v.query {
                                Button { tab.takeManualControl(); go(q) } label: {
                                    Label("Search: \(q)", systemImage: "magnifyingglass")
                                }
                            }
                        }
                    }
                }
                if !projectId.isEmpty {
                    Button { tab.takeManualControl(); browser.showingPreview = true } label: {
                        Label("Project previews (dev servers)", systemImage: "play.rectangle")
                    }
                }
                if let u = controller.currentURL, u.scheme == "https" || u.scheme == "http" {
                    ShareLink(item: u) { Label("Share page", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 28, height: 28)
            }
            .accessibilityIdentifier("browser.history")
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    @ViewBuilder
    private var content: some View {
        if browser.showingPreview && !projectId.isEmpty {
            PreviewPanel(projectId: projectId)
        } else if let url = browser.url {
            BrowserPageView(url: url, token: browser.loadToken, controller: controller)
        } else {
            startPage
        }
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Browser")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text("Pages \(agentName) fetches or navigates to appear here automatically. You can also browse documentation, sites and this project's running dev servers.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textDim)
                if !projectId.isEmpty {
                    Button {
                        tab.takeManualControl(); browser.showingPreview = true
                    } label: {
                        Label("Open project preview", systemImage: "play.rectangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .accessibilityIdentifier("browser.preview")
                }
                if !tab.engine.webVisits.isEmpty {
                    Text("OPENED BY \(agentName.uppercased())")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                        .padding(.top, 6)
                    ForEach(tab.engine.webVisits.reversed()) { v in
                        Button {
                            tab.takeManualControl()
                            if let u = v.url { browser.open(u, by: .user) } else if let q = v.query { go(q) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: v.url != nil ? "safari" : "magnifyingglass")
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.url.map(Self.shortURL) ?? v.query ?? "")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text("\(v.tool) · \(Fmt.time(v.ts))")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Theme.textFaint)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func notice(icon: String, tint: Color, text: String, action: String?, perform: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(tint)
            Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.textDim).lineLimit(2)
            Spacer(minLength: 6)
            if let action, let perform {
                Button(action, action: perform)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.10))
        .overlay(alignment: .bottom) { Rectangle().fill(tint.opacity(0.25)).frame(height: 1) }
    }

    private func go(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        tab.takeManualControl()
        addressFocused = false
        browser.open(text, by: .user)
    }

    /// mcpreview://5173/path is shown as the address the agent used: localhost:5173/path.
    static func display(_ url: URL) -> String {
        guard url.scheme == "mcpreview", let port = url.host else { return url.absoluteString }
        var out = "http://localhost:\(port)\(url.path.isEmpty ? "/" : url.path)"
        if let q = url.query { out += "?\(q)" }
        return out
    }

    static func shortURL(_ raw: String) -> String {
        guard let u = URL(string: raw), let host = u.host else { return raw }
        let path = u.path == "/" ? "" : u.path
        return host + path
    }
}

/// A WKWebView that loads only on explicit navigations (`token` changes), so
/// in-page navigation, back/forward and SwiftUI re-renders never reset the page.
/// Local dev servers load through the gateway's authenticated mcpreview proxy.
private struct BrowserPageView: UIViewRepresentable {
    @Environment(AppModel.self) private var app
    let url: URL
    let token: Int
    let controller: PreviewController

    final class Coordinator { var token: Int = .min }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(PreviewSchemeHandler(client: app.client), forURLScheme: "mcpreview")
        cfg.allowsInlineMediaPlayback = true
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = controller
        w.allowsBackForwardNavigationGestures = true
        w.isInspectable = true
        controller.webView = w
        context.coordinator.token = token
        w.load(URLRequest(url: url))
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        guard context.coordinator.token != token else { return }
        context.coordinator.token = token
        w.load(URLRequest(url: url))
    }
}

// MARK: - 7. Agent Chat App (Full Real-Time Conversation & Approvals)

private struct DesktopChatApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    var body: some View {
        Group {
            if let agent = app.agent(tab.sessionId) {
                AgentDetail(agent: agent, onBack: nil).id(agent.id)
            } else {
                EmptyNote(
                    icon: "bubble.left.and.bubble.right",
                    text: "Connecting to agent session…",
                    detail: "Conversation, streaming replies and approvals appear here as soon as the session reports in."
                )
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - 8. Remote Desktop App (Optional VNC Stream)

private struct DesktopRemoteApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    var body: some View {
        DesktopPane(chrome: .full)
            .onAppear {
                if !app.desktop.active {
                    app.desktop.open(client: app.client, machine: app.activeMachine?.id, presentation: .split)
                }
            }
    }
}
