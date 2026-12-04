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

// MARK: - Where the tab's agent is

extension AgentDesktopTab {
    /// The folder the agent works in now (else where it started, else home).
    @MainActor func workdir(_ app: AppModel) -> String {
        let a = app.agent(sessionId)
        return a?.workdir ?? a?.cwd ?? app.homePath
    }
    /// The git repository the agent is in now, if any: its live repository,
    /// else the configured project it started in.
    @MainActor func repoProjectId(_ app: AppModel) -> String? {
        let a = app.agent(sessionId)
        if let r = a?.repo { return r.id }
        if let p = a?.project ?? projectId, let proj = app.project(p), !proj.isBuiltin, proj.git { return p }
        return nil
    }
}

/// A compact segmented switch used in app toolbars.
private struct AppModeSwitch: View {
    let options: [(String, String)]
    @Binding var selection: String
    var dark = false
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let value = options[i].0, title = options[i].1
                Button { selection = value } label: {
                    Text(title)
                        .font(.system(size: 11.5, weight: selection == value ? .semibold : .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 24)
                        .foregroundStyle(selection == value ? (dark ? Color.white : Theme.text) : (dark ? Color.white.opacity(0.55) : Theme.textDim))
                        .background(selection == value ? (dark ? Color.white.opacity(0.14) : Theme.bg) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(dark ? Color.white.opacity(0.06) : Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A slim toolbar under a window's title bar.
private struct AppToolbar<Content: View>: View {
    var dark = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(dark ? Color(Theme.terminalBg) : Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(dark ? Color.white.opacity(0.08) : Theme.line).frame(height: 1) }
    }
}

// MARK: - 1. Code App (Live Agent Editor + Manual Editing of Any File)

private struct DesktopCodeApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    @State private var mode: String = "live" // "live" | "manual"
    @State private var askingPath = false
    @State private var pathText = ""
    private var files: FilesState { FilesState.shared }
    private let root = Project.computerId

    private var agent: Agent? { app.agent(tab.sessionId) }

    /// The user's open file is the one the agent is writing right now.
    private var hasConcurrentEditRisk: Bool {
        guard mode == "manual", agent?.status == "working",
              let agentFile = tab.agentActiveFilePath,
              let manualOpen = files.openPath[root] else { return false }
        return agentFile == Project.computer.absolute(manualOpen)
    }

    var body: some View {
        VStack(spacing: 0) {
            AppToolbar {
                AppModeSwitch(options: [("live", "Agent"), ("manual", "Edit")], selection: $mode)
                    .onChange(of: mode) { _, next in
                        if next == "manual" { syncCurrentFileToManualEditor() }
                    }
                if mode == "manual", let open = files.openPath[root] {
                    Text(PathText.tilde(Project.computer.absolute(open), home: app.homePath))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 4)
                if mode == "live" && tab.engine.activeSurface == .codeSearch {
                    Button { tab.engine.activeSurface = .codeEditor } label: {
                        Label("Editor", systemImage: "doc.text").font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
                Button {
                    pathText = files.openPath[root].map { Project.computer.absolute($0) } ?? (tab.workdir(app) + "/")
                    askingPath = true
                } label: {
                    Image(systemName: "doc.badge.plus").font(.system(size: 12.5)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.textDim)
                .help("Open any file by path")
                .accessibilityLabel("Open file by path")
            }

            if hasConcurrentEditRisk {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.yellow)
                    Text("The agent is editing \(((tab.agentActiveFilePath ?? "this file") as NSString).lastPathComponent) right now. Saving may conflict; you'll be shown both versions.")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Watch") { mode = "live"; tab.returnToAgentControl() }
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accent).buttonStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Theme.yellow.opacity(0.14))
            }

            if mode == "manual" {
                if files.openPath[root] != nil {
                    FileViewerPanel(projectId: root)
                } else {
                    EmptyNote(icon: "doc.text", text: "No file open", detail: "Open a file from Files, or tap ＋ to open any path.")
                }
            } else if tab.engine.activeSurface == .codeSearch {
                LiveCodeSearchView(engine: tab.engine, action: tab.engine.currentAction)
            } else {
                LiveCodeEditorView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Theme.bg)
        .alert("Open File", isPresented: $askingPath) {
            TextField("/path/to/file", text: $pathText)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Open") { openPath(pathText) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Any file your account can read on this machine.") }
        .onChange(of: files.openPath[root]) { old, new in
            // Opening a file elsewhere (Files) switches the editor to it.
            if new != nil, new != old, tab.controlMode == .manual { mode = "manual" }
        }
    }

    private func openPath(_ raw: String) {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("~") { p = app.homePath + p.dropFirst() }
        if !p.hasPrefix("/") { p = tab.workdir(app) + "/" + p }
        guard let rel = Project.computer.relative(p) else { return }
        tab.takeManualControl()
        files.open(project: root, path: rel)
        mode = "manual"
    }

    private func syncCurrentFileToManualEditor() {
        tab.takeManualControl()
        if let path = tab.engine.openFiles.first?.path ?? tab.agentActiveFilePath, let rel = Project.computer.relative(path) {
            files.open(project: root, path: rel)
        }
    }
}

// MARK: - 2. Terminal App (Agent Command Stream + Interactive Shell)

private struct DesktopTerminalApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var mode: String = "stream" // "stream" | "ssh"

    var body: some View {
        VStack(spacing: 0) {
            AppToolbar(dark: true) {
                AppModeSwitch(options: [("stream", "Agent Commands"), ("ssh", "Shell")], selection: $mode, dark: true)
                    .onChange(of: mode) { _, next in
                        guard next == "ssh" else { return }
                        // A shell opens where the agent is working.
                        if TerminalStore.shared.sessions.isEmpty { TerminalStore.shared.newShell(directory: tab.workdir(app)) }
                    }
                Spacer(minLength: 4)
                if mode == "ssh" {
                    Button { TerminalStore.shared.newShell(directory: tab.workdir(app)) } label: {
                        Label("New shell here", systemImage: "plus").font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.75))
                    .help("New shell in \(PathText.tilde(tab.workdir(app), home: app.homePath))")
                }
            }

            if mode == "ssh" {
                TerminalSectionView()
            } else {
                LiveTerminalStageView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Color(Theme.terminalBg))
    }
}

// MARK: - 3. Files App (Finder-style browser for the whole machine)

private struct DesktopFilesApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var files = FilesState.shared
    @State private var confirmClose = false
    private let root = Project.computerId

    private var agent: Agent? { app.agent(tab.sessionId) }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if geo.size.width >= 640 {
                    sidebar.frame(width: 176)
                    Rectangle().fill(Theme.line).frame(width: 1)
                }
                AdaptiveSplit(masterWidth: min(320, geo.size.width * 0.42), showingDetail: files.openPath[root] != nil, backTitle: "Files",
                              onBack: {
                    if files.unsaved.contains(root) { confirmClose = true } else { withAnimation(.snappy(duration: 0.22)) { files.close(project: root) } }
                }) {
                    FileBrowser(projectId: root)
                } detail: {
                    FileViewerPanel(projectId: root)
                }
                .environment(\.compactLayout, geo.size.width < 640)
            }
        }
        .background(Theme.bg)
        .onAppear {
            if files.browsePath[root] == nil { reveal(dir: tab.workdir(app)) }
        }
        .onChange(of: tab.engine.currentAction?.id) { _, _ in
            guard tab.controlMode == .agent, let act = tab.engine.currentAction else { return }
            switch act.payload {
            case .openFile(_, let p, let line, _):
                if let rel = Project.computer.relative(p) { files.open(project: root, path: rel, line: line) }
            case .editFile(_, let p, _, _, _, _, _):
                if let rel = Project.computer.relative(p) { files.open(project: root, path: rel) }
            case .runCommand(_, let cmd, _, _, _, _, _, _, _):
                // `cd`/`ls`/`find`: show the folder the agent is looking at.
                guard act.surface == .fileBrowser, let target = LiveActivityInterpreter.navigationTarget(cmd) else { break }
                var dir = target
                if dir == "~" || dir.hasPrefix("~/") { dir = app.homePath + dir.dropFirst() }
                else if !dir.hasPrefix("/") { dir = (tab.workdir(app) as NSString).appendingPathComponent(dir) }
                reveal(dir: (dir as NSString).standardizingPath)
            default: break
            }
        }
        .onChange(of: agent?.workdir) { _, dir in
            // Follow the agent's navigation between folders and repositories.
            if tab.controlMode == .agent, let dir { reveal(dir: dir) }
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { files.close(project: root) }
        }
    }

    private func reveal(dir: String) {
        if let rel = Project.computer.relative(dir) { files.browsePath[root] = rel }
    }

    private var sidebar: some View {
        let configured = app.projects.filter { !$0.isBuiltin }.prefix(30)
        return List {
            Section("Agent") {
                sidebarRow("Working folder", "scope", tab.workdir(app))
                if let r = agent?.repo { sidebarRow(r.name, "arrow.triangle.branch", r.path) }
            }
            Section("Locations") {
                sidebarRow("Home", "house", app.homePath)
                sidebarRow("Computer", "desktopcomputer", "/")
            }
            if !configured.isEmpty {
                Section("Projects") {
                    ForEach(Array(configured)) { p in sidebarRow(p.name, p.icon, p.path) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.surface)
        .environment(\.defaultMinListRowHeight, 30)
    }

    private func sidebarRow(_ title: String, _ icon: String, _ path: String) -> some View {
        let rel = Project.computer.relative(path) ?? ""
        let on = files.browsePath[root] == rel
        return Button {
            tab.takeManualControl()
            files.browsePath[root] = rel
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.accent : Theme.text)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .listRowBackground(on ? Theme.accent.opacity(0.10) : Color.clear)
    }
}

// MARK: - 4. Photos App (Live Agent Visuals + Screenshot Gallery)

private struct DesktopPhotosApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var mode: String = "live" // "live" | "gallery"

    /// Captures of the repository the agent is in (all captures when none).
    private var galleryProject: String? {
        let a = app.agent(tab.sessionId)
        if let p = a?.project, let proj = app.project(p), !proj.isBuiltin { return p }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            AppToolbar {
                AppModeSwitch(options: [("live", "This Session"), ("gallery", "All Captures")], selection: $mode)
                Spacer(minLength: 4)
                if mode == "live", !tab.engine.sessionImages.isEmpty {
                    Text("\(tab.engine.sessionImages.count) image\(tab.engine.sessionImages.count == 1 ? "" : "s")")
                        .font(.system(size: 11)).foregroundStyle(Theme.textFaint)
                }
            }
            if mode == "gallery" {
                ScreenshotGallery(project: galleryProject)
            } else {
                LiveVisualStageView(engine: tab.engine, action: tab.engine.currentAction)
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - 5. GitHub App (whichever repository the agent is in)

private struct DesktopGitHubApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    @State private var subTab = "changes"
    /// A repository the user picked; nil = follow the agent's repository.
    @State private var chosen: String? = nil

    private var agent: Agent? { app.agent(tab.sessionId) }
    private var projectId: String? { chosen ?? tab.repoProjectId(app) }
    private var github: String? {
        guard let id = projectId else { return nil }
        if agent?.repo?.id == id { return agent?.repo?.github }
        return app.project(id)?.github
    }
    private var repoName: String {
        guard let id = projectId else { return "No repository" }
        if agent?.repo?.id == id { return agent?.repo?.name ?? id }
        return app.project(id)?.name ?? id
    }

    private var tabs: [(value: String, title: String)] {
        var t: [(value: String, title: String)] = [("changes", "Changes"), ("history", "Commits"), ("branches", "Branches"), ("builds", "Builds")]
        if github != nil { t += [("ci", "Actions"), ("prs", "Pull Requests")] }
        return t
    }

    var body: some View {
        VStack(spacing: 0) {
            AppToolbar {
                Menu {
                    Button { chosen = nil } label: {
                        Label("Follow the agent" + (agent?.repo.map { " (\($0.name))" } ?? ""), systemImage: chosen == nil ? "checkmark" : "scope")
                    }
                    Divider()
                    ForEach(app.projects.filter { $0.git && !$0.isBuiltin }) { p in
                        Button { chosen = p.id } label: {
                            if chosen == p.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .semibold))
                        Text(repoName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.textFaint)
                    }
                    .foregroundStyle(Theme.text)
                }
                .accessibilityIdentifier("github.repo")
                if chosen == nil && agent?.repo != nil {
                    Text("following agent").font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                }
                Spacer(minLength: 0)
            }
            if let projectId {
                ChipPicker(options: tabs, selection: $subTab)
                    .background(Theme.surface)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                Group {
                    switch subTab {
                    case "history": GitHistory(projectId: projectId)
                    case "branches": GitBranches(projectId: projectId)
                    case "builds": BuildsPanel(projectId: projectId)
                    case "ci":
                        if let repo = github { CIRuns(repo: repo) } else { EmptyNote(icon: "bolt.circle", text: "No GitHub remote") }
                    case "prs":
                        if let repo = github { PullRequests(repo: repo) } else { EmptyNote(icon: "arrow.triangle.pull", text: "No GitHub remote") }
                    default: GitPanel(projectId: projectId)
                    }
                }
                .id("\(projectId)/\(subTab)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyNote(icon: "arrow.triangle.branch", text: "Not in a Git repository",
                          detail: "The agent is in \(PathText.tilde(tab.workdir(app), home: app.homePath)). Git appears here as soon as it works inside a repository, or pick one above.")
            }
        }
        .background(Theme.bg)
        .onChange(of: tab.repoProjectId(app)) { _, _ in
            if !tabs.contains(where: { $0.value == subTab }) { subTab = "changes" }
        }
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
    /// Dev-server previews belong to the configured project the agent is in.
    private var projectId: String {
        if let p = app.agent(tab.sessionId)?.project, let proj = app.project(p), !proj.isBuiltin { return p }
        return ""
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
        GeometryReader { geo in
            if let agent = app.agent(tab.sessionId) {
                AgentDetail(agent: agent, onBack: nil, embedded: true, approvalCap: max(130, geo.size.height * 0.42)).id(agent.id)
                    .environment(\.compactLayout, geo.size.width < 600)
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
