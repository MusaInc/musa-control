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
                }
                .padding(.top, 5)
                .padding(.trailing, 8)
            }

            Button {
                showNewTabSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .help("New agent tab (⌘T)")
            .accessibilityLabel("New agent tab")
            .accessibilityIdentifier("tab.new")
            .contextMenu {
                Button { quickOpen("claude") } label: { Label("New Claude Code Tab", systemImage: "sparkles") }
                Button { quickOpen("codex") } label: { Label("New Codex Tab", systemImage: "cpu") }
                Button { quickOpen("gemini") } label: { Label("New Gemini Tab", systemImage: "wand.and.stars") }
            }

            IconButton(systemName: "magnifyingglass", help: "Find sessions and projects (⌘K)", tint: Theme.textDim) {
                app.showSwitcher = true
            }
            .accessibilityIdentifier("desktop.switcher")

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
        .frame(height: 46)
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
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
        .alert("Something Went Wrong", isPresented: Binding(get: { closeError != nil }, set: { if !$0 { closeError = nil } })) {
            Button("OK") { closeError = nil }
        } message: {
            Text(closeError ?? "")
        }
    }

    // MARK: - Single Chrome Tab Chip

    private func tabChip(_ tab: AgentDesktopTab, index: Int) -> some View {
        let isActive = store.activeTab?.id == tab.id
        let agent = app.agent(tab.sessionId)
        let isClosing = closingInProgress.contains(tab.id)
        // Named after the conversation (or the user's own name for it), never a project.
        let titleText = tab.customTitle ?? agent?.customTitle ?? agent?.title ?? "New session"
        // No live process means it isn't working, whatever its last turn said.
        let status = agent?.displayStatus ?? "idle"

        return HStack(spacing: 7) {
            // Agent identity, with its status as a dot on the corner.
            Image(systemName: agentIcon(tab.agentType))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(agentTint(tab.agentType))
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(status: status, size: 6.5)
                        .padding(1.2)
                        .background(isActive ? Theme.bg : Theme.surface, in: Circle())
                        .offset(x: 4, y: 3)
                }

            VStack(alignment: .leading, spacing: 0) {
                Text(titleText)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                Text(tabSubtitle(agentType: tab.agentType, agent: agent, status: status, scene: tab.scene))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(status == "approval" ? Theme.yellow : Theme.textFaint)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(width: Device.isPhone ? 94 : (isActive ? 142 : 118), alignment: .leading)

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
                        .frame(width: 22, height: 30)
                        .contentShape(Rectangle())
                        .background(Color.primary.opacity(isActive ? 0.08 : 0.0), in: Circle())
                }
                .buttonStyle(.plain)
                .help(tab.ownsSession ? "Close tab and end session" : "Close viewer tab")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: 34)
        .background {
            // The active tab is a raised card; the others sit flat on the bar.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? Theme.bg : Color.clear)
                .shadow(color: isActive ? Theme.shadow.opacity(0.7) : .clear, radius: 3, y: 1)
                .overlay {
                    if isActive { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5) }
                }
        }
        .overlay(alignment: .bottom) {
            // A working agent's tab carries a thin line in the colour of its work.
            if status == "working" {
                Capsule().fill(tab.scene == .idle ? Theme.blue : tab.scene.color)
                    .frame(height: 2).padding(.horizontal, 14).offset(y: 1)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectTab(tab.id)
            app.focusedAgent = tab.sessionId
        }
        .contextMenu {
            Button {
                renamingTab = tab
                renameText = titleText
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
            } label: { Label(tab.ownsSession ? "Close Tab & End Session" : "Close Viewer Tab", systemImage: "xmark.circle") }
        }
        .accessibilityIdentifier("tab.\(tab.id)")
    }

    private func quickOpen(_ agent: String) {
        let d = UserDefaults.standard
        let model = d.string(forKey: "newTab.model.\(agent)").flatMap { $0.isEmpty ? nil : $0 }
        d.set(agent, forKey: "newTab.agent")
        Task {
            do { try await app.openNewAgentTab(agent: agent, model: model, effort: nil) }
            catch { closeError = error.localizedDescription }
        }
    }

    // MARK: - Strict Session Lifecycle Closure

    private func requestClose(_ tab: AgentDesktopTab) {
        let agent = app.agent(tab.sessionId)
        if tab.ownsSession && (agent?.isLive == true || tab.terminalMode == "ssh") {
            closingTab = tab
        } else {
            Task { await performStrictClose(tab) }
        }
    }

    private func performStrictClose(_ tab: AgentDesktopTab) async {
        guard closingInProgress.insert(tab.id).inserted else { return }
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

    /// "Claude · Working", or "Claude · repo-name" / "Claude · ~/folder" when idle.
    private func tabSubtitle(agentType: String, agent: Agent?, status: String, scene: ActivityScene) -> String {
        let name = shortAgentName(agentType)
        switch status {
        case "approval": return "\(name) · Needs approval"
        case "working": return "\(name) · \(scene == .idle ? "Working" : scene.label)"
        case "paused": return "\(name) · Paused"
        case "ended": return "\(name) · Ended"
        default: break
        }
        if let repo = agent?.repo { return "\(name) · \(repo.name)" }
        if let dir = agent?.workdir ?? agent?.cwd { return "\(name) · \(PathText.tilde(dir, home: app.homePath))" }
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

// MARK: - New Agent Tab

/// A new tab is a new, independent agent session — like opening a terminal.
/// Only the agent and model are chosen (both remembered); the session starts in
/// the account's home directory and goes wherever the conversation takes it.
struct NewDesktopTabSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @AppStorage("newTab.agent") private var selectedAgent: String = "claude"
    @AppStorage("newTab.model.claude") private var claudeModel: String = ""
    @AppStorage("newTab.model.codex") private var codexModel: String = ""
    @AppStorage("newTab.model.gemini") private var geminiModel: String = ""
    @AppStorage("newTab.effort") private var selectedEffort: String = ""
    @State private var initialPrompt: String = ""
    @State private var launching = false
    @State private var errorMessage: String? = nil
    @FocusState private var promptFocused: Bool

    private var catalog: ProviderModelCatalog? { app.providerModels[selectedAgent] }

    private var modelBinding: Binding<String> {
        Binding(
            get: {
                let stored = selectedAgent == "codex" ? codexModel : selectedAgent == "gemini" ? geminiModel : claudeModel
                if let models = catalog?.models, !models.isEmpty, !models.contains(where: { $0.id == stored }) {
                    return catalog?.defaultModel ?? models[0].id
                }
                return stored
            },
            set: { v in
                switch selectedAgent {
                case "codex": codexModel = v
                case "gemini": geminiModel = v
                default: claudeModel = v
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    agentChoice("claude", "Claude Code", "sparkles")
                    agentChoice("codex", "Codex", "cpu")
                    agentChoice("gemini", "Gemini", "wand.and.stars")
                }

                if let models = catalog?.models, !models.isEmpty {
                    HStack(spacing: 10) {
                        Text("Model").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textDim)
                        Picker("Model", selection: modelBinding) {
                            ForEach(models) { m in Text(m.label).tag(m.id) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("newtab.model")
                        Spacer(minLength: 8)
                        if let efforts = catalog?.efforts, !efforts.isEmpty {
                            Picker("Effort", selection: $selectedEffort) {
                                Text("Default effort").tag("")
                                ForEach(efforts, id: \.self) { e in Text(e.capitalized).tag(e) }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                }

                TextField("Message (optional) — or just open the tab and type there", text: $initialPrompt, axis: .vertical)
                    .lineLimit(2...6)
                    .font(.system(size: 14))
                    .padding(10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .focused($promptFocused)
                    .submitLabel(.go)
                    .onSubmit { Task { await launch() } }
                    .accessibilityIdentifier("newtab.prompt")

                HStack(spacing: 6) {
                    Image(systemName: "house").font(.system(size: 11))
                    Text("Starts in your home folder and can work anywhere your account can.")
                        .font(.system(size: 12))
                }
                .foregroundStyle(Theme.textFaint)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(Theme.caption).foregroundStyle(Theme.red)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("New Agent Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await launch() }
                    } label: {
                        if launching { ProgressView() } else { Text("Open").fontWeight(.semibold) }
                    }
                    .disabled(launching)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("newtab.open")
                }
            }
        }
        .presentationDetents([.height(360), .medium])
        .frame(minWidth: Device.isPhone ? nil : 480)
    }

    private func agentChoice(_ id: String, _ title: String, _ icon: String) -> some View {
        let on = selectedAgent == id
        return Button {
            selectedAgent = id
            if !(catalog?.efforts ?? []).contains(selectedEffort) { selectedEffort = "" }
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13.5, weight: on ? .semibold : .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .foregroundStyle(on ? Theme.onAccent : Theme.text)
                .background(on ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("newtab.agent.\(id)")
    }

    private func launch() async {
        guard !launching else { return }
        launching = true
        errorMessage = nil
        defer { launching = false }
        do {
            let model = modelBinding.wrappedValue
            try await app.openNewAgentTab(agent: selectedAgent, model: model.isEmpty ? nil : model,
                                          effort: selectedEffort.isEmpty ? nil : selectedEffort,
                                          prompt: initialPrompt)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
