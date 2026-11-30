import SwiftUI
import UniformTypeIdentifiers

/// Chrome-inspired top tab bar where each tab is one independent AI agent
/// session and its own virtual desktop. Closing a tab strictly terminates the
/// server-side agent session and verifies termination before removing the tab.
struct ChromeTabBar: View {
    @Environment(AppModel.self) private var app
    @Binding var showNewTabSheet: Bool

    @State private var closingTab: AgentDesktopTab? = nil
    @State private var closingInProgress: Set<String> = []
    @State private var closeError: String? = nil
    @State private var renamingTab: AgentDesktopTab? = nil
    @State private var renameText: String = ""
    @State private var draggingTabId: String? = nil

    private var store: DesktopTabStore { app.desktopTabs }

    var body: some View {
        HStack(spacing: 0) {
            // App mark
            Image("SidebarMark")
                .resizable()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.leading, 12)
                .padding(.trailing, 8)

            // Chrome-style scrollable tab strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(store.tabs.enumerated()), id: \.element.id) { idx, tab in
                        tabChip(tab, index: idx)
                            .onDrag {
                                draggingTabId = tab.id
                                return NSItemProvider(object: tab.id as NSString)
                            }
                            .onDrop(of: [.text], delegate: TabDropDelegate(
                                targetTabId: tab.id,
                                store: store,
                                draggingTabId: $draggingTabId
                            ))
                    }

                    // New Tab (+) button
                    Button {
                        showNewTabSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textDim)
                            .frame(width: 28, height: 28)
                            .background(Theme.hover.opacity(0.6), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .padding(.leading, 4)
                    .help("New agent desktop tab (⌘T)")
                    .accessibilityIdentifier("tab.new")
                }
                .padding(.top, 5)
                .padding(.trailing, 8)
            }

            Spacer(minLength: 8)

            // Machine switcher & Settings
            HStack(spacing: 6) {
                Button {
                    app.sheet = .machines
                } label: {
                    HStack(spacing: 6) {
                        ConnectionDot()
                        Text(app.activeMachine?.name ?? "Computers")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textDim)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(Theme.hover.opacity(0.55), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Machines & AI accounts")
                .accessibilityIdentifier("machine.switcher")

                IconButton(systemName: "gearshape", help: "Settings (⌘,)", tint: Theme.textDim) {
                    app.sheet = .settings
                }
                .accessibilityIdentifier("nav.settings")
            }
            .padding(.trailing, 10)
        }
        .frame(height: 40)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .confirmationDialog(
            "Close Tab & Terminate Session?",
            isPresented: Binding(get: { closingTab != nil }, set: { if !$0 { closingTab = nil } }),
            titleVisibility: .visible
        ) {
            if let tab = closingTab {
                Button("Terminate Agent & Close Tab", role: .destructive) {
                    let target = tab
                    closingTab = nil
                    Task { await performStrictClose(target) }
                }
            }
            Button("Cancel", role: .cancel) { closingTab = nil }
        } message: {
            Text("This agent is actively working. Closing this tab will terminate its server-side process tree and associated terminal resources. Saved files and conversation history are preserved.")
        }
        .alert("Rename Tab", isPresented: Binding(get: { renamingTab != nil }, set: { if !$0 { renamingTab = nil } })) {
            TextField("Tab title", text: $renameText)
            Button("Save") {
                if let tab = renamingTab {
                    let next = renameText
                    store.renameTab(tab.id, to: next)
                    Task { await app.renameAgent(tab.sessionId, to: next) }
                }
                renamingTab = nil
            }
            Button("Cancel", role: .cancel) { renamingTab = nil }
        }
        .alert("Couldn't Terminate Session", isPresented: Binding(get: { closeError != nil }, set: { if !$0 { closeError = nil } })) {
            Button("OK") { closeError = nil }
        } message: {
            Text(closeError ?? "")
        }
    }

    // MARK: - Single Chrome Tab Chip

    private func tabChip(_ tab: AgentDesktopTab, index: Int) -> some View {
        let isActive = store.activeTab?.id == tab.id
        let agent = app.agent(tab.sessionId)
        let projectName = app.project(tab.projectId ?? agent?.project)?.name
        let isClosing = closingInProgress.contains(tab.id)
        let titleText = tab.customTitle ?? projectName ?? agent?.title ?? shortAgentName(tab.agentType)
        let status = agent?.status ?? "idle"

        return HStack(spacing: 7) {
            // Agent identity icon
            Image(systemName: agentIcon(tab.agentType))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(agentTint(tab.agentType))

            // Working / approval status dot
            StatusDot(status: status, size: 6.5)

            VStack(alignment: .leading, spacing: 0) {
                Text(titleText)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                Text(tabSubtitle(agentType: tab.agentType, projectName: projectName, titleText: titleText, status: status))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(status == "approval" ? Theme.yellow : Theme.textFaint)
                    .lineLimit(1)
            }
            .frame(minWidth: 72, maxWidth: 165, alignment: .leading)

            if isClosing {
                ProgressView()
                    .scaleEffect(0.6)
                    .frame(width: 18, height: 18)
            } else {
                Button {
                    requestClose(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Theme.textFaint)
                        .frame(width: 18, height: 18)
                        .background(Color.primary.opacity(isActive ? 0.08 : 0.0), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Close tab & end session")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: 35)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 10)
                .fill(isActive ? Theme.bg : Theme.surface.opacity(0.4))
        )
        .overlay(alignment: .top) {
            if isActive {
                UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 10)
                    .stroke(Theme.line, lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectTab(tab.id)
            app.focusedAgent = tab.sessionId
            if let pid = tab.projectId ?? agent?.project {
                app.filesProject = pid
            }
        }
        .contextMenu {
            Button {
                renamingTab = tab
                renameText = tab.customTitle ?? agent?.title ?? titleText
            } label: { Label("Rename Tab…", systemImage: "pencil") }

            if index > 0 {
                Button { store.moveTab(from: index, to: index - 1) } label: { Label("Move Tab Left", systemImage: "arrow.left") }
            }
            if index < store.tabs.count - 1 {
                Button { store.moveTab(from: index, to: index + 2) } label: { Label("Move Tab Right", systemImage: "arrow.right") }
            }

            Menu("Desktop Wallpaper") {
                ForEach(DesktopWallpaper.allCases) { w in
                    Button {
                        tab.wallpaper = w
                    } label: {
                        HStack {
                            Text(w.title)
                            if tab.wallpaper == w { Image(systemName: "checkmark") }
                        }
                    }
                }
            }

            Divider()

            Button(role: .destructive) {
                requestClose(tab)
            } label: { Label("Close Tab & End Session", systemImage: "xmark.circle") }
        }
        .accessibilityIdentifier("tab.\(tab.id)")
    }

    // MARK: - Strict Session Lifecycle Closure

    private func requestClose(_ tab: AgentDesktopTab) {
        let agent = app.agent(tab.sessionId)
        if let agent, agent.isLive && (agent.status == "working" || agent.status == "approval") {
            closingTab = tab
        } else {
            Task { await performStrictClose(tab) }
        }
    }

    private func performStrictClose(_ tab: AgentDesktopTab) async {
        closingInProgress.insert(tab.id)
        defer { closingInProgress.remove(tab.id) }

        do {
            try await app.terminateAndCloseTab(tab)
        } catch {
            closeError = error.localizedDescription
        }
    }

    // MARK: - Helpers

    private func agentIcon(_ type: String) -> String {
        switch type.lowercased() {
        case "claude": return "sparkles"
        case "codex": return "cpu"
        case "gemini": return "wand.and.stars"
        default: return "bolt.fill"
        }
    }

    private func agentTint(_ type: String) -> Color {
        switch type.lowercased() {
        case "claude": return Color(red: 0.88, green: 0.52, blue: 0.28)
        case "codex": return Color(red: 0.20, green: 0.72, blue: 0.56)
        case "gemini": return Color(red: 0.34, green: 0.56, blue: 0.98)
        default: return Theme.accent
        }
    }

    private func shortAgentName(_ type: String) -> String {
        switch type.lowercased() {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        default: return "Agent"
        }
    }

    private func tabSubtitle(agentType: String, projectName: String?, titleText: String, status: String) -> String {
        let name = shortAgentName(agentType)
        if status == "approval" { return "\(name) · Needs approval" }
        if status == "working" { return "\(name) · Working" }
        if let projectName, projectName != titleText { return "\(name) · \(projectName)" }
        return name
    }
}

// MARK: - Tab Drag Reordering

private struct TabDropDelegate: DropDelegate {
    let targetTabId: String
    let store: DesktopTabStore
    @Binding var draggingTabId: String?

    func performDrop(info: DropInfo) -> Bool {
        draggingTabId = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let draggingId = draggingTabId, draggingId != targetTabId,
              let fromIdx = store.tabs.firstIndex(where: { $0.id == draggingId }),
              let toIdx = store.tabs.firstIndex(where: { $0.id == targetTabId }) else { return }
        withAnimation(.snappy(duration: 0.18)) {
            let item = store.tabs.remove(at: fromIdx)
            store.tabs.insert(item, at: toIdx)
        }
    }
}

// MARK: - New Agent Desktop Tab Sheet

struct NewDesktopTabSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAgent: String = "claude"
    @State private var selectedProject: String = ""
    @State private var selectedModel: String = ""
    @State private var selectedEffort: String = ""
    @State private var initialPrompt: String = ""
    @State private var launching = false
    @State private var errorMessage: String? = nil

    private var catalog: ProviderModelCatalog? {
        app.providerModels[selectedAgent]
    }

    private var recentHistorical: [Agent] {
        app.agents.filter { !$0.isArchived && !$0.isLive && $0.sessionId != nil }.prefix(6).map { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("AI Developer") {
                    Picker("Agent", selection: $selectedAgent) {
                        Label("Claude Code", systemImage: "sparkles").tag("claude")
                        Label("Codex", systemImage: "cpu").tag("codex")
                        Label("Gemini / Antigravity", systemImage: "wand.and.stars").tag("gemini")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedAgent) { _, _ in syncModelDefaults() }

                    if let models = catalog?.models, !models.isEmpty {
                        Picker("Model", selection: $selectedModel) {
                            ForEach(models) { m in
                                Text(m.label).tag(m.id)
                            }
                        }
                    }

                    if let efforts = catalog?.efforts, !efforts.isEmpty {
                        Picker("Effort", selection: $selectedEffort) {
                            ForEach(efforts, id: \.self) { e in
                                Text(e.capitalized).tag(e)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("Project Directory") {
                    if app.projects.isEmpty {
                        Text("No projects discovered on this server.")
                            .foregroundStyle(Theme.textFaint)
                    } else {
                        Picker("Project", selection: $selectedProject) {
                            ForEach(app.projects) { p in
                                Label(p.name, systemImage: p.icon).tag(p.id)
                            }
                        }
                    }
                }

                Section("Initial Task (Optional)") {
                    TextField("Tell the agent what to build, inspect, or fix…", text: $initialPrompt, axis: .vertical)
                        .lineLimit(3...6)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Theme.red).font(Theme.caption)
                    }
                }

                if !recentHistorical.isEmpty {
                    Section("Resume Previous Session (Starts Fresh Process)") {
                        ForEach(recentHistorical) { hist in
                            Button {
                                Task { await resumeHistorical(hist) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "arrow.clockwise.circle")
                                        .foregroundStyle(Theme.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hist.title)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                        Text("\(hist.agentName) · \(app.project(hist.project)?.name ?? hist.project ?? "Workspace")")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Theme.textFaint)
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(launching)
                        }
                    }
                }
            }
            .navigationTitle("New Agent Desktop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await launchNewDesktop() }
                    } label: {
                        if launching {
                            ProgressView()
                        } else {
                            Text("Open Desktop").fontWeight(.semibold)
                        }
                    }
                    .disabled(launching || selectedProject.isEmpty)
                }
            }
            .onAppear {
                if selectedProject.isEmpty {
                    selectedProject = app.activeProjectId ?? app.projects.first?.id ?? ""
                }
                syncModelDefaults()
            }
        }
        .frame(minWidth: 520, minHeight: 520)
    }

    private func syncModelDefaults() {
        selectedModel = catalog?.defaultModel ?? catalog?.models.first?.id ?? ""
        selectedEffort = catalog?.defaultEffort ?? catalog?.efforts?.first ?? ""
    }

    private func launchNewDesktop() async {
        launching = true
        errorMessage = nil
        defer { launching = false }

        var payload: [String: Any] = [
            "agent": selectedAgent,
            "project": selectedProject,
            "runtime": "structured",
            "allowDuplicate": true,
        ]
        if !selectedModel.isEmpty { payload["model"] = selectedModel }
        if !selectedEffort.isEmpty { payload["effort"] = selectedEffort }
        let trimmed = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { payload["prompt"] = trimmed }

        do {
            let res = try await app.client.send("POST", "/api/agents", payload, as: LaunchResult.self)
            await app.refreshAgents()
            if let key = res.sessionKey {
                if let launched = app.agent(key) {
                    app.desktopTabs.openOrSelectTab(for: launched)
                } else {
                    let placeholder = AgentDesktopTab(
                        sessionId: key,
                        projectId: selectedProject,
                        agentType: selectedAgent,
                        model: selectedModel.isEmpty ? nil : selectedModel
                    )
                    app.desktopTabs.tabs.append(placeholder)
                    app.desktopTabs.activeTabId = placeholder.id
                }
                app.focusedAgent = key
                app.filesProject = selectedProject
                Task { _ = try? await app.client.send("POST", "/api/projects/\(selectedProject)/watch", ["minutes": 60], as: WatchState.self) }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resumeHistorical(_ hist: Agent) async {
        guard let sid = hist.sessionId, let proj = hist.project ?? app.projects.first?.id else { return }
        launching = true
        errorMessage = nil
        defer { launching = false }
        do {
            let res = try await app.client.send("POST", "/api/agents", [
                "agent": hist.agent,
                "project": proj,
                "resume": sid,
                "runtime": "structured",
                "allowDuplicate": true,
            ], as: LaunchResult.self)
            await app.refreshAgents()
            if let key = res.sessionKey, let agent = app.agent(key) {
                app.desktopTabs.openOrSelectTab(for: agent)
                app.focusedAgent = key
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
