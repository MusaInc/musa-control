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

// MARK: - 6. Browser App (Local Project Previews + Real Web Browsing)

private struct DesktopBrowserApp: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab

    @State private var mode: String = "preview" // "preview" | "web"
    @State private var urlInput: String = "https://github.com"
    @State private var loadedURL: URL? = URL(string: "https://github.com")

    private var projectId: String {
        tab.projectId ?? app.agent(tab.sessionId)?.project ?? app.activeProjectId ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Source", selection: $mode) {
                    Text("Local Preview").tag("preview")
                    Text("Web").tag("web")
                }
                .pickerStyle(.segmented)
                .frame(width: 190)

                if mode == "web" {
                    TextField("Enter https:// URL…", text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { navigateWeb() }
                    Button("Go") { navigateWeb() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                } else {
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if mode == "web" {
                if let url = loadedURL {
                    SimpleDesktopWebView(url: url)
                } else {
                    EmptyNote(icon: "globe", text: "Enter a URL to browse")
                }
            } else if !projectId.isEmpty {
                PreviewPanel(projectId: projectId)
            } else {
                EmptyNote(icon: "safari", text: "Local Previews", detail: "Running dev servers in this tab's project appear here automatically.")
            }
        }
        .background(Theme.bg)
    }

    private func navigateWeb() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        if let u = URL(string: normalized) {
            loadedURL = u
        }
    }
}

private struct SimpleDesktopWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.load(URLRequest(url: url))
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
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
