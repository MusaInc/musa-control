import SwiftUI
import Observation
import UIKit

/// The four primary sections of Musa Control. Projects act as shared context
/// across every section; Live Browser, Remote Desktop, Git/Builds and Studio
/// Automation open contextually or in a resizable split panel.
enum AppSection: String, CaseIterable, Identifiable, Codable {
    case agents, terminal, files, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .agents: return "Agents"
        case .terminal: return "Terminal"
        case .files: return "Files"
        case .settings: return "Settings"
        }
    }
    var icon: String {
        switch self {
        case .agents: return "bubble.left.and.bubble.right"
        case .terminal: return "terminal"
        case .files: return "folder"
        case .settings: return "gearshape"
        }
    }
}

/// Secondary tool displayed beside an agent conversation in a resizable split panel on iPad.
enum SplitTool: Equatable, Identifiable {
    case browser
    case desktop
    case files
    case terminal
    case image(InspectionImage)

    var id: String {
        switch self {
        case .browser: return "browser"
        case .desktop: return "desktop"
        case .files: return "files"
        case .terminal: return "terminal"
        case .image(let img): return "image-\(img.id)"
        }
    }
    var title: String {
        switch self {
        case .browser: return "Live Browser"
        case .desktop: return "Remote Desktop"
        case .files: return "Code Editor"
        case .terminal: return "Terminal"
        case .image(let img): return img.title
        }
    }
    var icon: String {
        switch self {
        case .browser: return "safari"
        case .desktop: return "display"
        case .files: return "doc.text"
        case .terminal: return "terminal"
        case .image: return "photo"
        }
    }
}

enum AppSheet: String, Identifiable { case machines, settings; var id: String { rawValue } }
struct ProjectSheetItem: Identifiable, Hashable { let id: String }

/// What the Follow Agent panel should show, derived only from real events.
struct FollowFocus: Equatable {
    enum View: String { case diff, file, screenshot, vnc, preview, tests, approval, build, activity }
    var view: View
    var event: TimelineEvent
    var path: String? { event.follow?["path"]?.string ?? event.detail?["path"]?.string }
}

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case unpaired, connecting, ready, offline(String) }

    // Machines (see Core/Machines.swift)
    var machines: [Machine] = []
    var activeMachine: Machine?
    var showAddMachine = false

    // Connection
    var serverURL: URL
    var phase: Phase = .unpaired
    var streamState: EventStream.State = .idle
    private(set) var client: GatewayClient
    private var stream: EventStream?
    let fixtures: Bool

    // Data
    var overview: Overview?
    var projects: [Project] = []
    var agents: [Agent] = []
    var providerModels: [String: ProviderModelCatalog] = [:]
    var liveEvents: [TimelineEvent] = []      // newest last, bounded
    var streamingText: [String: String] = [:]          // sessionId → live assistant token buffer
    var streamingThinking: [String: String] = [:]      // sessionId → live reasoning delta buffer
    var streamingCommandOutput: [String: String] = [:] // sessionId → live command stdout buffer
    var automationRunning = 0
    var automationAvailable = false
    private var gatewayOffersLiveWork = false
    var liveWorkAvailable: Bool { gatewayOffersLiveWork || activeMachine?.isPersonal == true }
    var eventTick = 0                          // bumps on every live event
    var banner: TimelineEvent?

    // Navigation: Multi-Agent Desktop Environment on iPad, PhoneShell on iPhone.
    let desktopTabs = DesktopTabStore()
    let workspace: WorkspaceStore
    let desktop: DesktopStore
    let chatBrowser: NativeChatBrowser
    var showNewDesktopTab = false
    var section: AppSection = .agents {
        didSet { if !fixtures { UserDefaults.standard.set(section.rawValue, forKey: "nav.section") } }
    }
    var splitTool: SplitTool?
    var splitRatio: Double = UserDefaults.standard.object(forKey: "nav.splitRatio") as? Double ?? 0.52 {
        didSet { UserDefaults.standard.set(splitRatio, forKey: "nav.splitRatio") }
    }
    var showAutomationSheet = false
    var showLiveWorkSheet = false
    var agentContextDrafts: [String: String] = [:]
    var sidebarExpanded: Bool = UserDefaults.standard.object(forKey: "nav.sidebarExpanded") as? Bool ?? false {
        didSet { UserDefaults.standard.set(sidebarExpanded, forKey: "nav.sidebarExpanded") }
    }
    var sheet: AppSheet?
    var gitBuildsSheet: ProjectSheetItem?
    var showFullScreenDesktop = false
    var workspaceProject: String? { workspace.projectId }
    var activeProjectId: String? {
        agent(focusedAgent)?.project ?? filesProject ?? workspace.projectId ?? projects.first(where: { ($0.activeAgents ?? 0) > 0 })?.id ?? projects.first?.id
    }
    var focusedAgent: String? {
        didSet {
            if !fixtures { UserDefaults.standard.set(focusedAgent, forKey: focusedAgentKey) }
        }
    }
    var filesProject: String? {
        didSet { if !fixtures { UserDefaults.standard.set(filesProject, forKey: MachineStore.scoped("filesProject", activeMachine?.id)) } }
    }
    var showLauncher = false
    var launcherProject: String?
    var showSwitcher = false
    var showQuickOpen = false
    var focusApproval = false                  // opened from an approval notification
    var reconnectTick = 0                      // bumps whenever the event stream reconnects

    // Follow Agent
    var followAgent: String?                   // agent id, nil = any agent in context
    var followPaused = false
    var followPinned: FollowFocus.View?
    var followFocus: FollowFocus?

    @ObservationIgnored var pendingPreset: WorkspaceLayout.Preset?
    private var refreshTask: Task<Void, Never>?
    private var fixtureStream: Task<Void, Never>?

    init() {
        workspace = WorkspaceStore()
        desktop = DesktopStore()
        chatBrowser = NativeChatBrowser()
        let args = ProcessInfo.processInfo.arguments
        let fx = args.contains("-UITestFixtures")
        if fx { StallWatchdog.start() }
        fixtures = fx
        if !fx { MachineStore.migrateIfNeeded() }
        // UI tests: -onboarding shows the first-run screens (no machine yet).
        let onboarding = fx && args.contains("-onboarding")
        let active = onboarding ? nil : fx ? Machine(id: Machine.personalId, name: "Musa Studios VPS", kind: .direct, url: "https://musastudios.co.uk/control", platform: "linux", addedAt: 0) : MachineStore.active
        machines = onboarding ? [] : fx ? [active!] : MachineStore.all
        activeMachine = active
        let stored = active?.url ?? UserDefaults.standard.string(forKey: "serverURL") ?? "https://musastudios.co.uk/control"
        let url = URL(string: stored) ?? URL(string: "https://musastudios.co.uk/control")!
        serverURL = url
        let token = onboarding ? nil : fx ? "fixture" : active?.token
        // SSH machines get their real (tunnel) address in connect().
        let base = active?.kind == .relay ? CloudAuth.machineBase(active?.cloudId ?? "") : url
        client = GatewayClient(base: base, token: token, transport: fx ? FixtureTransport() : nil)
        if !fx {
            focusedAgent = UserDefaults.standard.string(forKey: MachineStore.scoped("focusedAgent", active?.id))
            filesProject = UserDefaults.standard.string(forKey: MachineStore.scoped("filesProject", active?.id))
            desktopTabs.persistKey = MachineStore.scoped("desktop.tabs.v1", active?.id)
            if let raw = UserDefaults.standard.string(forKey: "nav.section"), let saved = AppSection(rawValue: raw) { section = saved }
        }
        if fx, let i = args.firstIndex(of: "-project"), i + 1 < args.count { workspace.open(project: args[i + 1]); filesProject = args[i + 1] }
        if fx, let i = args.firstIndex(of: "-section"), i + 1 < args.count, let s = AppSection(rawValue: args[i + 1]) { section = s }
        if fx, let i = args.firstIndex(of: "-sheet"), i + 1 < args.count { sheet = AppSheet(rawValue: args[i + 1]) }
        if fx && args.contains("-live-work") { showLiveWorkSheet = true }
        if fx, let i = args.firstIndex(of: "-preset"), i + 1 < args.count, let p = WorkspaceLayout.Preset(rawValue: args[i + 1]) { pendingPreset = p }
        if token != nil { phase = .connecting }
    }

    var isPaired: Bool { client.token != nil || activeMachine?.kind == .ssh }
    private var lastEventKey: String { MachineStore.scoped("lastEventId", activeMachine?.id) }
    private var focusedAgentKey: String { MachineStore.scoped("focusedAgent", activeMachine?.id) }

    // MARK: Pairing

    func pair(server: String, password: String) async throws {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https" || fixtures else {
            throw GatewayError(status: 0, message: "Use the https:// address of the gateway.", body: nil)
        }
        let tmp = GatewayClient(base: url, token: nil)
        let body = try JSONSerialization.data(withJSONObject: ["password": password, "deviceName": UIDevice.current.name])
        let d = try await tmp.raw(tmp.request("POST", "/api/pair", body: body))
        let r = try JSONDecoder().decode(PairResponse.self, from: d)
        // A password-paired gateway is the personal machine (one per app).
        let m = Machine(id: Machine.personalId, name: "Musa Studios VPS", kind: .direct, url: url.absoluteString, platform: "linux", addedAt: Date().timeIntervalSince1970)
        Keychain.setString(r.token, for: m.tokenKey)
        UserDefaults.standard.set(url.absoluteString, forKey: "serverURL")
        UserDefaults.standard.set(true, forKey: "machines.migrated")
        MachineStore.upsert(m)
        await activate(m)
    }

    /// Hosted workspaces get their own Keychain entry; never replace the studio connection.
    func pairHosted(server: String, code: String, name: String) async throws {
        let url = try HostedConnection.url(server)
        let tmp = GatewayClient(base: url, token: nil)
        let response = try await tmp.send("POST", "/api/pair", ["code": code, "deviceName": UIDevice.current.name], as: PairResponse.self)
        let existing = MachineStore.all.first { !$0.isPersonal && $0.kind == .direct && $0.url == url.absoluteString }
        let machine = Machine(id: existing?.id ?? UUID().uuidString, name: name.isEmpty ? "My workspace" : name, kind: .direct,
                              url: url.absoluteString, platform: "linux", addedAt: Date().timeIntervalSince1970)
        Keychain.setString(response.token, for: machine.tokenKey)
        MachineStore.upsert(machine)
        await activate(machine)
    }

    /// Forget the active machine's credentials (the machine itself keeps
    /// running). Falls back to another saved machine, or onboarding.
    func unpair() {
        stream?.stop(); stream = nil
        refreshTask?.cancel()
        desktop.teardown()
        if let m = activeMachine, m.kind != .relay {
            MachineStore.remove(m.id)
            SSHTunnels.shared.drop(m.id)
        }
        machines = MachineStore.all
        overview = nil; projects = []; agents = []; liveEvents = []
        if let next = machines.first(where: { $0.id != activeMachine?.id }) ?? machines.first, next.id != activeMachine?.id {
            Task { await activate(next) }
            return
        }
        activeMachine = nil
        client = GatewayClient(base: serverURL, token: nil)
        phase = .unpaired
    }

    // MARK: Machines

    func reloadMachines() {
        machines = MachineStore.all
        guard let id = activeMachine?.id else { return }
        if let m = machines.first(where: { $0.id == id }) { activeMachine = m; return }
        // The active computer went away (unlinked, account deleted or signed out).
        if let next = machines.first { Task { await activate(next) } }
        else { stream?.stop(); stream = nil; refreshTask?.cancel(); activeMachine = nil; client = GatewayClient(base: serverURL, token: nil); phase = .unpaired }
    }

    /// Switch everything (data, live stream, terminals, web views) to another machine.
    func activate(_ m: Machine) async {
        stream?.stop(); stream = nil
        refreshTask?.cancel()
        MachineStore.activeId = m.id
        machines = MachineStore.all
        activeMachine = m
        overview = nil; projects = []; agents = []; liveEvents = []; followFocus = nil; focusedAgent = nil
        streamingText = [:]; streamingThinking = [:]; streamingCommandOutput = [:]
        splitTool = nil; agentContextDrafts = [:]
        desktopTabs.reset()
        if !fixtures { desktopTabs.persistKey = MachineStore.scoped("desktop.tabs.v1", m.id) }
        desktop.teardown()
        chatBrowser.clearBinding()
        workspace.open(project: nil); filesProject = nil
        if let u = m.url, let url = URL(string: u) { serverURL = url }
        client = GatewayClient(base: m.kind == .relay ? CloudAuth.machineBase(m.cloudId ?? "") : (URL(string: m.url ?? "") ?? serverURL), token: m.token)
        WebSessionCookie.reset()
        TerminalStore.shared.switchMachine(m.id)
        phase = .connecting
        await connect()
    }

    func removeMachine(_ m: Machine) async {
        if m.kind == .relay, let cid = m.cloudId { try? await Account.shared.removeMachine(cid) }
        MachineStore.remove(m.id)
        SSHTunnels.shared.drop(m.id)
        machines = MachineStore.all
        if activeMachine?.id == m.id {
            if let next = machines.first { await activate(next) } else { activeMachine = nil; client = GatewayClient(base: serverURL, token: nil); phase = .unpaired }
        }
    }

    func renameMachine(_ m: Machine, to name: String) async {
        var x = m; x.name = name
        if m.kind == .relay, let cid = m.cloudId { try? await Account.shared.renameMachine(cid, name) }
        MachineStore.upsert(x)
        reloadMachines()
    }

    // MARK: Connection

    func connect() async {
        guard isPaired else { phase = activeMachine == nil && machines.isEmpty ? .unpaired : .offline("Sign in again to reach \(activeMachine?.name ?? "this machine")."); return }
        if phase != .ready { phase = .connecting }
        do {
            // SSH machines: (re)open the tunnel and talk to the companion through it.
            if !fixtures, let m = activeMachine, m.kind == .ssh {
                let p = try await SSHTunnels.shared.port(for: m)
                if client.base.port != p { client = GatewayClient(base: URL(string: "http://127.0.0.1:\(p)")!, token: m.token) }
            }
            let connection = try await client.get("/api/me", as: Me.self)
            automationAvailable = connection.capabilities?.automation == true
            gatewayOffersLiveWork = connection.capabilities?.liveWork == true
            automationRunning = 0
            phase = .ready
            await refreshAll()
            Task { await refreshProviderModels() }
            Task { if let loc = try? await client.get("/api/fs/locate", as: FsLocation.self) { homePath = loc.home } }
            if workspace.projectId == nil || project(workspace.projectId) == nil, let first = projects.first(where: { ($0.activeAgents ?? 0) > 0 }) ?? projects.first { workspace.open(project: first.id) }
            if let p = pendingPreset { workspace.apply(p); pendingPreset = nil }
            if !fixtures, desktop.wasActive, !desktop.active { desktop.open(client: client, machine: activeMachine?.id) }
            startStream()
            startRefreshLoop()
            if !fixtures { Task { await Notifier.shared.syncRegistration() } }
        } catch let e as GatewayError where e.isAuth {
            if activeMachine?.kind == .relay { Account.shared.signOutLocally(); reloadMachines(); phase = .offline("Your Musa Control session ended. Sign in again in Machines & AI.") }
            else { unpair() }
        } catch {
            phase = .offline(error.localizedDescription)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, case .offline = self.phase else { return }
                Task { await self.connect() }
            }
        }
    }

    func startStream() {
        guard !fixtures else {
            // UI tests: replay the sample timeline through the same path live events take.
            streamState = .live
            fixtureStream?.cancel()
            fixtureStream = Task {
                let evs = (try? await client.get("/api/timeline", as: [TimelineEvent].self)) ?? []
                for e in evs.sorted(by: { $0.ts < $1.ts }) { receive(e) }
                banner = nil
                await replayFixtureLive()
            }
            return
        }
        stream?.stop()
        let eventKey = lastEventKey
        let s = EventStream(client: client, lastId: UserDefaults.standard.string(forKey: eventKey))
        s.onCheckpoint = { UserDefaults.standard.set($0, forKey: eventKey) }
        s.onEvent = { [weak self] ev in self?.receive(ev) }
        s.onState = { [weak self] st in
            let prev = self?.streamState
            self?.streamState = st
            if st == .live && prev != .live {
                self?.reconnectTick &+= 1
                Task { await self?.refreshAgents() }
            }
            if st == .retrying(-1) { self?.unpair() }
        }
        stream = s
        s.start()
    }

    func suspend() { stream?.stop(); refreshTask?.cancel(); fixtureStream?.cancel() }
    func resume() { Task { await connect(); desktop.resume() } }

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                // SSE drives live updates; only perform a low-frequency safety sync
                // (every 30s, or 12s while SSE is reconnecting) instead of aggressive polling.
                let interval: UInt64 = (self?.streamState == .live) ? 30_000_000_000 : 12_000_000_000
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                await self?.refreshAgents()
            }
        }
    }

    func refreshProviderModels() async {
        if let m = try? await client.get("/api/providers/models", as: [String: ProviderModelCatalog].self) {
            providerModels = m
        }
    }

    func refreshAll() async {
        async let a: () = refreshProjects()
        async let b: () = refreshAgents()
        async let c: () = refreshOverview()
        async let d: () = refreshAutomation()
        _ = await (a, b, c, d)
    }
    func refreshProjects() async { if let p = try? await client.get("/api/projects", as: [Project].self) { projects = p } }
    func refreshAgents() async {
        let connection = client
        if let a = try? await connection.get("/api/agents", as: [Agent].self),
           !Task.isCancelled, connection === client {
            agents = a
            desktopTabs.bootstrapIfNeeded(from: a)
            if focusedAgent == nil, let active = desktopTabs.activeTab {
                focusedAgent = active.sessionId
            }
        }
    }
    func refreshOverview() async {
        let connection = client
        if let value = try? await connection.get("/api/overview", as: Overview.self),
           !Task.isCancelled, connection === client { overview = value }
    }

    private func refreshAutomation() async {
        guard automationAvailable else { return }
        let machine = activeMachine?.id
        if let status = try? await client.get("/api/automation/health", as: StudioWorkerHealth.self),
           machine == activeMachine?.id, !Task.isCancelled {
            automationRunning = status.online ? status.runningCount : 0
        }
    }

    // MARK: Events

    private func receive(_ ev: TimelineEvent) {
        // High-frequency live streaming deltas update per-session buffers without bloating liveEvents.
        if let sid = ev.session {
            switch ev.kind {
            case "agent.delta":
                if let d = ev.detail?["delta"]?.string { streamingText[sid, default: ""] += d }
                return
            case "agent.thinking_delta":
                if let d = ev.detail?["delta"]?.string { streamingThinking[sid, default: ""] += d }
                return
            case "agent.command_delta":
                if let d = ev.detail?["delta"]?.string {
                    let next = (streamingCommandOutput[sid] ?? "") + d
                    streamingCommandOutput[sid] = next.count > 12000 ? String(next.suffix(12000)) : next
                    let reference = ev.detail?["commandRef"]?.string ?? ev.detail?["itemId"]?.string ?? ev.detail?["toolUseId"]?.string
                    desktopTabs.tab(for: sid)?.engine.ingestCommandDelta(sessionId: sid, reference: reference, delta: d)
                }
                return
            case "agent.message":
                streamingText[sid] = nil
                streamingThinking[sid] = nil
            case "agent.command_done", "agent.command_failed", "agent.test":
                streamingCommandOutput[sid] = nil
            case "agent.done", "agent.error", "agent.stopped", "agent.ended", "agent.crashed":
                streamingText[sid] = nil
                streamingThinking[sid] = nil
                streamingCommandOutput[sid] = nil
                desktopTabs.tab(for: sid)?.engine.finishRunningCommands()
            default: break
            }
        }
        liveEvents.append(ev)
        if liveEvents.count > 600 { liveEvents.removeFirst(liveEvents.count - 600) }
        eventTick &+= 1
        desktopTabs.ingestEvent(ev, projects: projects, agents: agents)
        updateFollow(with: ev)
        if !fixtures, desktopTabs.activeTab == nil, ev.session == focusedAgent,
           ev.follow?["view"]?.string == "vnc", desktop.followAgents, !followPaused, !desktop.active {
            desktop.open(client: client, machine: activeMachine?.id, presentation: .full)
        }
        if ev.kind.hasPrefix("agent.approval") || Self.statusKinds.contains(ev.kind) {
            scheduleAgentRefresh()
        }
        if ev.notify == 1 {
            Notifier.shared.deliver(ev, foreground: UIApplication.shared.applicationState == .active)
            if UIApplication.shared.applicationState == .active { banner = ev }
        }
    }

    /// Events after which an agent's status (working, idle, approval, title)
    /// may have changed: the tab bar, chat and desktop re-read it at once.
    private static let statusKinds: Set<String> = [
        "agent.started", "agent.ended", "agent.done", "agent.updated", "agent.queue_changed", "agent.crashed",
        "agent.prompt", "agent.instruction", "agent.error", "agent.stopped", "agent.paused", "agent.resumed",
    ]
    @ObservationIgnored private var agentRefreshPending = false

    /// One /api/agents read for a burst of status events.
    func scheduleAgentRefresh() {
        guard !agentRefreshPending else { return }
        agentRefreshPending = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.agentRefreshPending = false
            await self?.refreshAgents()
        }
    }

    /// UI tests / offline demo: replays the recorded session in
    /// Fixtures/live.json through the live path, in a loop, stamped with the
    /// current time, so the deck and studio have something real to show.
    private struct LiveStep: Decodable { let after: Double; let event: TimelineEvent? }
    private func replayFixtureLive() async {
        #if DEBUG && targetEnvironment(simulator)
        if FollowRecording.enabled {
            guard let d = FollowRecording.data("live.json"),
                  let steps = try? JSONDecoder().decode([LiveStep].self, from: d) else { return }
            try? await Task.sleep(for: .seconds(1))
            let sample = FollowFrameSample()
            sample.begin()
            defer { sample.finish() }
            for step in steps {
                try? await Task.sleep(for: .seconds(step.after))
                guard !Task.isCancelled else { return }
                if let event = step.event { receive(event) }
            }
            try? await Task.sleep(for: .seconds(4))
            return
        }
        #endif
        guard fixtures, !ProcessInfo.processInfo.arguments.contains("-noLive"),
              let u = Bundle.main.url(forResource: "live", withExtension: "json", subdirectory: "Fixtures"),
              let d = try? Data(contentsOf: u), let steps = try? JSONDecoder().decode([LiveStep].self, from: d), !steps.isEmpty else { return }
        var n = 0
        while !Task.isCancelled {
            for s in steps {
                try? await Task.sleep(nanoseconds: UInt64(s.after * 1_000_000_000))
                guard let e = s.event else { continue }
                n += 1
                receive(TimelineEvent(id: 500_000 + n, ts: Date().timeIntervalSince1970 * 1000, kind: e.kind, project: e.project,
                                      session: e.session, title: e.title, detail: e.detail, notify: 0))
            }
        }
    }

    func updateFollow(with ev: TimelineEvent) {
        guard !followPaused, let session = ev.session else { return }
        if let followAgent, followAgent != session { return }
        if followAgent == nil, let wp = workspaceProject, ev.project != wp { return }
        guard let raw = ev.follow?["view"]?.string, let view = FollowFocus.View(rawValue: raw) else { return }
        if let pinned = followPinned, pinned != view { return }
        followFocus = FollowFocus(view: view, event: ev)
    }

    func project(_ id: String?) -> Project? {
        guard let id else { return nil }
        if let p = projects.first(where: { $0.id == id }) { return p }
        if id == Project.computerId { return .computer }
        if id == Project.homeId { return .home(at: homePath) }
        return nil
    }
    /// The account's home directory on the active machine (where sessions start).
    var homePath: String = "/home"
    func agent(_ id: String?) -> Agent? { agents.first { $0.id == id } }

    // MARK: Navigation (Agents, Terminal, Files, Settings + contextual sheets)

    func go(_ s: AppSection) {
        sheet = nil
        section = s
    }

    func openWorkspace(_ id: String) {
        workspace.open(project: id)
        filesProject = id
        if section == .agents && !Device.isPhone {
            splitTool = .files
        } else {
            section = .files
        }
        sheet = nil
        Task { _ = try? await client.send("POST", "/api/projects/\(id)/watch", ["minutes": 60], as: WatchState.self) }
    }

    /// Open a file in Files (or focus Code/Files on the active iPad desktop tab).
    func openFile(project: String, path: String, line: Int? = nil) {
        workspace.open(project: project)
        filesProject = project
        FilesState.shared.open(project: project, path: path, line: line)
        if let tab = desktopTabs.activeTab {
            let full = self.project(project)?.absolute(path) ?? path
            tab.files.open(project: Project.computerId, path: Project.computer.relative(full) ?? path, line: line)
            tab.codeMode = "manual"
            tab.openApp(.code, userInitiated: true)
        } else if section == .agents && !Device.isPhone {
            splitTool = .files
        } else {
            section = .files
        }
        sheet = nil
    }

    /// Show a tmux session (an agent's, a build's, a login) in Terminal;
    /// nil opens a new shell.
    func showTerminal(tmux: String?, title: String? = nil) {
        section = .terminal
        sheet = nil
        if let tmux {
            TerminalStore.shared.open(tmux: tmux, title: title)
        } else {
            let dir = agent(focusedAgent)?.cwd ?? project(filesProject ?? workspaceProject)?.path
            TerminalStore.shared.newShell(directory: dir, label: title)
        }
    }

    /// Focus an agent's desktop tab (iPad) or conversation (iPhone).
    func showAgent(_ id: String) {
        focusedAgent = id
        section = .agents
        sheet = nil
        if let a = agent(id) {
            desktopTabs.openOrSelectTab(for: a)
        }
        if let p = agent(id)?.project, let proj = project(p), !proj.isBuiltin {
            workspace.open(project: p)
            filesProject = p
            Task { _ = try? await client.send("POST", "/api/projects/\(p)/watch", ["minutes": 60], as: WatchState.self) }
        }
    }

    /// Starts a new, independent agent session in the account's home folder and
    /// opens it as a desktop tab. No project: the agent goes where the work is.
    func openNewAgentTab(agent kind: String, model: String?, effort: String?, prompt: String = "", cwd: String? = nil) async throws {
        var payload: [String: Any] = ["agent": kind, "runtime": "structured", "allowDuplicate": true]
        if let cwd { payload["cwd"] = cwd }
        if let model { payload["model"] = model }
        if let effort { payload["effort"] = effort }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { payload["prompt"] = trimmed }
        let res = try await client.send("POST", "/api/agents", payload, as: LaunchResult.self)
        await refreshAgents()
        guard let key = res.sessionKey else { return }
        if let launched = agent(key) {
            let tab = desktopTabs.openOrSelectTab(for: launched)
            tab.focusWindow(.chat, userInitiated: false)
        } else {
            let tab = AgentDesktopTab(sessionId: key, projectId: nil, agentType: kind, model: model, ownsSession: true)
            desktopTabs.tabs.append(tab)
            desktopTabs.activeTabId = tab.id
            desktopTabs.persist()
        }
        focusedAgent = key
    }

    /// Strict session lifecycle: genuinely terminates the tab's agent session
    /// on the server and verifies termination before removing the tab.
    func terminateAndCloseTab(_ tab: AgentDesktopTab) async throws {
        struct EndSessionResult: Decodable {
            let ok: Bool
            let terminated: Bool?
            let verified: Bool?
            let alreadyStopped: Bool?
        }

        let connection = client
        if tab.ownsSession {
            let result = try await connection.send(
                "POST", "/api/agents/\(tab.sessionId.pathSegment)/end", ["confirm": true], as: EndSessionResult.self
            )
            guard result.ok, result.verified == true else {
                throw GatewayError(status: 409, message: "Session cleanup is pending. Retry closing this tab.", body: nil)
            }
        }
        guard connection === client, desktopTabs.tab(for: tab.sessionId) === tab else { return }
        TerminalStore.shared.forgetDesktop(tab.sessionId)
        streamingText[tab.sessionId] = nil
        streamingThinking[tab.sessionId] = nil
        streamingCommandOutput[tab.sessionId] = nil
        desktopTabs.removeTab(tab.id)
        focusedAgent = desktopTabs.activeTab?.sessionId
        await refreshAgents()
    }

    func openSplit(_ tool: SplitTool) {
        if tool == .desktop && !desktop.active {
            desktop.open(client: client, machine: activeMachine?.id, presentation: .split)
        }
        if section != .agents { section = .agents }
        withAnimation(.snappy(duration: 0.22)) {
            splitTool = (splitTool == tool) ? nil : tool
        }
    }

    func closeSplit() {
        withAnimation(.snappy(duration: 0.2)) { splitTool = nil }
    }

    func renameAgent(_ id: String, to title: String) async {
        _ = try? await client.send("PATCH", "/api/agents/\(id.pathSegment)", ["title": title], as: Agent.self)
        await refreshAgents()
    }

    func archiveAgent(_ id: String, archived: Bool) async {
        _ = try? await client.send("PATCH", "/api/agents/\(id.pathSegment)", ["archived": archived], as: Agent.self)
        await refreshAgents()
    }

    func updateAgentConfig(_ id: String, model: String?, effort: String?) async {
        var body: [String: Any] = [:]
        if let model { body["model"] = model }
        if let effort { body["effort"] = effort }
        _ = try? await client.send("PATCH", "/api/agents/\(id.pathSegment)", body, as: Agent.self)
        await refreshAgents()
    }

    func showDesktop(follow: Bool) {
        if !desktop.active {
            desktop.open(client: client, machine: activeMachine?.id, presentation: .full)
        }
        if !follow {
            showFullScreenDesktop = true
        }
    }

    func enableDesktopControl() async throws {
        let machine = activeMachine?.id
        let target = desktop.display
        let connection = client
        if target == "99" {
            do {
                let current = try await connection.get("/api/live-work", as: LiveWorkSnapshot.self, timeout: 6)
                if current.active && current.browser.humanCheck != true {
                    guard current.controllable, let id = current.id else {
                        throw GatewayError(status: 409, message: "Use the owning web dashboard to take over this Live Work session.", body: nil)
                    }
                    _ = try await connection.send("POST", "/api/live-work/control",
                        ["action": "takeover", "jobId": id], as: LiveWorkSnapshot.self, timeout: 12)
                }
            } catch let error as GatewayError where [403, 404, 503].contains(error.status) {
                // Other paired computers may have a :99 desktop and no Live Work bridge.
            }
        }
        guard machine == activeMachine?.id, target == desktop.display else { return }
        desktop.setControl(true)
        desktop.focusKeyboard()
    }

    func toggleDesktop() {
        if showFullScreenDesktop {
            showFullScreenDesktop = false
        } else {
            showDesktop(follow: false)
        }
    }

    func openGitBuilds(project id: String?) {
        guard let target = id ?? agent(focusedAgent)?.project ?? filesProject ?? projects.first(where: { $0.git })?.id ?? projects.first?.id else { return }
        gitBuildsSheet = ProjectSheetItem(id: target)
    }

    func draftFileContext(for agent: Agent, path: String, selectedText: String? = nil) {
        let context: String
        if let selectedText, !selectedText.isEmpty {
            context = "Selected text from \(path):\n" + selectedText.prefix(8000).split(separator: "\n", omittingEmptySubsequences: false)
                .map { "    " + String($0) }.joined(separator: "\n")
        } else {
            context = "File for context: \(path)"
        }
        agentContextDrafts[agent.id] = context
        showAgent(agent.id)
    }

    func openAgent(_ id: String) { showAgent(id) }
    func attachTerminal(_ tmux: String) { showTerminal(tmux: tmux) }
}
