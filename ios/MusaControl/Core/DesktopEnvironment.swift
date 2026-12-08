import WebKit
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
        case .chat:          return CGRect(x: 0.015, y: 0.03, width: 0.285, height: 0.90)
        case .code:          return CGRect(x: 0.315, y: 0.03, width: 0.67, height: 0.60)
        case .terminal:      return CGRect(x: 0.40, y: 0.645, width: 0.585, height: 0.31)
        case .files:         return CGRect(x: 0.33, y: 0.05, width: 0.62, height: 0.78)
        case .photos:        return CGRect(x: 0.34, y: 0.04, width: 0.64, height: 0.84)
        case .github:        return CGRect(x: 0.32, y: 0.06, width: 0.64, height: 0.82)
        case .browser:       return CGRect(x: 0.33, y: 0.035, width: 0.65, height: 0.88)
        case .remoteDesktop: return CGRect(x: 0.31, y: 0.04, width: 0.67, height: 0.86)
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

struct DesktopWindowState: Identifiable, Equatable, Codable {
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

// MARK: - Per-Tab Browser

/// The Browser app's state lives on the tab, so switching tabs keeps each
/// desktop's page. Agent navigations come only from real tool calls
/// (`LiveActionPayload.openWeb`); the page is then loaded on this device, which
/// is labelled as such and never replays non-GET requests.
@MainActor
@Observable
final class DesktopBrowserState {
    enum Source: Equatable { case none, user, agent(String) }

    var address: String = ""
    var url: URL? = nil
    /// Bumped to make the web view load `url` (a user or agent navigation).
    var loadToken: Int = 0
    var source: Source = .none
    /// An agent navigation that was not opened automatically (it looked like it
    /// carried a one-time token), waiting for the user to choose to load it.
    var heldAgentURL: String? = nil
    var showingPreview = false

    /// Gateway projects reach the machine's own dev servers through the
    /// authenticated preview proxy; any other http(s) URL loads directly.
    static func resolve(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            if text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") || text.hasPrefix("0.0.0.0") { text = "http://" + text }
            else if text.contains(".") && !text.contains(" ") { text = "https://" + text }
            else {
                var c = URLComponents(string: "https://duckduckgo.com/")
                c?.queryItems = [URLQueryItem(name: "q", value: text)]
                return c?.url
            }
        }
        guard let u = URL(string: text), let scheme = u.scheme?.lowercased() else { return nil }
        if scheme == "mcpreview" { return u }
        guard scheme == "http" || scheme == "https" else { return nil }
        if let host = u.host?.lowercased(), ["localhost", "127.0.0.1", "0.0.0.0", "::1"].contains(host) {
            let port = u.port ?? (scheme == "https" ? 443 : 80)
            var c = URLComponents()
            c.scheme = "mcpreview"
            c.host = String(port)
            c.path = u.path.isEmpty ? "/" : u.path
            c.percentEncodedQuery = URLComponents(url: u, resolvingAgainstBaseURL: false)?.percentEncodedQuery
            c.fragment = u.fragment
            return c.url
        }
        return u
    }

    /// URLs that look like one-time links (sign-in codes, signatures, tokens)
    /// are not reopened automatically: loading them again could use them up.
    static func isSafeToReopen(_ raw: String) -> Bool {
        guard let c = URLComponents(string: raw) else { return false }
        let sensitive = ["token", "code", "key", "sig", "signature", "auth", "session", "otp", "password", "secret", "state", "nonce"]
        for item in c.queryItems ?? [] {
            let name = item.name.lowercased()
            if sensitive.contains(where: { name == $0 || name.hasSuffix("_" + $0) || name.hasPrefix($0 + "_") }) { return false }
        }
        return true
    }

    func open(_ raw: String, by origin: Source) {
        guard let u = Self.resolve(raw) else { return }
        url = u
        address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        source = origin
        heldAgentURL = nil
        showingPreview = false
        loadToken &+= 1
    }

    func showAgentVisit(id: String, url raw: String?) {
        guard let raw else { return }
        if case .agent(let current) = source, current == id { return }
        if Self.isSafeToReopen(raw) {
            open(raw, by: .agent(id))
        } else {
            heldAgentURL = raw
            address = raw
        }
    }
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
    let browser = DesktopBrowserState()
    @ObservationIgnored lazy var webDataStore = WKWebsiteDataStore.nonPersistent()
    let files: FilesState
    var terminalMode = "stream"
    var codeMode = "live"
    var photosMode = "live"

    /// Only the visible tab animates its pointer; background tabs still move
    /// their windows to follow their agent, instantly and without rendering.
    var isVisible: Bool = true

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

    /// The window area (above the dock) in points, reported by the desktop
    /// view; background tabs keep the last size so their windows place well.
    var windowArea: CGSize = CGSize(width: 1180, height: 680) {
        didSet {
            // Only real size changes (rotation, Split View) re-fit windows.
            if abs(oldValue.width - windowArea.width) > 1 || abs(oldValue.height - windowArea.height) > 1 { fitWindowsToArea() }
        }
    }
    var metrics: WindowLayout.Metrics { WindowLayout.Metrics(canvas: windowArea) }
    /// Where a window being dragged would snap (drawn as a translucent preview).
    var snapPreview: CGRect? = nil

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
        self.files = FilesState(storageKey: MachineStore.scoped("desktop.files." + sessionId, MachineStore.activeId))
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
        self.engine.onPresent = { [weak self] action in
            self?.choreographAgentAction(action)
        }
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

    /// Rects of the other visible windows (for placement and magnets).
    func otherRects(than kind: DesktopAppKind) -> [CGRect] {
        windows.values.filter { $0.id != kind && $0.isOpen && !$0.isMinimized }.map(\.normalizedRect)
    }

    func openApp(_ kind: DesktopAppKind, userInitiated: Bool) {
        if userInitiated { engine.reviewingHistory = false }
        if userInitiated { takeManualControl() }
        topZ += 1
        if var existing = windows[kind] {
            if !existing.isOpen && !existing.isMaximized {
                // Reopening: back where it was if that's still free, else a free spot.
                existing.normalizedRect = WindowLayout.place(preferred: existing.normalizedRect, others: otherRects(than: kind), metrics)
            }
            existing.isOpen = true
            existing.isMinimized = false
            existing.zIndex = topZ
            windows[kind] = existing
        } else {
            windows[kind] = DesktopWindowState(
                id: kind,
                normalizedRect: WindowLayout.place(preferred: kind.defaultNormalizedRect, others: otherRects(than: kind), metrics),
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
            win.normalizedRect = WindowLayout.clamp(win.savedRectBeforeMaximize ?? kind.defaultNormalizedRect, metrics)
            win.savedRectBeforeMaximize = nil
            win.isMaximized = false
        } else {
            win.savedRectBeforeMaximize = win.normalizedRect
            win.normalizedRect = metrics.bounds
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

    /// Moving or resizing a window, optionally pulled onto nearby edges
    /// (`magnet`). It always ends fully on-screen and at least minimum size.
    /// Arranging windows is not taking over, so the agent keeps control.
    func updateWindowRect(_ kind: DesktopAppKind, to rect: CGRect, userInitiated: Bool, magnet: Bool = false) {
        guard var win = windows[kind] else { return }
        var r = WindowLayout.clamp(rect, metrics)
        if magnet { r = WindowLayout.magnet(r, others: otherRects(than: kind), metrics) }
        win.normalizedRect = r
        win.isMaximized = false
        win.savedRectBeforeMaximize = nil
        windows[kind] = win
    }

    /// Snaps a window to half, quarter or full desktop.
    func snap(_ kind: DesktopAppKind, to zone: WindowLayout.SnapZone) {
        guard var win = windows[kind] else { return }
        topZ += 1
        if win.savedRectBeforeMaximize == nil { win.savedRectBeforeMaximize = win.normalizedRect }
        win.normalizedRect = WindowLayout.rect(for: zone, metrics)
        win.isMaximized = zone == .maximize
        win.isMinimized = false
        win.zIndex = topZ
        windows[kind] = win
        focusedApp = kind
        snapPreview = nil
    }

    /// Tiles every visible window so none overlap: the chat keeps a column on
    /// the left, the other apps share the rest (focused app first).
    func arrangeWindows() {
        fullscreenApp = nil
        var visible = windows.values.filter { $0.isOpen && !$0.isMinimized }.sorted { $0.zIndex > $1.zIndex }.map(\.id)
        guard !visible.isEmpty else { return }
        let hasChat = visible.contains(.chat)
        if hasChat { visible.removeAll { $0 == .chat }; visible.insert(.chat, at: 0) }
        let rects = WindowLayout.tile(count: visible.count, leadColumn: hasChat && visible.count > 1, metrics)
        for (kind, r) in zip(visible, rects) {
            windows[kind]?.normalizedRect = r
            windows[kind]?.isMaximized = false
            windows[kind]?.savedRectBeforeMaximize = nil
        }
    }

    /// ⌘` — bring the next visible window to the front.
    func cycleFocus() {
        let visible = openWindowsSorted.map(\.id)
        guard visible.count > 1, let current = focusedApp, let i = visible.firstIndex(of: current) else {
            if let first = openWindowsSorted.first?.id { focusWindow(first, userInitiated: false) }
            return
        }
        focusWindow(visible[(i + visible.count - 1) % visible.count], userInitiated: false)
    }

    /// Keeps every window fully visible after a rotation or Split View resize.
    func fitWindowsToArea() {
        for (kind, win) in windows {
            let r = win.isMaximized ? metrics.bounds : WindowLayout.clamp(win.normalizedRect, metrics)
            if r != win.normalizedRect { windows[kind]?.normalizedRect = r }
        }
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
        codeMode = "live"
        photosMode = "live"
        terminalMode = "stream"
        // Presents the latest action, which choreographs the desktop via onPresent.
        engine.catchUpInstantly()
    }

    // MARK: - Event Ingestion & Virtual Mouse Choreography

    func ingest(_ ev: TimelineEvent, projects: [Project], agentName: String?) {
        // Track file currently being edited by the agent for concurrent-edit warnings
        if ev.kind == "agent.edit" || ev.kind == "file.changed",
           let path = ev.detail?["path"]?.string ?? ev.follow?["path"]?.string {
            agentActiveFilePath = path
        }
        engine.ingest(ev, projects: projects, agentName: agentName)
    }

    func choreographAgentAction(_ action: LiveAction) {
        guard controlMode == .agent else { return }
        switch action.payload {
        case .openWeb(let url, _, _):
            browser.showAgentVisit(id: action.id, url: url)
        case .showBrowser(_, let url):
            if let url { browser.showAgentVisit(id: action.id, url: url) } else { browser.showingPreview = true }
        default:
            break
        }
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

        // Background tab, instant or high-backpressure mode: open immediately without mouse hops
        if mult >= 50.0 || !isVisible {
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

    /// Changes whenever something worth saving about this desktop changes.
    var persistSignature: String {
        let wins = windows.values.sorted { $0.id.rawValue < $1.id.rawValue }.map {
            "\($0.id.rawValue):\($0.isOpen ? 1 : 0)\($0.isMinimized ? 1 : 0)\($0.isMaximized ? 1 : 0):\(Int($0.normalizedRect.minX * 1000)),\(Int($0.normalizedRect.minY * 1000)),\(Int($0.normalizedRect.width * 1000)),\(Int($0.normalizedRect.height * 1000))"
        }
        return ([wallpaper.rawValue, customTitle ?? "", focusedApp?.rawValue ?? ""] + wins).joined(separator: "|")
    }

    var snapshot: SavedDesktopTab {
        SavedDesktopTab(
            sessionId: sessionId, projectId: projectId, agentType: agentType, model: model,
            customTitle: customTitle, wallpaper: wallpaper,
            windows: Array(windows.values), focusedApp: focusedApp
        )
    }

    func restore(from saved: SavedDesktopTab) {
        customTitle = saved.customTitle ?? customTitle
        wallpaper = saved.wallpaper
        if !saved.windows.isEmpty {
            windows = Dictionary(saved.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            topZ = max(topZ, (saved.windows.map(\.zIndex).max() ?? 10) + 1)
        }
        focusedApp = saved.focusedApp ?? focusedApp
        // A layout saved on another orientation or screen comes back on-screen.
        fitWindowsToArea()
    }

    private func defaultDockPoint(for app: DesktopAppKind) -> CGPoint {
        let all = DesktopAppKind.allCases
        let idx = all.firstIndex(of: app) ?? 0
        let span: CGFloat = 0.52
        let startX: CGFloat = (1.0 - span) / 2.0
        let step = span / CGFloat(max(1, all.count - 1))
        return CGPoint(x: startX + CGFloat(idx) * step, y: 1.06)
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

struct SavedDesktopTab: Codable, Equatable {
    let sessionId: String
    let projectId: String?
    let agentType: String
    let model: String?
    let customTitle: String?
    let wallpaper: DesktopWallpaper
    let windows: [DesktopWindowState]
    let focusedApp: DesktopAppKind?
}

// MARK: - Multi-Agent Chrome Tab Store

@MainActor
@Observable
final class DesktopTabStore {
    var tabs: [AgentDesktopTab] = []
    var activeTabId: String? = nil {
        didSet { syncVisibility() }
    }
    /// UserDefaults key for this machine's saved tabs (set by AppModel); nil = not saved.
    @ObservationIgnored var persistKey: String? = nil
    @ObservationIgnored private var restored = false

    private func syncVisibility() {
        let visible = activeTab?.id
        for t in tabs { t.isVisible = t.id == visible }
    }

    /// Saves open tabs, their order, titles, wallpapers and window layouts.
    func persist() {
        guard let key = persistKey else { return }
        let saved = SavedTabs(tabs: tabs.map(\.snapshot), active: activeTabId)
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: key) }
    }

    private struct SavedTabs: Codable { let tabs: [SavedDesktopTab]; let active: String? }

    private func loadSaved() -> SavedTabs? {
        guard let key = persistKey, let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SavedTabs.self, from: data)
    }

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
        persist()
        return tab
    }

    /// Ensures the tab bar has tabs for live sessions on initial connect without
    /// resurrecting tabs the user explicitly closed.
    func bootstrapIfNeeded(from agents: [Agent]) {
        if tabs.isEmpty && !restored, let saved = loadSaved() {
            restored = true
            for s in saved.tabs {
                guard let a = agents.first(where: { $0.id == s.sessionId }), !a.isArchived else { continue }
                let tab = openOrSelectTab(for: a, wallpaper: s.wallpaper)
                tab.restore(from: s)
            }
            if !tabs.isEmpty {
                activeTabId = tabs.contains(where: { $0.id == saved.active }) ? saved.active : tabs.first?.id
                persist()
                return
            }
        }
        restored = true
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
            persist()
        }
    }

    func renameTab(_ id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tab = tabs.first(where: { $0.id == id }) {
            tab.customTitle = trimmed.isEmpty ? nil : trimmed
        }
        persist()
    }

    func moveTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard tabs.indices.contains(sourceIndex),
              destinationIndex >= 0, destinationIndex <= tabs.count,
              sourceIndex != destinationIndex else { return }
        let item = tabs.remove(at: sourceIndex)
        let target = destinationIndex > sourceIndex ? destinationIndex - 1 : destinationIndex
        tabs.insert(item, at: min(max(0, target), tabs.count))
        persist()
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
        persist()
    }

    /// Clears the in-memory tabs (machine switch / sign-out); saved layouts stay.
    func reset() {
        tabs = []
        activeTabId = nil
        restored = false
    }

    func ingestEvent(_ ev: TimelineEvent, projects: [Project], agents: [Agent]) {
        if let sid = ev.session, let tab = tabs.first(where: { $0.sessionId == sid }) {
            let name = agents.first(where: { $0.id == sid })?.agentName
            tab.ingest(ev, projects: projects, agentName: name)
            return
        }

    }

    func ingestCommandDelta(sessionId: String, delta: String) {
        if let tab = tabs.first(where: { $0.sessionId == sessionId }) {
            tab.engine.ingestCommandDelta(sessionId: sessionId, delta: delta)
        }
    }
}
