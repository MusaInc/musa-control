import SwiftUI
import Observation

// MARK: - Desktop Applications & Appearance

enum DesktopAppKind: String, CaseIterable, Identifiable, Hashable, Codable {
    case code
    case terminal
    case files
    case photos
    case github
    case browser
    case chat
    case remoteDesktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .code: return "Code"
        case .terminal: return "Terminal"
        case .files: return "Files"
        case .photos: return "Photos"
        case .github: return "GitHub"
        case .browser: return "Browser"
        case .chat: return "Agent Chat"
        case .remoteDesktop: return "Remote Desktop"
        }
    }

    var icon: String {
        switch self {
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .terminal: return "terminal.fill"
        case .files: return "folder.fill"
        case .photos: return "photo.on.rectangle.angled"
        case .github: return "arrow.triangle.branch"
        case .browser: return "safari.fill"
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .remoteDesktop: return "display"
        }
    }

    var accentColors: (Color, Color) {
        switch self {
        case .code: return (Color(red: 0.22, green: 0.52, blue: 0.98), Color(red: 0.38, green: 0.32, blue: 0.96))
        case .terminal: return (Color(red: 0.16, green: 0.19, blue: 0.24), Color(red: 0.08, green: 0.10, blue: 0.13))
        case .files: return (Color(red: 0.18, green: 0.64, blue: 0.98), Color(red: 0.10, green: 0.44, blue: 0.88))
        case .photos: return (Color(red: 0.96, green: 0.42, blue: 0.36), Color(red: 0.96, green: 0.68, blue: 0.24))
        case .github: return (Color(red: 0.54, green: 0.34, blue: 0.94), Color(red: 0.32, green: 0.20, blue: 0.72))
        case .browser: return (Color(red: 0.14, green: 0.72, blue: 0.88), Color(red: 0.18, green: 0.46, blue: 0.94))
        case .chat: return (Color(red: 0.16, green: 0.76, blue: 0.56), Color(red: 0.10, green: 0.54, blue: 0.46))
        case .remoteDesktop: return (Color(red: 0.34, green: 0.44, blue: 0.58), Color(red: 0.18, green: 0.24, blue: 0.36))
        }
    }

    /// Default relative window layout (normalized origin & size within desktop canvas)
    /// so multiple applications open cleanly without piling directly on top of each other.
    var defaultNormalizedRect: CGRect {
        switch self {
        case .code:          return CGRect(x: 0.03, y: 0.04, width: 0.62, height: 0.84)
        case .chat:          return CGRect(x: 0.66, y: 0.04, width: 0.31, height: 0.84)
        case .terminal:      return CGRect(x: 0.06, y: 0.14, width: 0.58, height: 0.72)
        case .files:         return CGRect(x: 0.04, y: 0.06, width: 0.58, height: 0.78)
        case .photos:        return CGRect(x: 0.10, y: 0.07, width: 0.62, height: 0.78)
        case .github:        return CGRect(x: 0.08, y: 0.06, width: 0.60, height: 0.80)
        case .browser:       return CGRect(x: 0.07, y: 0.05, width: 0.64, height: 0.82)
        case .remoteDesktop: return CGRect(x: 0.05, y: 0.05, width: 0.68, height: 0.82)
        }
    }

    static func forSurface(_ surface: LiveSurface) -> DesktopAppKind {
        switch surface {
        case .codeEditor, .codeSearch: return .code
        case .terminal: return .terminal
        case .imageViewer, .visualArtifact: return .photos
        case .browser: return .browser
        case .desktop: return .remoteDesktop
        case .fileBrowser: return .files
        }
    }
}

enum DesktopWallpaper: String, CaseIterable, Identifiable, Codable {
    case studioAurora
    case coastalGlass
    case emberStudio
    case monochromePro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .studioAurora: return "Studio Aurora"
        case .coastalGlass: return "Coastal Glass"
        case .emberStudio: return "Ember Studio"
        case .monochromePro: return "Monochrome Pro"
        }
    }
}

enum DesktopControlMode: String, Equatable {
    case agent   // Default: mouse, windows and apps follow the agent automatically
    case manual  // User interacted directly; visual navigation paused, agent keeps running
}

// MARK: - Window & Virtual Mouse State

struct DesktopWindowState: Identifiable, Equatable {
    let id: DesktopAppKind
    var normalizedRect: CGRect
    var savedRectBeforeMaximize: CGRect? = nil
    var zIndex: Double
    var isOpen: Bool
    var isMinimized: Bool = false
    var isMaximized: Bool = false
}

struct VirtualMouseState: Equatable {
    var position: CGPoint = CGPoint(x: 0.50, y: 0.45)  // Normalized 0...1 within desktop canvas
    var isVisible: Bool = false
    var isClicking: Bool = false
    var clickCount: Int = 0
    var statusTag: String? = nil
}

// MARK: - Per-Tab Virtual Desktop

/// One independent Chrome-style tab = one independent AI agent session = one
/// independent virtual desktop with its own windows, LiveActivityEngine, mouse
/// pointer, wallpaper and control mode.
@MainActor
@Observable
final class AgentDesktopTab: Identifiable {
    let id: String
    let sessionId: String
    var customTitle: String?
    var projectId: String?
    var agentType: String
    var model: String?
    var wallpaper: DesktopWallpaper
    let engine: LiveActivityEngine

    var windows: [DesktopAppKind: DesktopWindowState] = [:]
    var focusedApp: DesktopAppKind? = .code
    var fullscreenApp: DesktopAppKind? = nil
    var controlMode: DesktopControlMode = .agent
    var mouse = VirtualMouseState()

    /// Tracks the file path most recently edited by the agent (used to warn
    /// clearly if the user manually edits the same file concurrently).
    var agentActiveFilePath: String? = nil

    /// Normalized dock icon centers reported by the dock view for accurate mouse travel.
    var dockIconCenters: [DesktopAppKind: CGPoint] = [:]

    private var topZ: Double = 10
    private var mouseTask: Task<Void, Never>? = nil

    init(
        sessionId: String,
        projectId: String?,
        agentType: String,
        model: String? = nil,
        customTitle: String? = nil,
        wallpaper: DesktopWallpaper = .studioAurora
    ) {
        self.id = sessionId
        self.sessionId = sessionId
        self.projectId = projectId
        self.agentType = agentType
        self.model = model
        self.customTitle = customTitle
        self.wallpaper = wallpaper
        self.engine = LiveActivityEngine()
        self.engine.activeSessionId = sessionId

        // Open Code + Agent Chat side-by-side by default so the desktop immediately
        // feels alive and purposeful without crowding the screen.
        self.windows[.code] = DesktopWindowState(
            id: .code,
            normalizedRect: DesktopAppKind.code.defaultNormalizedRect,
            zIndex: 2,
            isOpen: true
        )
        self.windows[.chat] = DesktopWindowState(
            id: .chat,
            normalizedRect: DesktopAppKind.chat.defaultNormalizedRect,
            zIndex: 1,
            isOpen: true
        )
    }

    var openWindowsSorted: [DesktopWindowState] {
        windows.values
            .filter { $0.isOpen && !$0.isMinimized }
            .sorted { $0.zIndex < $1.zIndex }
    }

    var openApps: Set<DesktopAppKind> {
        Set(windows.values.filter(\.isOpen).map(\.id))
    }

    var minimizedApps: [DesktopAppKind] {
        windows.values.filter { $0.isOpen && $0.isMinimized }.map(\.id)
    }

    // MARK: - Window Management

    func openApp(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        topZ += 1
        if var existing = windows[kind] {
            existing.isOpen = true
            existing.isMinimized = false
            existing.zIndex = topZ
            windows[kind] = existing
        } else {
            windows[kind] = DesktopWindowState(
                id: kind,
                normalizedRect: kind.defaultNormalizedRect,
                zIndex: topZ,
                isOpen: true
            )
        }
        focusedApp = kind
        if fullscreenApp != nil && fullscreenApp != kind {
            fullscreenApp = nil
        }
    }

    func closeApp(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        windows[kind]?.isOpen = false
        windows[kind]?.isMinimized = false
        windows[kind]?.isMaximized = false
        if fullscreenApp == kind { fullscreenApp = nil }
        if focusedApp == kind {
            focusedApp = openWindowsSorted.last?.id
        }
    }

    func minimizeApp(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        windows[kind]?.isMinimized = true
        if fullscreenApp == kind { fullscreenApp = nil }
        if focusedApp == kind {
            focusedApp = openWindowsSorted.last?.id
        }
    }

    func toggleMaximize(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        guard var win = windows[kind] else { return }
        topZ += 1
        win.zIndex = topZ
        if win.isMaximized {
            win.normalizedRect = win.savedRectBeforeMaximize ?? kind.defaultNormalizedRect
            win.savedRectBeforeMaximize = nil
            win.isMaximized = false
        } else {
            win.savedRectBeforeMaximize = win.normalizedRect
            win.normalizedRect = CGRect(x: 0.015, y: 0.015, width: 0.97, height: 0.93)
            win.isMaximized = true
        }
        windows[kind] = win
        focusedApp = kind
    }

    func toggleFullscreen(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        if fullscreenApp == kind {
            fullscreenApp = nil
        } else {
            openApp(kind, userInitiated: false)
            fullscreenApp = kind
        }
    }

    func focusWindow(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        guard var win = windows[kind] else {
            openApp(kind, userInitiated: userInitiated)
            return
        }
        topZ += 1
        win.isOpen = true
        win.isMinimized = false
        win.zIndex = topZ
        windows[kind] = win
        focusedApp = kind
    }

    func updateWindowRect(_ kind: DesktopAppKind, to rect: CGRect, userInitiated: Bool) {
        if userInitiated { takeManualControl() }
        guard var win = windows[kind] else { return }
        let clampedW = min(max(rect.width, 0.24), 0.98)
        let clampedH = min(max(rect.height, 0.26), 0.95)
        let clampedX = min(max(rect.origin.x, 0.005), max(0.005, 1.0 - clampedW - 0.005))
        let clampedY = min(max(rect.origin.y, 0.005), max(0.005, 0.96 - clampedH))
        win.normalizedRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        win.isMaximized = false
        windows[kind] = win
    }

    // MARK: - Agent Control vs Manual Control

    func takeManualControl() {
        guard controlMode != .manual else { return }
        controlMode = .manual
        engine.pauseFollowing()
        mouseTask?.cancel()
        mouse.isVisible = false
        mouse.statusTag = nil
    }

    func returnToAgentControl() {
        controlMode = .agent
        engine.catchUpInstantly()
        if let latest = engine.currentAction {
            choreographAgentAction(latest)
        }
    }

    // MARK: - Event Ingestion & Virtual Mouse Choreography

    func ingest(_ ev: TimelineEvent, projects: [Project], agentName: String?) {
        // Track file currently being edited by the agent for concurrent-edit warnings
        if ev.kind == "agent.edit" || ev.kind == "file.changed",
           let path = ev.detail?["path"]?.string ?? ev.follow?["path"]?.string {
            agentActiveFilePath = path
        }
        let prevActionId = engine.currentAction?.id
        engine.ingest(ev, projects: projects, agentName: agentName)
        guard controlMode == .agent, let next = engine.currentAction, next.id != prevActionId else { return }
        choreographAgentAction(next)
    }

    func choreographAgentAction(_ action: LiveAction) {
        guard controlMode == .agent else { return }
        let targetApp: DesktopAppKind = {
            if case .runCommand(_, _, _, _, let isGit, _, _, _, _) = action.payload, isGit {
                return .terminal
            }
            return DesktopAppKind.forSurface(action.surface)
        }()

        // Respect pinned surface
        if let pinned = engine.pinnedSurface, DesktopAppKind.forSurface(pinned) != targetApp {
            return
        }

        let mult = engine.effectiveSpeedMultiplier
        let alreadyOpenAndFocused = (windows[targetApp]?.isOpen == true && windows[targetApp]?.isMinimized == false && focusedApp == targetApp)

        // Instant / high-backpressure mode: open immediately without extra mouse hops
        if mult >= 50.0 {
            openApp(targetApp, userInitiated: false)
            if let rect = windows[targetApp]?.normalizedRect {
                mouse.position = CGPoint(x: rect.midX, y: rect.midY)
                mouse.isVisible = true
                mouse.statusTag = action.title
            }
            return
        }

        mouseTask?.cancel()
        mouseTask = Task { @MainActor in
            mouse.isVisible = true
            mouse.statusTag = action.title

            // Step 1: If the target app isn't open (or is minimized), glide to its Dock icon and click it!
            if !alreadyOpenAndFocused {
                let dockPos = dockIconCenters[targetApp] ?? defaultDockPoint(for: targetApp)
                withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: max(0.18, 0.42 / mult))) {
                    mouse.position = dockPos
                }
                try? await Task.sleep(nanoseconds: UInt64(max(140.0, 380.0 / mult) * 1_000_000))
                if Task.isCancelled { return }

                // Click ripple on dock icon
                mouse.isClicking = true
                mouse.clickCount &+= 1
                try? await Task.sleep(nanoseconds: UInt64(max(60.0, 110.0 / mult) * 1_000_000))
                mouse.isClicking = false
                if Task.isCancelled { return }

                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    openApp(targetApp, userInitiated: false)
                }
                try? await Task.sleep(nanoseconds: UInt64(max(90.0, 180.0 / mult) * 1_000_000))
                if Task.isCancelled { return }
            }

            // Step 2: Glide mouse smoothly into the active working region of the window
            if let rect = windows[targetApp]?.normalizedRect {
                let dest = targetPoint(inside: rect, for: action)
                withAnimation(.timingCurve(0.25, 0.9, 0.35, 1.0, duration: max(0.16, 0.36 / mult))) {
                    mouse.position = dest
                }
                try? await Task.sleep(nanoseconds: UInt64(max(120.0, 340.0 / mult) * 1_000_000))
                if Task.isCancelled { return }

                // Subtle click/focus pulse inside the window
                mouse.isClicking = true
                mouse.clickCount &+= 1
                try? await Task.sleep(nanoseconds: 90_000_000)
                mouse.isClicking = false
            }

            // Fade status tag gently after settling
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled && mouse.statusTag == action.title {
                withAnimation(.easeOut(duration: 0.3)) {
                    mouse.statusTag = nil
                }
            }
        }
    }

    private func defaultDockPoint(for app: DesktopAppKind) -> CGPoint {
        let all = DesktopAppKind.allCases
        let idx = all.firstIndex(of: app) ?? 0
        let span: CGFloat = 0.52
        let startX: CGFloat = (1.0 - span) / 2.0
        let step = span / CGFloat(max(1, all.count - 1))
        return CGPoint(x: startX + CGFloat(idx) * step, y: 0.95)
    }

    private func targetPoint(inside rect: CGRect, for action: LiveAction) -> CGPoint {
        switch action.payload {
        case .editFile, .openFile:
            return CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.46)
        case .searchCode:
            return CGPoint(x: rect.minX + rect.width * 0.35, y: rect.minY + rect.height * 0.22)
        case .runCommand:
            return CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.35)
        case .showImage, .showVisual:
            return CGPoint(x: rect.midX, y: rect.midY)
        default:
            return CGPoint(x: rect.midX, y: rect.midY)
        }
    }
}

// MARK: - Multi-Agent Chrome Tab Store

@MainActor
@Observable
final class DesktopTabStore {
    var tabs: [AgentDesktopTab] = []
    var activeTabId: String? = nil

    var activeTab: AgentDesktopTab? {
        if let id = activeTabId, let found = tabs.first(where: { $0.id == id }) { return found }
        return tabs.first
    }

    func tab(for sessionId: String) -> AgentDesktopTab? {
        tabs.first { $0.sessionId == sessionId }
    }

    /// Opens an existing tab for `agent` or creates a fresh independent desktop tab.
    @discardableResult
    func openOrSelectTab(for agent: Agent, wallpaper: DesktopWallpaper? = nil) -> AgentDesktopTab {
        if let existing = tabs.first(where: { $0.sessionId == agent.id }) {
            existing.projectId = agent.project ?? existing.projectId
            existing.model = agent.model ?? existing.model
            activeTabId = existing.id
            return existing
        }
        let defaultWall = wallpaper ?? DesktopWallpaper.allCases[tabs.count % DesktopWallpaper.allCases.count]
        let tab = AgentDesktopTab(
            sessionId: agent.id,
            projectId: agent.project,
            agentType: agent.agent,
            model: agent.model,
            customTitle: agent.customTitle,
            wallpaper: defaultWall
        )
        tabs.append(tab)
        activeTabId = tab.id
        return tab
    }

    /// Ensures the tab bar has tabs for live sessions on initial connect without
    /// resurrecting tabs the user explicitly closed.
    func bootstrapIfNeeded(from agents: [Agent]) {
        guard tabs.isEmpty else {
            // Update metadata on existing tabs
            for tab in tabs {
                if let a = agents.first(where: { $0.id == tab.sessionId }) {
                    tab.projectId = a.project ?? tab.projectId
                    tab.model = a.model ?? tab.model
                }
            }
            return
        }
        let live = agents.filter { $0.isLive && !$0.isArchived }
        if !live.isEmpty {
            for a in live.prefix(5) {
                _ = openOrSelectTab(for: a)
            }
            activeTabId = tabs.first?.id
        } else if let first = agents.first(where: { !$0.isArchived }) {
            _ = openOrSelectTab(for: first)
        }
    }

    func selectTab(_ id: String) {
        if tabs.contains(where: { $0.id == id }) {
            activeTabId = id
        }
    }

    func renameTab(_ id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tab = tabs.first(where: { $0.id == id }) {
            tab.customTitle = trimmed.isEmpty ? nil : trimmed
        }
    }

    func moveTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard tabs.indices.contains(sourceIndex),
              destinationIndex >= 0, destinationIndex <= tabs.count,
              sourceIndex != destinationIndex else { return }
        let item = tabs.remove(at: sourceIndex)
        let target = destinationIndex > sourceIndex ? destinationIndex - 1 : destinationIndex
        tabs.insert(item, at: min(max(0, target), tabs.count))
    }

    func removeTab(_ id: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: idx)
        if activeTabId == id {
            if tabs.indices.contains(idx) {
                activeTabId = tabs[idx].id
            } else {
                activeTabId = tabs.last?.id
            }
        }
    }

    func reset() {
        tabs = []
        activeTabId = nil
    }

    func ingestEvent(_ ev: TimelineEvent, projects: [Project], agents: [Agent]) {
        if let sid = ev.session, let tab = tabs.first(where: { $0.sessionId == sid }) {
            let name = agents.first(where: { $0.id == sid })?.agentName
            tab.ingest(ev, projects: projects, agentName: name)
            return
        }
        // Project-scoped visual/screenshot events route to matching active tabs
        if ev.session == nil, let proj = ev.project {
            for tab in tabs where tab.projectId == proj {
                let name = agents.first(where: { $0.id == tab.sessionId })?.agentName
                tab.ingest(ev, projects: projects, agentName: name)
            }
        }
    }

    func ingestCommandDelta(sessionId: String, delta: String) {
        if let tab = tabs.first(where: { $0.sessionId == sessionId }) {
            tab.engine.ingestCommandDelta(sessionId: sessionId, delta: delta)
        }
    }
}
