import SwiftUI

/// Start a new agent conversation. It starts in the home folder (or a chosen
/// folder) and can work anywhere the account can, with the agent's normal
/// permission prompts — answered from the app's approval cards.
struct AgentLauncher: View {
    let initialProject: String?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var agent = UserDefaults.standard.string(forKey: "launcher.agent") ?? "claude"
    @State private var model = ""
    @State private var effort = ""
    @AppStorage("launcher.runtime") private var runtime = "structured"
    @State private var project: String?
    @State private var prompt = ""
    @AppStorage("launcher.permissionMode") private var mode = "default"
    @State private var busy = false
    @State private var error: String?
    @State private var duplicate: String?
    @State private var errorOutput: String?
    @FocusState private var focus: Bool
    private var hosted: Bool { app.activeMachine?.kind == .direct && app.activeMachine?.isPersonal == false }

    private var providerName: String { agent == "gemini" ? "Gemini" : agent == "claude" ? "Claude Code" : "Codex" }
    private var catalog: ProviderModelCatalog? { app.providerModels[agent] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("New conversation").font(.system(size: 19, weight: .semibold))
                Spacer()
                IconButton(systemName: "xmark", help: "Close") { dismiss() }
            }
            Picker("Agent", selection: $agent) {
                if !hosted { Label("Claude Code", systemImage: "sparkle").tag("claude") }
                Label("Codex", systemImage: "terminal").tag("codex")
                if !hosted { Label("Gemini", systemImage: "sparkles").tag("gemini") }
            }.pickerStyle(.segmented)
            ViewThatFits(in: .horizontal) {
                HStack { runsIn; Spacer(); permissions }
                VStack(alignment: .leading, spacing: 8) { runsIn; permissions }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { modelPicker; effortPicker; Spacer(); runtimePicker }
                VStack(alignment: .leading, spacing: 8) { modelPicker; effortPicker; runtimePicker }
            }
            TextField("What should \(providerName) work on?", text: $prompt, axis: .vertical)
                .lineLimit(4...12).font(.system(size: 14)).focused($focus)
                .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("launcher.prompt")
            Text(runtime == "structured"
                 ? "Streams real-time messages, diffs, commands, images and approvals natively. Keeps running on the server if you disconnect."
                 : "Runs as an interactive CLI in tmux. Keeps working when you disconnect.")
                .font(Theme.caption).foregroundStyle(Theme.textFaint)
            if let error {
                VStack(alignment: .leading, spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle").font(Theme.caption).foregroundStyle(Theme.red)
                    if let out = errorOutput, !out.isEmpty { LogBox(text: out, maxHeight: 140) }
                }
            }
            if let duplicate {
                ViewThatFits(in: .horizontal) {
                    HStack { duplicateButtons(duplicate) }
                    VStack(alignment: .leading, spacing: 8) { duplicateButtons(duplicate) }
                }.font(Theme.label)
            }
            HStack {
                Spacer()
                Button { launch(allowDuplicate: false) } label: {
                    HStack { if busy { ProgressView().controlSize(.small) }; Text(startLabel).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8) }
                        .padding(.horizontal, 22).frame(maxWidth: Device.isPhone ? CGFloat.infinity : nil).frame(height: 38).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9)).foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(.plain).disabled(busy).keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("launcher.start")
            }
        }
        .padding(20).frame(minWidth: Device.isPhone ? nil : 360, idealWidth: 620)
        .frame(maxHeight: Device.isPhone ? CGFloat.infinity : nil, alignment: .top)
        .background(Theme.surface)
        .onAppear {
            project = initialProject
            if hosted { agent = "codex" }
            if agent == "gemini" && mode == "unattended" { mode = "default" }
            syncDefaultsForAgent()
            focus = true
        }
        .onChange(of: agent) { _, a in
            mode = mode == "unattended" && a != "gemini" ? "unattended" : "default"
            if !hosted { UserDefaults.standard.set(a, forKey: "launcher.agent") }
            syncDefaultsForAgent()
        }
    }

    private func syncDefaultsForAgent() {
        model = catalog?.defaultModel ?? (agent == "gemini" ? "gemini-4-neon-high" : "")
        effort = catalog?.defaultEffort ?? ""
    }

    var modelPicker: some View {
        Picker("Model", selection: $model) {
            Text("Default model").tag("")
            if let models = catalog?.models {
                ForEach(models) { m in Text(m.label).tag(m.id) }
            } else if agent == "gemini" {
                Text("Gemini 4 Neon (High)").tag("gemini-4-neon-high")
                Text("Gemini 4 Neon (Medium)").tag("gemini-4-neon-medium")
            }
        }.pickerStyle(.menu)
    }

    @ViewBuilder var effortPicker: some View {
        if let efforts = catalog?.efforts, !efforts.isEmpty {
            Picker("Effort", selection: $effort) {
                Text("Default effort").tag("")
                ForEach(efforts, id: \.self) { e in Text(e.capitalized).tag(e) }
            }.pickerStyle(.menu)
        }
    }

    var runtimePicker: some View {
        Picker("Mode", selection: $runtime) {
            Text("Native Stream").tag("structured")
            Text("Terminal (tmux)").tag("tmux")
        }.pickerStyle(.menu)
    }

    /// Where it starts: home by default; a project only sets the start folder.
    var runsIn: some View {
        HStack {
            Text("Starts in").font(Theme.label).foregroundStyle(Theme.textDim)
            Menu {
                Button { project = nil } label: { Label("Home folder", systemImage: project == nil ? "checkmark" : "house") }
                Divider()
                ForEach(app.projects.filter { !$0.isBuiltin }) { p in
                    Button { project = p.id } label: {
                        if project == p.id { Label(p.name, systemImage: "checkmark") } else { Label(p.name, systemImage: p.icon) }
                    }
                }
            } label: {
                Label(app.project(project)?.name ?? "Home folder", systemImage: project == nil ? "house" : (app.project(project)?.icon ?? "folder"))
                    .font(Theme.label).lineLimit(1)
            }
            .accessibilityIdentifier("launcher.startsIn")
        }
    }

    var permissions: some View {
        Picker("Permissions", selection: $mode) {
            if agent != "gemini" { Text("Unattended · no approvals").tag("unattended") }
            if agent == "claude" || agent == "gemini" {
                Text("Ask before acting").tag("default")
                Text("Auto-accept edits").tag("acceptEdits")
                Text("Plan only").tag("plan")
            } else {
                Text("Workspace write, ask").tag("default")
                Text("Read-only").tag("read-only")
            }
        }.pickerStyle(.menu)
    }

    @ViewBuilder func duplicateButtons(_ id: String) -> some View {
        Button("Open the running session") { app.openAgent(id); dismiss() }
        if agent != "gemini" { Button("Start a second one anyway") { launch(allowDuplicate: true) } }
    }

    var startLabel: String {
        guard let p = app.project(project) else { return "Start \(providerName)" }
        return "Start \(providerName) in \(p.name)"
    }

    func launch(allowDuplicate: Bool) {
        busy = true; error = nil; duplicate = nil; errorOutput = nil
        Task {
            defer { busy = false }
            do {
                var body: [String: Any] = ["agent": agent, "prompt": prompt, "mode": mode, "allowDuplicate": allowDuplicate, "runtime": runtime]
                if let project { body["project"] = project }
                if !model.isEmpty { body["model"] = model }
                if !effort.isEmpty { body["effort"] = effort }
                let r = try await app.client.send("POST", "/api/agents", body, as: LaunchResult.self)
                if runtime != "structured" { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                await app.refreshAgents()
                let target = r.sessionKey.flatMap { k in app.agents.first { $0.id == k } }?.id ?? r.tmux.flatMap { t in app.agents.first { $0.tmux?.session == t }?.id }
                if let target { app.openAgent(target) } else { app.go(.agents) }
                dismiss()
            } catch let e as GatewayError where e.isConflict {
                error = e.message
                duplicate = e.decode([String: String].self)?["duplicate"]
            } catch let e as GatewayError {
                self.error = e.message
                errorOutput = e.decode([String: JSONValue].self)?["output"]?.string
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// ⌘K: jump to any project, agent or section.
struct QuickSwitcher: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @FocusState private var focus: Bool

    struct Item: Identifiable { let id: String; let title: String; let subtitle: String; let icon: String; let run: () -> Void }

    var items: [Item] {
        var out: [Item] = []
        for a in app.agents where a.status != "ended" { out.append(Item(id: "a" + a.id, title: a.title, subtitle: "\(a.agentName) · \(a.statusText)", icon: a.icon) { app.openAgent(a.id) }) }
        for p in app.projects { out.append(Item(id: "p" + p.id, title: p.name, subtitle: "Files · \(p.kind)", icon: p.icon) { app.openWorkspace(p.id) }) }
        for s in AppSection.allCases { out.append(Item(id: "s" + s.rawValue, title: s.title, subtitle: "Section", icon: s.icon) { app.go(s) }) }
        out.append(Item(id: "t-browser", title: "Live Browser", subtitle: "Split Workspace · Dev server preview", icon: "safari") { app.openSplit(.browser) })
        out.append(Item(id: "t-desktop", title: "Remote Desktop", subtitle: "Full-screen VNC", icon: "display") { app.showDesktop(follow: false) })
        if app.automationAvailable {
            out.append(Item(id: "t-auto", title: "Studio Automation", subtitle: "Contextual tool runner", icon: "gearshape.2") { app.showAutomationSheet = true })
        }
        if app.liveWorkAvailable {
            out.append(Item(id: "t-lw", title: "Live Work", subtitle: "ChatGPT VPS browser workflow", icon: "globe") { app.showLiveWorkSheet = true })
        }
        guard !q.isEmpty else { return out }
        let needle = q.lowercased()
        return out.filter { $0.title.lowercased().contains(needle) || $0.subtitle.lowercased().contains(needle) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textDim)
                TextField("Jump to project, agent or section", text: $q).font(.system(size: 16)).focused($focus)
                    .onSubmit { if let f = items.first { f.run(); dismiss() } }
            }
            .padding(14).background(Theme.raised)
            List(items.prefix(40)) { i in
                Button { i.run(); dismiss() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: i.icon).frame(width: 20).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading) { Text(i.title).font(.system(size: 14.5)); Text(i.subtitle).font(Theme.caption).foregroundStyle(Theme.textDim) }
                    }
                }.buttonStyle(.plain).listRowBackground(Theme.surface)
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        }
        .frame(minWidth: Device.isPhone ? nil : 520, minHeight: Device.isPhone ? nil : 440).background(Theme.surface)
        .onAppear { focus = true }
    }
}
