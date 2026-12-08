import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SwiftTerm
import UIKit

/// The centre of Musa Control: every Claude Code, Codex and Gemini session,
/// with a unified real-time conversation showing everything the agent does.
struct AgentsView: View {
    @Environment(AppModel.self) private var app
    @State private var filter = "live"
    @State private var projectFilter: String? = nil
    @State private var renamingAgent: Agent?
    @State private var renameText = ""

    var list: [Agent] {
        let byProject = projectFilter == nil ? app.agents : app.agents.filter { $0.project == projectFilter }
        switch filter {
        case "live": return byProject.filter { $0.status != "ended" && !$0.isArchived }
        case "attention": return byProject.filter { ($0.status == "approval" || $0.status == "failed") && !$0.isArchived }
        case "archived": return byProject.filter { $0.isArchived }
        default: return byProject.filter { !$0.isArchived }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 720
            let listWidth = min(max(geo.size.width * 0.28, 268), 336)
            HStack(spacing: 0) {
                if !narrow || app.focusedAgent == nil {
                    listColumn.frame(width: narrow ? geo.size.width : listWidth)
                    if !narrow { Rectangle().fill(Theme.line).frame(width: 1) }
                }
                if !narrow || app.focusedAgent != nil {
                    Group {
                        if let id = app.focusedAgent, let a = app.agent(id) {
                            AgentDetail(agent: a, onBack: narrow ? { app.focusedAgent = nil } : nil).id(a.id)
                        } else if app.focusedAgent != nil {
                            VStack(spacing: 0) {
                                if narrow { BackBar(title: "Agents") { app.focusedAgent = nil } }
                                EmptyNote(icon: "sparkles", text: "Loading session…", detail: "If it doesn't appear, the session may have ended.")
                            }
                        } else {
                            VStack(spacing: 14) {
                                EmptyNote(
                                    icon: "bubble.left.and.bubble.right",
                                    text: "Select a conversation",
                                    detail: "Start or resume Claude Code, Codex or Gemini sessions. Live messages, diffs, images, commands and approvals stream in real time."
                                )
                                Button { app.launcherProject = projectFilter; app.showLauncher = true } label: {
                                    Label("New conversation", systemImage: "plus")
                                }
                                .buttonStyle(.borderedProminent).tint(Theme.accent)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Theme.bg)
        .alert("Rename conversation", isPresented: Binding(get: { renamingAgent != nil }, set: { if !$0 { renamingAgent = nil } })) {
            TextField("Conversation title", text: $renameText)
            Button("Save") {
                if let a = renamingAgent {
                    let next = renameText
                    Task { await app.renameAgent(a.id, to: next) }
                }
                renamingAgent = nil
            }
            Button("Cancel", role: .cancel) { renamingAgent = nil }
        }
        .task {
            await app.refreshAgents()
            if app.focusedAgent == nil && !Device.isPhone {
                app.focusedAgent = app.agents.first(where: { $0.status == "approval" && !$0.isArchived })?.id
                    ?? app.agents.first(where: { $0.isLive && !$0.isArchived })?.id
                    ?? app.agents.first(where: { !$0.isArchived })?.id
            }
        }
    }

    var listColumn: some View {
        @Bindable var app = app
        let runningCount = app.agents.filter { $0.isLive && !$0.isArchived }.count
        return VStack(spacing: 0) {
            PanelHeader(icon: "bubble.left.and.bubble.right", title: "Agents", subtitle: runningCount > 0 ? "\(runningCount) active" : nil) {
                HStack(spacing: 2) {
                    ConnectionDot().padding(.trailing, 4)
                    IconButton(systemName: "safari", help: "Live Browser (⌃⌘B)", tint: app.splitTool == .browser ? Theme.accent : Theme.textDim) {
                        app.openSplit(.browser)
                    }
                    IconButton(systemName: "display", help: "Remote Desktop (⌃⌘D)", tint: app.splitTool == .desktop ? Theme.accent : Theme.textDim) {
                        if Device.isPhone { app.showDesktop(follow: false) } else { app.openSplit(.desktop) }
                    }
                    if app.automationAvailable || app.liveWorkAvailable {
                        Menu {
                            if app.liveWorkAvailable {
                                Button { app.showLiveWorkSheet = true } label: { Label("Live Work (ChatGPT)", systemImage: "globe") }
                            }
                            if app.automationAvailable {
                                Button { app.showAutomationSheet = true } label: { Label("Studio Automation", systemImage: "gearshape.2") }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Theme.textDim).frame(width: 30, height: 30)
                        }
                    }
                    IconButton(systemName: "plus", help: "New conversation (⇧⌘N)", tint: Theme.accent) {
                        app.launcherProject = projectFilter
                        app.showLauncher = true
                    }
                    .accessibilityIdentifier("agents.new")
                }
            }

            // Shared project context filter + status filter
            VStack(spacing: 6) {
                if !app.projects.isEmpty {
                    HStack(spacing: 6) {
                        Menu {
                            Button("All projects") { projectFilter = nil }
                            Divider()
                            ForEach(app.projects) { p in
                                Button {
                                    projectFilter = p.id
                                    app.filesProject = p.id
                                    app.workspace.open(project: p.id)
                                } label: {
                                    Label(p.name, systemImage: p.icon)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: app.project(projectFilter)?.icon ?? "folder")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.accent)
                                Text(app.project(projectFilter)?.name ?? "All projects")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Theme.textFaint)
                            }
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
                        }
                        Spacer()
                        if let pid = projectFilter {
                            Button { app.openGitBuilds(project: pid) } label: {
                                Image(systemName: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(Theme.textDim)
                            }
                            .buttonStyle(.plain).help("Git & Builds")
                        }
                    }
                }

                Picker("Show", selection: $filter) {
                    Text("Active").tag("live")
                    Text("Needs you").tag("attention")
                    Text("All").tag("all")
                    Text("Archived").tag("archived")
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            List(list, selection: $app.focusedAgent) { a in
                AgentRow(agent: a).tag(a.id)
                    .opacity(a.isArchived ? 0.65 : 1)
                    .listRowBackground(app.focusedAgent == a.id ? Theme.hover : Theme.surface)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowSeparatorTint(Theme.line)
                    .accessibilityIdentifier("agentrow.\(a.id)")
                    .contextMenu {
                        Button {
                            renamingAgent = a
                            renameText = a.title
                        } label: { Label("Rename…", systemImage: "pencil") }
                        Button {
                            Task { await app.archiveAgent(a.id, archived: !a.isArchived) }
                        } label: { Label(a.isArchived ? "Unarchive" : "Archive", systemImage: a.isArchived ? "tray.and.arrow.up" : "archivebox") }
                        if let t = a.tmux?.session {
                            Button { app.attachTerminal(t) } label: { Label("Open in Terminal", systemImage: "terminal") }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            Task { await app.archiveAgent(a.id, archived: !a.isArchived) }
                        } label: {
                            Label(a.isArchived ? "Unarchive" : "Archive", systemImage: a.isArchived ? "tray.and.arrow.up" : "archivebox")
                        }
                        .tint(Theme.accent)
                    }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .overlay {
                if list.isEmpty {
                    EmptyNote(
                        icon: filter == "archived" ? "archivebox" : "sparkles",
                        text: filter == "attention" ? "Nothing needs you" : filter == "archived" ? "No archived sessions" : "No conversations",
                        detail: filter == "archived" ? "Swipe left on any session to archive it." : "Start one with + above (⇧⌘N)."
                    )
                }
            }
            .refreshable { await app.refreshAgents() }
        }
        .background(Theme.surface)
    }
}

struct BackBar: View {
    let title: String
    let action: () -> Void
    var body: some View {
        HStack {
            Button(action: action) {
                Label(title, systemImage: "chevron.left").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent).keyboardShortcut("[", modifiers: .command)
            .accessibilityIdentifier("back")
            Spacer()
        }
        .padding(.horizontal, 12).frame(height: 40).background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// One agent's unified real-time conversation + contextual split actions + composer.
struct AgentDetail: View {
    let agent: Agent
    var onBack: (() -> Void)? = nil
    /// Inside a desktop window: one compact header line, the approval card next
    /// to the composer, and every pixel left for the conversation.
    var embedded: Bool = false
    /// The tallest the in-flow approval card may get (embedded), so the
    /// composer always stays on screen in short windows.
    var approvalCap: CGFloat = 340
    @Environment(AppModel.self) private var app
    @State private var confirmEnd = false
    @State private var showScreenSheet = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var error: String?
    @State private var titleExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            if let onBack { BackBar(title: "Agents", action: onBack) }
            if embedded { compactHeader } else { header }
            if let p = agent.approval, !embedded {
                ApprovalCard(agent: agent, prompt: p)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: 880).frame(maxWidth: .infinity)
                    .background(Theme.bg)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            AgentTimeline(agent: agent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let p = agent.approval, embedded {
                // Approvals sit right above the composer, in the conversation's
                // flow, and scroll on their own when the request is long.
                ScrollView {
                    ApprovalCard(agent: agent, prompt: p)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .frame(maxHeight: approvalCap)
                .fixedSize(horizontal: false, vertical: true)
                .background(Theme.yellow.opacity(0.06))
                .overlay(alignment: .top) { Rectangle().fill(Theme.yellow.opacity(0.35)).frame(height: 1) }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("chat.approval")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Theme.caption).foregroundStyle(Theme.red)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            AgentComposer(agent: agent)
        }
        .background(Theme.bg)
        .alert("Rename conversation", isPresented: $showRename) {
            TextField("Title", text: $renameText)
            Button("Save") { Task { await app.renameAgent(agent.id, to: renameText) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showScreenSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("\(agent.agentName) · Terminal Screen").font(Theme.title)
                    Spacer()
                    if let t = agent.tmux?.session {
                        Button("Open in Terminal") { showScreenSheet = false; app.attachTerminal(t) }
                            .font(Theme.label).foregroundStyle(Theme.accent)
                    }
                    Button("Done") { showScreenSheet = false }.font(Theme.label).padding(.leading, 8)
                }
                .padding(.horizontal, 16).frame(height: 48).background(Theme.surface)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                AgentScreen(agent: agent)
            }
            .frame(minWidth: Device.isPhone ? nil : 720, minHeight: Device.isPhone ? nil : 540)
        }
        .confirmationDialog("End this \(agent.agentName) session?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End session", role: .destructive) {
                act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/end", ["confirm": true], as: OK.self) }
            }
        } message: { Text("Stops the agent process. Its conversation history stays saved on the server.") }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: agent.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(agent.tint)
                    .frame(width: 36, height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if let p = app.project(agent.project) {
                            Button { app.openWorkspace(p.id) } label: {
                                Text(p.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                            Text("·").foregroundStyle(Theme.textFaint)
                        }
                        Text(agent.agentName).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textDim)
                        if let m = agent.model {
                            Text("·").foregroundStyle(Theme.textFaint)
                            Text(m).font(.system(size: 12)).foregroundStyle(Theme.textFaint).lineLimit(1)
                        }
                        if let e = agent.effort, !e.isEmpty {
                            Text("(\(e))").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
                        }
                    }
                    Text(agent.title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(titleExpanded ? 6 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { titleExpanded.toggle() } }
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                HStack(spacing: 2) {
                    if agent.controllable && agent.isLive {
                        if agent.status == "paused" {
                            IconButton(systemName: "play.fill", help: "Resume agent", tint: Theme.green) {
                                act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/resume", [:], as: OK.self) }
                            }
                        } else {
                            IconButton(systemName: "pause.fill", help: "Pause agent") {
                                act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/pause", [:], as: OK.self) }
                            }
                        }
                        IconButton(systemName: "stop.circle", help: "Interrupt (⌘.)", tint: Theme.yellow) {
                            act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/interrupt", [:], as: OK.self) }
                        }
                    } else if !agent.isLive, let sid = agent.sessionId {
                        Button {
                            act {
                                var body: [String: Any] = ["agent": agent.agent, "resume": sid, "runtime": "structured", "allowDuplicate": true]
                                if let cwd = agent.cwd { body["cwd"] = cwd } else if let p = agent.project { body["project"] = p }
                                let r = try await app.client.send("POST", "/api/agents", body, as: LaunchResult.self)
                                if let k = r.sessionKey { app.focusedAgent = k }
                            }
                        } label: {
                            Label("Resume", systemImage: "arrow.clockwise")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Theme.accent.opacity(0.14), in: Capsule())
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    if !Device.isPhone {
                        IconButton(systemName: "doc.text", help: "Open Code") {
                            app.desktopTabs.activeTab?.openApp(.code, userInitiated: true)
                        }
                        IconButton(systemName: "terminal", help: "Open Terminal") {
                            app.desktopTabs.activeTab?.openApp(.terminal, userInitiated: true)
                        }
                    } else {
                        IconButton(systemName: "display", help: "Remote Desktop") {
                            app.showDesktop(follow: false)
                        }
                    }
                    if let p = agent.project {
                        IconButton(systemName: "arrow.triangle.branch", help: "Git & Builds") {
                            app.openGitBuilds(project: p)
                        }
                    }
                    moreMenu
                }
            }

            HStack(spacing: 8) {
                StatusDot(status: agent.status, size: 7)
                Text(nowText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(agent.status == "approval" ? Theme.yellow : Theme.textDim)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                if let c = agent.counts, c.edits + c.commands + c.images > 0 {
                    Text("\(c.edits) edits · \(c.commands) cmds\(c.images > 0 ? " · \(c.images) imgs" : "")")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// One line: status dot, conversation title over "agent · model · place",
    /// then the few controls that matter. Text truncates; it never wraps.
    var compactHeader: some View {
        HStack(spacing: 8) {
            StatusDot(status: agent.displayStatus, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.tail)
                Text(compactSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(agent.status == "approval" ? Theme.yellow : Theme.textFaint)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { renameText = agent.title; showRename = true }
            .accessibilityIdentifier("chat.header.title")

            HStack(spacing: 0) {
                if agent.controllable && agent.isLive {
                    if agent.status == "paused" {
                        IconButton(systemName: "play.fill", help: "Resume agent", tint: Theme.green) {
                            act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/resume", [:], as: OK.self) }
                        }
                    } else if agent.status == "working" {
                        IconButton(systemName: "stop.circle", help: "Interrupt (⌘.)", tint: Theme.yellow) {
                            act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/interrupt", [:], as: OK.self) }
                        }
                    }
                }
                moreMenu
            }
            .fixedSize()
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 42)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    var compactSubtitle: String {
        if ["approval", "working", "paused"].contains(agent.displayStatus) { return nowText }
        var parts = [agent.agentName]
        if let m = agent.model, !m.isEmpty { parts.append(m) }
        if let place = placeLabel { parts.append(place) }
        return parts.joined(separator: " · ")
    }

    /// The repository (or folder) the agent is in now, home shown as ~.
    var placeLabel: String? {
        if let r = agent.repo { return r.name }
        guard let dir = agent.workdir ?? agent.cwd else { return nil }
        return PathText.tilde(dir, home: app.homePath)
    }

    var nowText: String {
        switch agent.status {
        case "approval": return "Waiting for your approval"
        case "working": return agent.lastEvent.map { stepTitleText($0.title) } ?? "Working"
        case "paused": return "Paused — resume to continue"
        case "idle": return "Idle — ready for instructions"
        case "exited": return "Exited"
        case "failed": return agent.statusText
        default: return "Ended · last active \(Fmt.ago(agent.lastActivity)) ago"
        }
    }
    func stepTitleText(_ t: String) -> String { t.hasPrefix("$ ") ? "Running " + String(t.dropFirst(2)) : t }

    var moreMenu: some View {
        Menu {
            Button {
                renameText = agent.title
                showRename = true
            } label: { Label("Rename conversation…", systemImage: "pencil") }
            if embedded && agent.controllable && agent.isLive && agent.status != "paused" {
                Button {
                    act { _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/pause", [:], as: OK.self) }
                } label: { Label("Pause agent", systemImage: "pause") }
            }
            Button {
                Task { await app.archiveAgent(agent.id, archived: !agent.isArchived) }
            } label: { Label(agent.isArchived ? "Unarchive conversation" : "Archive conversation", systemImage: agent.isArchived ? "tray.and.arrow.up" : "archivebox") }
            Divider()
            if !Device.isPhone {
                Button { app.openSplit(.terminal) } label: { Label("Split Terminal", systemImage: "terminal") }
            }
            if let t = agent.tmux?.session {
                Button { app.attachTerminal(t) } label: { Label("Open in Terminal", systemImage: "terminal") }
            }
            if agent.tmux != nil || agent.agent == "gemini" {
                Button { showScreenSheet = true } label: { Label("View live terminal screen", systemImage: "rectangle.and.text.magnifyingglass") }
            }
            if let p = agent.project {
                Button { app.openWorkspace(p) } label: { Label("Browse project files", systemImage: "folder") }
                Button { app.openGitBuilds(project: p) } label: { Label("Git & Builds", systemImage: "arrow.triangle.branch") }
            }
            Button { app.showDesktop(follow: false) } label: { Label("Full-Screen Remote Desktop", systemImage: "display") }
            if let sid = agent.sessionId {
                Button { UIPasteboard.general.string = sid } label: { Label("Copy session ID", systemImage: "doc.on.doc") }
            }
            if agent.managed != nil {
                Divider()
                Button(role: .destructive) { confirmEnd = true } label: { Label("End session…", systemImage: "xmark.circle") }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 16)).foregroundStyle(Theme.textDim).frame(width: 34, height: 34)
        }
        .accessibilityLabel(Text("More actions"))
    }

    func act(_ f: @escaping () async throws -> Void) {
        Task { do { error = nil; try await f(); await app.refreshAgents() } catch { self.error = error.localizedDescription } }
    }
}

/// The unified chronological conversation feed with live token streaming.
struct AgentTimeline: View {
    let agent: Agent
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var events: [TimelineEvent] = []
    @State private var inspection: InspectionItem?
    @State private var following = true
    /// When the feed last grew: the bottom marker leaving the screen right
    /// after new content is the content pushing it, not the user scrolling up.
    @State private var lastGrowth = Date.distantPast
    @Environment(\.compactLayout) private var compact
    @State private var loaded = false

    @State private var moreHistory = false
    @State private var fetchingEarlier = false
    @State private var historyError: String?

    var merged: [TimelineEvent] {
        var seen = Set<String>()
        let live = app.liveEvents.filter { $0.session == agent.id }
        return (events + live)
            .filter { seen.insert($0.stableId).inserted }
            .sorted { $0.ts < $1.ts }

    }

    private func runningCommandId(in items: [TimelineEvent]) -> String? {
        guard agent.isLive && agent.status == "working", let last = items.last else { return nil }
        if (last.kind == "agent.command" || last.kind == "agent.test" || last.kind == "agent.git"),
           last.detail?["exitCode"]?.number == nil && (last.detail?["output"]?.string ?? "").isEmpty {
            return last.stableId
        }
        return nil
    }

    @ViewBuilder
    private func streamingTail(liveStream: String, liveThinking: String, liveCmdOut: String) -> some View {
        if !liveCmdOut.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("Streaming output", systemImage: "terminal")
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accent)
                LogBox(text: liveCmdOut, maxHeight: 200)
            }
            .padding(.vertical, 4)
            .id("stream-cmd")
        }
        if !liveThinking.isEmpty && liveStream.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Thinking…")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textDim)
            }
            .padding(.vertical, 4)
            .id("stream-think")
        }
        if !liveStream.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: agent.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(agent.tint)
                    Text(agent.agentName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textDim)
                    ProgressView().controlSize(.mini)
                }
                ForEach(Array(MessageText.segments(liveStream).enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .prose(let prose):
                        ProseText(text: prose)
                    case .code(let language, let code):
                        CodeBlockView(code: code, language: language)
                    }
                }
            }
            .padding(.vertical, 8)
            .id("stream-text")
        } else if agent.status == "working" {
            LiveProgressRow(agent: agent).id("working-indicator")
        }
    }

    var body: some View {
        let items = merged
        let feed = Feed.build(items)
        let latestMessage = items.last(where: { $0.kind == "agent.message" })?.stableId
        let latestDesktop = items.last(where: { Feed.isDesktop($0) })?.stableId
        let liveStream = app.streamingText[agent.id] ?? ""
        let liveThinking = app.streamingThinking[agent.id] ?? ""
        let liveCmdOut = app.streamingCommandOutput[agent.id] ?? ""
        let runCmdId = runningCommandId(in: items)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if moreHistory {
                        Button(fetchingEarlier ? "Loading…" : "Earlier conversation") {
                            Task { await loadEarlier() }
                        }.disabled(fetchingEarlier)
                    }
                    if let historyError { Text(historyError).font(Theme.caption) }
                    ForEach(feed) { entry in
                        FeedEntryView(
                            entry: entry,
                            agent: agent,
                            latestMessageId: latestMessage,
                            latestDesktopId: latestDesktop,
                            runningCommandId: runCmdId,
                            inspect: { inspection = $0 }
                        )
                        .id(entry.id)
                    }
                    streamingTail(liveStream: liveStream, liveThinking: liveThinking, liveCmdOut: liveCmdOut)
                    Color.clear.frame(height: 12).id("bottom")
                        // Any scrolling (touch, trackpad, mouse wheel) that reveals
                        // or hides the end of the conversation starts/stops following.
                        .onAppear { following = true }
                        .onDisappear { if Date().timeIntervalSince(lastGrowth) > 0.8 { following = false } }
                }
                .padding(.horizontal, compact ? 12 : 20).padding(.vertical, compact ? 10 : 14)
                .frame(maxWidth: 880, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { v in
                if v.translation.height > 12 { following = false }
            })
            .onChange(of: items.count) { _, _ in
                lastGrowth = Date()
                if following { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .onChange(of: liveStream.count) { _, _ in
                lastGrowth = Date()
                if following { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: loaded) { _, l in
                if l { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    Button {
                        following = true
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Label("Latest", systemImage: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 13).frame(height: 34)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Theme.lineStrong))
                    }
                    .buttonStyle(.plain).padding(16).transition(.opacity)
                }
            }
        }
        .overlay {
            if items.isEmpty && liveStream.isEmpty {
                if loaded {
                    EmptyNote(icon: "text.bubble", text: "No activity yet", detail: "Messages, code changes, images, commands and visualisations appear here in real time.")
                } else {
                    ProgressView()
                }
            }
        }
        .fullScreenCover(item: $inspection) { item in
            FullScreenInspector(item: item, agent: agent)
        }
        .task(id: agent.id) { await reload() }
        .onChange(of: app.reconnectTick) { _, _ in Task { await reload() } }
        .onChange(of: scenePhase) { _, p in if p == .active { Task { await reload() } } }
    }

    private func loadEarlier() async {
        guard !fetchingEarlier, let before = events.compactMap(\.id).min() else { return }
        fetchingEarlier = true
        following = false
        defer { fetchingEarlier = false }
        do {
            let page = try await app.client.get("/api/agents/\(agent.id.pathSegment)/timeline",
                ["limit": "500", "before": String(before)], as: [TimelineEvent].self)
            events.insert(contentsOf: page, at: 0)
            moreHistory = page.count == 500
            historyError = nil
        } catch { historyError = error.localizedDescription }
    }

    func reload() async {
        var after = events.compactMap(\.id).max()
        do {
            repeat {
                let page = try await app.client.get("/api/agents/\(agent.id.pathSegment)/timeline",
                    ["limit": "500", "after": after.map(String.init)], as: [TimelineEvent].self)
                guard !Task.isCancelled else { return }
                let existing = Set(events.map(\.stableId))
                events.append(contentsOf: page.filter { !existing.contains($0.stableId) })
                if after == nil { moreHistory = page.count == 500; break }
                guard page.count == 500, let next = page.compactMap(\.id).max(), next != after else { break }
                after = next
            } while !Task.isCancelled
            historyError = nil
        } catch { historyError = error.localizedDescription }
        loaded = true
    }
}

/// Mirror of the agent's tmux screen (ANSI capture), refreshed while visible.
struct AgentScreen: View {
    let agent: Agent
    @Environment(AppModel.self) private var app
    @State private var text: String?
    @State private var controllable = true

    var body: some View {
        Group {
            if !controllable && agent.agent == "gemini", let text, !text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Recorded command activity · read-only", systemImage: "eye")
                        .font(Theme.caption).foregroundStyle(Theme.textDim)
                    ScreenMirror(text: text)
                }
            } else if !controllable {
                EmptyNote(icon: "eye.slash", text: "Not running in tmux", detail: "This session runs in native structured mode or outside tmux. Its full activity is shown in the conversation.")
            } else if let text {
                ScreenMirror(text: text)
            } else {
                ProgressView()
            }
        }
        .task(id: agent.id) {
            while !Task.isCancelled {
                if let s = try? await app.client.get("/api/agents/\(agent.id.pathSegment)/screen", ["lines": "300"], as: ScreenCapture.self) {
                    controllable = s.controllable; text = s.text
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }
}

struct ScreenMirror: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let v = SwiftTerm.TerminalView(frame: .zero)
        v.font = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        v.nativeBackgroundColor = Theme.terminalBg
        v.nativeForegroundColor = Theme.terminalFg
        v.backgroundColor = v.nativeBackgroundColor
        return v
    }
    func updateUIView(_ v: SwiftTerm.TerminalView, context: Context) {
        guard context.coordinator.last != text else { return }
        context.coordinator.last = text
        v.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J" + text.replacingOccurrences(of: "\n", with: "\r\n"))
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var last = "" }
}

/// Modern AI message composer: multiline, image/file attachments, clipboard image
/// paste, @file references, model/effort selection, queued follow-ups, interrupt,
/// and configurable Enter behaviour.
struct AgentComposer: View {
    let agent: Agent
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var sending = false
    @State private var attachments: [(name: String, path: String)] = []
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var showFileRef = false
    @State private var fileQuery = ""
    @State private var fileMatches: [SearchResult] = []
    @State private var error: String?
    @FocusState private var focused: Bool
    @AppStorage("composer.enterToSend") private var enterToSend = false

    private var catalog: ProviderModelCatalog? { app.providerModels[agent.agent] }
    private var draftKey: String { "composer.draft.\(agent.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Queued follow-up instructions bar
            if let queued = agent.queued, !queued.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Queued follow-ups (\(queued.count))")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textFaint)
                    ForEach(queued) { q in
                        HStack(spacing: 8) {
                            Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(Theme.accent)
                            Text(q.text).font(.system(size: 12.5)).foregroundStyle(Theme.textDim).lineLimit(1)
                            Spacer()
                            Button {
                                Task {
                                    _ = try? await app.client.send("DELETE", "/api/agents/\(agent.id.pathSegment)/queue/\(q.id)", [:], as: QueueResponse.self)
                                    await app.refreshAgents()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.textFaint)
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            // Attachment pills with remove button
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments, id: \.path) { a in
                            HStack(spacing: 4) {
                                Text("📎 " + a.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                                Button { attachments.removeAll { $0.path == a.path } } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textFaint)
                                }.buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }

            if let error { Text(error).font(Theme.caption).foregroundStyle(Theme.red) }

            // Main input container
            VStack(spacing: 6) {
                TextField(
                    agent.controllable
                        ? (agent.status == "approval"
                           ? "Answer the approval request above first"
                           : agent.status == "working"
                             ? "Queue a follow-up instruction…"
                             : (enterToSend ? "Message \(agent.agentName)… (↩ to send)" : "Message \(agent.agentName)… (⌘↩ to send)"))
                        : "Read-only — session isn't controllable",
                    text: $text,
                    axis: .vertical
                )
                .lineLimit(1...8).font(.system(size: 15)).focused($focused)
                .onSubmit { if enterToSend { send() } }
                .disabled(!agent.controllable)
                .accessibilityIdentifier("agent.composer")

                HStack(spacing: 4) {
                    PhotosPicker(selection: $photo, matching: .images) {
                        Image(systemName: "photo").font(.system(size: 15)).foregroundStyle(Theme.textDim).frame(width: 30, height: 30)
                    }
                    .disabled(!agent.controllable)
                    .help("Attach photo")

                    Button { importing = true } label: {
                        Image(systemName: "paperclip").font(.system(size: 15)).foregroundStyle(Theme.textDim).frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain).disabled(!agent.controllable)
                    .help("Attach file")

                    if UIPasteboard.general.hasImages {
                        Button { pasteClipboardImage() } label: {
                            Label("Paste image", systemImage: "doc.on.clipboard")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 8).frame(height: 26)
                                .background(Theme.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain).disabled(!agent.controllable)
                    }

                    if agent.project != nil {
                        Button { showFileRef = true } label: {
                            Image(systemName: "at").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textDim).frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain).disabled(!agent.controllable)
                        .help("Reference project file")
                    }

                    // Model & effort quick picker
                    if let catalog {
                        Menu {
                            Section("Model") {
                                ForEach(catalog.models) { m in
                                    Button {
                                        Task { await app.updateAgentConfig(agent.id, model: m.id, effort: nil) }
                                    } label: {
                                        if agent.model == m.id { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                                    }
                                }
                            }
                            if !catalog.efforts.isEmpty {
                                Section("Reasoning Effort") {
                                    ForEach(catalog.efforts, id: \.self) { e in
                                        Button {
                                            Task { await app.updateAgentConfig(agent.id, model: nil, effort: e) }
                                        } label: {
                                            if agent.effort == e { Label(e.capitalized, systemImage: "checkmark") } else { Text(e.capitalized) }
                                        }
                                    }
                                }
                            }
                            Divider()
                            Toggle("Enter to send", isOn: $enterToSend)
                        } label: {
                            HStack(spacing: 4) {
                                Text(agent.model ?? catalog.defaultModel)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.textDim)
                                    .lineLimit(1)
                                if let e = agent.effort, !e.isEmpty {
                                    Text("· \(e)").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
                                }
                                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.textFaint)
                            }
                            .padding(.horizontal, 8).frame(height: 26)
                            .background(Theme.raised, in: Capsule())
                        }
                    }

                    Spacer(minLength: 4)

                    // Inline interrupt when working
                    if agent.controllable && agent.status == "working" {
                        Button {
                            Task {
                                _ = try? await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/interrupt", [:], as: OK.self)
                                await app.refreshAgents()
                            }
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Theme.onAccent)
                                .frame(width: 32, height: 32)
                                .background(Theme.red, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Interrupt agent (⌘.)")
                        .accessibilityLabel(Text("Interrupt agent"))
                    }

                    // Send or Queue button
                    Button(action: send) {
                        Image(systemName: sending ? "hourglass" : (agent.status == "working" ? "text.append" : "arrow.up"))
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 32, height: 32)
                            .background(canSend ? Theme.accent : Theme.textFaint, in: Circle())
                    }
                    .buttonStyle(.plain).disabled(!canSend).keyboardShortcut(.return, modifiers: .command)
                    .help(agent.status == "working" ? "Queue follow-up (⌘↩)" : "Send message (⌘↩)")
                    .accessibilityLabel(Text(agent.status == "working" ? "Queue follow-up" : "Send message"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(focused ? Theme.accent.opacity(0.45) : Theme.line))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 880).frame(maxWidth: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .onAppear {
            if text.isEmpty, let saved = UserDefaults.standard.string(forKey: draftKey), !saved.isEmpty { text = saved }
            appendFileContext()
        }
        .onChange(of: text) { _, v in
            if v.isEmpty { UserDefaults.standard.removeObject(forKey: draftKey) }
            else { UserDefaults.standard.set(v, forKey: draftKey) }
        }
        .onChange(of: app.agentContextDrafts[agent.id]) { _, _ in appendFileContext() }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await upload(data: data, name: "image-\(Int(Date().timeIntervalSince1970)).png")
                }
                photo = nil
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            Task {
                for u in urls {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    if let d = try? Data(contentsOf: u) { await upload(data: d, name: u.lastPathComponent) }
                }
            }
        }
        .popover(isPresented: $showFileRef) {
            fileReferencePopover
        }
    }

    private var fileReferencePopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textFaint)
                TextField("Search project files…", text: $fileQuery)
                    .font(.system(size: 14))
                    .onChange(of: fileQuery) { _, q in searchFiles(q) }
            }
            .padding(10).background(Theme.raised)
            List(fileMatches.prefix(20), id: \.path) { m in
                Button {
                    text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + "@\(m.path) "
                    showFileRef = false
                    focused = true
                } label: {
                    Label(m.path, systemImage: "doc.text").font(.system(size: 13)).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .frame(width: 340, height: 320)
        .onAppear { searchFiles(fileQuery) }
    }

    private func searchFiles(_ q: String) {
        guard let pid = agent.project else { return }
        Task {
            if let r = try? await app.client.get("/api/projects/\(pid.pathSegment)/search", ["q": q.isEmpty ? "." : q, "mode": "name"], as: SearchResponse.self) {
                fileMatches = r.results
            }
        }
    }

    private func pasteClipboardImage() {
        guard let img = UIPasteboard.general.image, let png = img.pngData() else { return }
        Task { await upload(data: png, name: "clipboard-\(Int(Date().timeIntervalSince1970)).png") }
    }

    private func appendFileContext() {
        guard let context = app.agentContextDrafts.removeValue(forKey: agent.id) else { return }
        text += (text.isEmpty ? "" : "\n\n") + context
        focused = true
    }

    var canSend: Bool {
        agent.controllable && !sending && agent.status != "approval" &&
        !(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty)
    }

    func upload(data: Data, name: String) async {
        do {
            let r = try await app.client.upload("/api/attachments", query: ["project": agent.project ?? Project.homeId, "name": name], data: data, as: [String: String].self)
            if let p = r["path"] { attachments.append((name, p)) }
        } catch { self.error = "Attachment failed: \(error.localizedDescription)" }
    }

    func send() {
        guard canSend else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attPayload = attachments.map { ["name": $0.name, "path": $0.path] }
        let shouldQueue = agent.status == "working" && !agent.isStructured
        let endpoint = shouldQueue ? "/api/agents/\(agent.id.pathSegment)/queue" : "/api/agents/\(agent.id.pathSegment)/send"
        sending = true; error = nil
        Task {
            defer { sending = false }
            do {
                let payload: [String: Any] = ["text": body, "attachments": attPayload]
                if shouldQueue {
                    _ = try await app.client.send("POST", endpoint, payload, as: QueueResponse.self)
                } else {
                    _ = try await app.client.send("POST", endpoint, payload, as: OK.self)
                }
                text = ""; attachments = []
                UserDefaults.standard.removeObject(forKey: draftKey)
                await app.refreshAgents()
            } catch { self.error = error.localizedDescription }
        }
    }
}
