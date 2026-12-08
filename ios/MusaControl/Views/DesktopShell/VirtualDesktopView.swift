import SwiftUI

/// One independent macOS-inspired Virtual Desktop for a single AI agent tab.
/// Hosts the wallpaper, translucent top menu bar, movable & resizable windows,
/// bottom application dock, fullscreen mode, and the animated virtual mouse.
struct VirtualDesktopView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    let tab: AgentDesktopTab

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var worktreeError: String?
    @State private var creatingWorktree = false
    @State private var canvasSize: CGSize = CGSize(width: 1100, height: 740)

    private var agent: Agent? { app.agent(tab.sessionId) }

    var body: some View {
        VStack(spacing: 0) {
            desktopMenuBar
            if let repo = agent?.repo, app.agents.contains(where: { $0.id != tab.sessionId && $0.isLive && $0.repo?.path == repo.path }) {
                HStack {
                    Label("Another session is using " + repo.name, systemImage: "square.stack")
                    Spacer()
                    Button("New tab in isolated worktree") { Task { await openWorktree(repo.path) } }
                        .disabled(creatingWorktree)
                }
                .font(Theme.caption).padding(.horizontal, 12).padding(.vertical, 4)
            }
            desktopCanvas
                .simultaneousGesture(TapGesture().onEnded { tab.takeManualControl() })
                .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in
                    tab.takeManualControl()
                })
        }
        .alert("Worktree", isPresented: Binding(get: { worktreeError != nil }, set: { if !$0 { worktreeError = nil } })) {
            Button("OK") { worktreeError = nil }
        } message: { Text(worktreeError ?? "") }
        .onChange(of: reduceMotion, initial: true) { _, value in tab.engine.reduceMotion = value }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .task(id: tab.sessionId) {
            await seedTabHistoryIfNeeded()
        }
        // Pointer and window choreography is driven by the engine (onPresent),
        // so background tabs keep following their agent too.
        .onChange(of: tab.persistSignature) { _, _ in
            app.desktopTabs.persist()
        }
    }

    private func openWorktree(_ checkout: String) async {
        struct Created: Decodable { let path: String }
        guard !creatingWorktree else { return }
        creatingWorktree = true
        defer { creatingWorktree = false }
        var created: String?
        do {
            let result = try await app.client.send("POST", "/api/agents/\(tab.sessionId.pathSegment)/worktrees",
                ["checkout": checkout], as: Created.self)
            created = result.path
            try await app.openNewAgentTab(agent: tab.agentType, model: tab.model, effort: nil, cwd: result.path)
        } catch { worktreeError = (created.map { "Worktree created at " + $0 + ". " } ?? "") + error.localizedDescription }
    }

    // MARK: - Compact Top Menu Bar

    /// Where the agent is working right now: its repository, else its folder.
    private var placeText: String? {
        guard let agent else { return nil }
        if let r = agent.repo { return r.name }
        guard let dir = agent.workdir ?? agent.cwd else { return nil }
        return PathText.tilde(dir, home: app.homePath)
    }

    private var desktopMenuBar: some View {
        HStack(spacing: 10) {
            appMenu

            if let placeText {
                Label(placeText, systemImage: agent?.repo != nil ? "arrow.triangle.branch" : "folder")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .leading)
                    .accessibilityIdentifier("desktop.place")
            }

            if tab.fullscreenApp != nil {
                Button {
                    withAnimation(.snappy(duration: 0.22)) { tab.fullscreenApp = nil }
                } label: {
                    Label("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 2.5)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)
            activityIndicator
                .layoutPriority(-1)
            Spacer(minLength: 8)

            HStack(spacing: 6) {
                controlToggle
                if tab.controlMode == .manual || tab.engine.queuedCount > 0 { historyStepper }
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        tab.focusWindow(.chat, userInitiated: true)
                    }
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(tab.focusedApp == .chat ? Theme.accent : Theme.textDim)
                        .frame(width: 30, height: 26)
                        .background(tab.focusedApp == .chat ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help("Agent Chat")
                .accessibilityLabel("Agent Chat")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 0.75) }
    }

    private var appMenu: some View {
        Menu {
            ForEach(DesktopAppKind.allCases) { kind in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { tab.openApp(kind, userInitiated: true) }
                } label: { Label(kind.title, systemImage: kind.icon) }
            }
            Divider()
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { tab.arrangeWindows() }
            } label: { Label("Arrange Windows", systemImage: "rectangle.3.group") }
            Menu("Playback Speed") {
                ForEach(PlaybackSpeed.allCases) { sp in
                    Button { tab.engine.speed = sp } label: {
                        if tab.engine.speed == sp { Label(sp.label, systemImage: "checkmark") } else { Text(sp.label) }
                    }
                }
            }
            Menu("Wallpaper") {
                ForEach(DesktopWallpaper.allCases) { w in
                    Button { tab.wallpaper = w } label: {
                        if tab.wallpaper == w { Label(w.title, systemImage: "checkmark") } else { Text(w.title) }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: (tab.fullscreenApp ?? tab.focusedApp ?? .chat).icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text((tab.fullscreenApp ?? tab.focusedApp ?? .chat).title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("desktop.appmenu")
    }

    /// One indicator: an approval request, else what the agent is doing now
    /// (only while it really works), else what it did last.
    @ViewBuilder private var activityIndicator: some View {
        if let approval = agent?.approval {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { tab.focusWindow(.chat, userInitiated: true) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 10.5))
                    Text("Needs approval: \(approval.question)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Theme.yellow, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("desktop.approval")
        } else if let act = tab.engine.currentAction {
            let working = agent?.displayStatus == "working"
            let replaying = tab.controlMode == .manual && !tab.engine.isAtLatest
            HStack(spacing: 6) {
                if replaying {
                    badge("Replay", Theme.textDim)
                } else if working {
                    badge(act.origin == .liveStream ? "Live" : "Now", Theme.green)
                }
                Text(working || replaying ? act.title : "Last: \(act.title)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(working ? Theme.textDim : Theme.textFaint)
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: 420)
            .accessibilityIdentifier("desktop.activity")
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    /// Agent Control (the desktop follows the agent) ⇄ Manual (it doesn't).
    @ViewBuilder private var controlToggle: some View {
        if tab.controlMode == .manual {
            Button {
                withAnimation(.snappy(duration: 0.22)) { tab.returnToAgentControl() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cursorarrow.motionlines").font(.system(size: 11, weight: .semibold))
                    Text(tab.engine.queuedCount > 0 ? "Follow Agent (\(tab.engine.queuedCount))" : "Follow Agent")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 10).padding(.vertical, 3.5)
                .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Let the desktop follow the agent again (⌃⌘L)")
            .accessibilityIdentifier("desktop.follow.agent")
        } else {
            Button {
                withAnimation(.snappy(duration: 0.2)) { tab.takeManualControl() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cursorarrow.rays").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.green)
                    Text("Following")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9).padding(.vertical, 3.5)
                .background(Theme.green.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("The desktop follows the agent. Tap to take manual control (⌃⌘P); the agent keeps working.")
            .accessibilityIdentifier("desktop.agent.control")
        }
    }

    private var historyStepper: some View {
        HStack(spacing: 1) {
            Button {
                tab.takeManualControl()
                tab.engine.stepBack()
                if let act = tab.engine.currentAction { tab.openApp(DesktopAppKind.forSurface(act.surface), userInitiated: false) }
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(!tab.engine.canStepBack)
            .foregroundStyle(tab.engine.canStepBack ? Theme.text : Theme.textFaint.opacity(0.35))
            .accessibilityLabel("Previous step")

            Text("\(max(1, tab.engine.historyIndex + 1))/\(max(1, tab.engine.history.count))")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.textDim)

            Button {
                tab.engine.stepForward()
                if let act = tab.engine.currentAction { tab.openApp(DesktopAppKind.forSurface(act.surface), userInitiated: false) }
            } label: {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(!tab.engine.canStepForward)
            .foregroundStyle(tab.engine.canStepForward ? Theme.text : Theme.textFaint.opacity(0.35))
            .accessibilityLabel("Next step")
        }
        .padding(.horizontal, 3)
        .background(Theme.raised.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Desktop Canvas (Wallpaper + Windows + Dock + Virtual Mouse)

    /// Height kept clear for the dock below the windows.
    static let dockReserve: CGFloat = 78

    private var desktopCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            let area = CGSize(width: size.width, height: max(size.height - Self.dockReserve, 200))
            ZStack(alignment: .topLeading) {
                // 1. Premium native wallpaper
                DesktopWallpaperView(wallpaper: tab.wallpaper)
                    .ignoresSafeArea(edges: .bottom)
                    .onTapGesture {
                        // Tapping bare wallpaper doesn't steal anything unexpectedly
                    }

                // 2. Fullscreen app, compact single-app layout, or multi-window workspace
                if let fsApp = tab.fullscreenApp {
                    DesktopAppContentView(kind: fsApp, tab: tab)
                        .frame(width: size.width, height: size.height)
                        .background(Theme.bg)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else if Device.isPhone || size.width < 700 {
                    // Split View / Slide Over: too narrow for overlapping windows, so the
                    // focused app fills the space above the dock (the dock still switches).
                    let kind = tab.focusedApp ?? .chat
                    VStack(spacing: 0) {
                        DesktopAppContentView(kind: kind, tab: tab)
                            .id(kind)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.bg)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 6)
                            .padding(.top, 6)
                            .transition(.opacity)
                        DesktopDockView(tab: tab, canvasSize: size, compact: true)
                            .padding(.vertical, 6)
                    }
                } else {
                    // Where a dragged window will snap.
                    if let preview = tab.snapPreview {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.accent.opacity(0.14))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.accent.opacity(0.5), lineWidth: 1.5))
                            .frame(width: preview.width * area.width, height: preview.height * area.height)
                            .offset(x: preview.minX * area.width, y: preview.minY * area.height)
                            .allowsHitTesting(false)
                            .zIndex(8_000)
                    }

                    ForEach(tab.openWindowsSorted) { win in
                        DesktopWindowChrome(
                            window: win,
                            tab: tab,
                            area: area,
                            isFocused: tab.focusedApp == win.id
                        ) {
                            DesktopAppContentView(kind: win.id, tab: tab)
                        }
                        .zIndex(win.zIndex)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94)),
                            removal: .opacity.combined(with: .scale(scale: 0.3, anchor: .bottom))
                        ))
                    }

                    // 3. Bottom translucent Application Dock
                    VStack {
                        Spacer()
                        HStack(spacing: 14) {
                            DesktopDockView(tab: tab, canvasSize: size)
                            Spacer(minLength: 0)
                            FollowActivityStrip(tab: tab, capacity: size.width >= 1060 ? 3 : 1)
                                .frame(maxWidth: size.width >= 1060 ? 510 : 230)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                    }
                    .zIndex(9_000)
                }

                // 4. Animated Virtual Mouse Pointer (never blocks real user touches)
                if tab.controlMode == .agent && tab.mouse.isVisible {
                    VirtualMouseOverlay(mouse: tab.mouse, canvasSize: area)
                        .zIndex(10_000)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .coordinateSpace(name: "desktopCanvas")
            .onAppear { canvasSize = size; if size.width >= 700 { tab.windowArea = area } }
            .onChange(of: size) { old, newSize in
                canvasSize = newSize
                // Only a width change (rotation, Split View) re-fits windows. The
                // on-screen keyboard changes only the height: re-fitting then
                // moves the focused field, which moves the keyboard avoidance
                // again — a layout loop that froze the app. Windows still
                // scale with the space left above the keyboard.
                if newSize.width >= 700, abs(old.width - newSize.width) > 1 || tab.windowArea.width < 1 {
                    tab.windowArea = CGSize(width: newSize.width, height: max(newSize.height - Self.dockReserve, 200))
                }
            }
        }
        .clipped()
    }

    private func seedTabHistoryIfNeeded() async {
        guard tab.engine.history.isEmpty else { return }
        if let timeline = try? await app.client.get("/api/agents/\(tab.sessionId.pathSegment)/timeline", ["limit": "120"], as: [TimelineEvent].self) {
            // Presenting the latest action opens its app through the engine's onPresent hook.
            tab.engine.seedSession(tab.sessionId, events: timeline, projects: app.projects, agentName: agent?.agentName)
        }
    }
}

// MARK: - Movable & Resizable Window Chrome

private struct DesktopWindowChrome<Content: View>: View {
    let window: DesktopWindowState
    let tab: AgentDesktopTab
    /// The window area above the dock, in points.
    let area: CGSize
    let isFocused: Bool
    @ViewBuilder let content: () -> Content

    typealias Edges = WindowEdges

    /// Live drag/resize deltas in points. The window's model rect is written
    /// once when the gesture ends, so dragging re-renders only this window and
    /// stays at display rate instead of invalidating the whole desktop per frame.
    @GestureState private var dragDelta: CGSize = .zero
    @GestureState private var resize: (edges: Edges, delta: CGSize)? = nil
    @State private var lastZone: WindowLayout.SnapZone? = nil

    /// The tab's stable desktop size (not the live one, which shrinks while
    /// the on-screen keyboard is up), so a clamp never fights the keyboard.
    private var metrics: WindowLayout.Metrics { tab.windowArea.width >= 1 ? tab.metrics : WindowLayout.Metrics(canvas: area) }

    /// The window's rect (normalized) with the gesture in progress applied.
    private var liveRect: CGRect {
        var r = window.normalizedRect
        let w = max(area.width, 1), h = max(area.height, 1)
        r.origin.x += dragDelta.width / w
        r.origin.y += dragDelta.height / h
        if let resize {
            let dx = resize.delta.width / w, dy = resize.delta.height / h
            if resize.edges.contains(.trailing) { r.size.width += dx }
            if resize.edges.contains(.leading) {
                let nw = max(r.width - dx, metrics.minSize.width)
                r.origin.x = r.maxX - nw; r.size.width = nw
            }
            if resize.edges.contains(.bottom) { r.size.height += dy }
        }
        return WindowLayout.clamp(r, metrics)
    }

    private var frameRect: CGRect {
        let r = liveRect
        return CGRect(x: r.minX * area.width, y: r.minY * area.height, width: r.width * area.width, height: r.height * area.height)
    }

    var body: some View {
        let rect = frameRect
        VStack(spacing: 0) {
            titleBar
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay {
                    // Click-to-focus like macOS: only a background window catches the
                    // first tap. The focused window's content gets every touch directly
                    // (terminal, web pages and editors keep their own gestures).
                    if !isFocused {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.18)) { tab.focusWindow(window.id, userInitiated: false) }
                            }
                    }
                }
        }
        .frame(width: rect.width, height: rect.height)
        .background(Theme.bg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isFocused && tab.controlMode == .agent
                        ? (tab.engine.currentAction?.surface.activityColor ?? Theme.lineStrong).opacity(0.72)
                        : (isFocused ? Theme.lineStrong : Theme.line), lineWidth: isFocused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(isFocused ? 0.26 : 0.10), radius: isFocused ? 22 : 8, y: isFocused ? 10 : 4)
        .overlay { resizeHandles(size: rect.size) }
        .position(x: rect.midX, y: rect.midY)
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            // macOS-style window controls (larger hit targets than they look).
            HStack(spacing: 2) {
                windowButton(color: Color(red: 1.0, green: 0.37, blue: 0.34), icon: "xmark", label: "Close") {
                    withAnimation(.snappy(duration: 0.2)) { tab.closeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 1.0, green: 0.74, blue: 0.18), icon: "minus", label: "Minimize") {
                    withAnimation(.snappy(duration: 0.24)) { tab.minimizeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 0.16, green: 0.79, blue: 0.26), icon: window.isMaximized ? "arrow.down.right.and.arrow.up.left" : "plus", label: window.isMaximized ? "Restore" : "Maximize") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.toggleMaximize(window.id, userInitiated: false) }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Image(systemName: window.id.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isFocused ? Theme.textDim : Theme.textFaint)
                Text(window.id.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isFocused ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .accessibilityIdentifier("window.\(window.id.rawValue).title")
            }
            .layoutPriority(-1)

            Spacer(minLength: 4)

            Menu {
                Button { withAnimation(.snappy(duration: 0.24)) { tab.toggleFullscreen(window.id, userInitiated: false) } } label: {
                    Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Divider()
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.snap(window.id, to: .left) } } label: { Label("Left Half", systemImage: "rectangle.lefthalf.filled") }
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.snap(window.id, to: .right) } } label: { Label("Right Half", systemImage: "rectangle.righthalf.filled") }
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.arrangeWindows() } } label: { Label("Arrange All Windows", systemImage: "rectangle.3.group") }
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Window layout")
        }
        .padding(.leading, 6)
        .padding(.trailing, 2)
        .frame(height: 32)
        .background(isFocused ? Theme.surface : Theme.raised)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.75) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("desktopCanvas"))
                .updating($dragDelta) { value, state, _ in state = value.translation }
                .onChanged { value in
                    if !isFocused { tab.focusWindow(window.id, userInitiated: false) }
                    let zone = WindowLayout.snapZone(pointer: pointer(value.location), metrics)
                    if zone != lastZone {
                        lastZone = zone
                        withAnimation(.easeOut(duration: 0.14)) {
                            tab.snapPreview = zone.map { WindowLayout.rect(for: $0, metrics) }
                        }
                    }
                }
                .onEnded { value in
                    let zone = WindowLayout.snapZone(pointer: pointer(value.location), metrics)
                    lastZone = nil
                    if let zone {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.snap(window.id, to: zone) }
                    } else {
                        tab.snapPreview = nil
                        commit(move: value.translation)
                    }
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                tab.toggleMaximize(window.id, userInitiated: false)
            }
        }
    }

    /// A point in the desktop canvas, normalized to the window area.
    private func pointer(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x / max(area.width, 1), y: p.y / max(area.height, 1))
    }

    private func commit(move: CGSize) {
        let w = max(area.width, 1), h = max(area.height, 1)
        var r = window.normalizedRect
        r.origin.x += move.width / w
        r.origin.y += move.height / h
        tab.updateWindowRect(window.id, to: r, userInitiated: true, magnet: true)
    }

    private func windowButton(color: Color, icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(isFocused ? color : Theme.textFaint.opacity(0.35))
                .frame(width: 12, height: 12)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .opacity(isFocused ? 0.8 : 0)
                }
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(label) \(window.id.title)"))
        .accessibilityIdentifier("window.\(window.id.rawValue).\(label.lowercased())")
    }

    /// Invisible resize grips on the left, right and bottom edges and both
    /// bottom corners (a visible grip in the bottom-right corner).
    private func resizeHandles(size: CGSize) -> some View {
        ZStack {
            grip([.leading]).frame(width: 10, height: max(size.height - 60, 0)).position(x: 3, y: size.height / 2 + 14)
            grip([.trailing]).frame(width: 10, height: max(size.height - 60, 0)).position(x: size.width - 3, y: size.height / 2 + 14)
            grip([.bottom]).frame(width: max(size.width - 60, 0), height: 10).position(x: size.width / 2, y: size.height - 3)
            grip([.bottom, .leading]).frame(width: 26, height: 26).position(x: 9, y: size.height - 9)
            grip([.bottom, .trailing])
                .overlay {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.textFaint.opacity(0.55))
                        .allowsHitTesting(false)
                }
                .frame(width: 26, height: 26).position(x: size.width - 9, y: size.height - 9)
                .accessibilityIdentifier("window.\(window.id.rawValue).resize")
        }
    }

    private func grip(_ edges: Edges) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("desktopCanvas"))
                    .updating($resize) { value, state, _ in state = (edges, value.translation) }
                    .onChanged { _ in if !isFocused { tab.focusWindow(window.id, userInitiated: false) } }
                    .onEnded { value in
                        let w = max(area.width, 1), h = max(area.height, 1)
                        var r = window.normalizedRect
                        let dx = value.translation.width / w, dy = value.translation.height / h
                        if edges.contains(.trailing) { r.size.width += dx }
                        if edges.contains(.leading) {
                            let nw = max(r.width - dx, metrics.minSize.width)
                            r.origin.x = r.maxX - nw; r.size.width = nw
                        }
                        if edges.contains(.bottom) { r.size.height += dy }
                        tab.updateWindowRect(window.id, to: r, userInitiated: true)
                    }
            )
    }
}

/// Which edges a resize gesture moves.
private struct WindowEdges: OptionSet, Hashable {
    let rawValue: Int
    static let leading = WindowEdges(rawValue: 1), trailing = WindowEdges(rawValue: 2), bottom = WindowEdges(rawValue: 4)
}


// MARK: - Translucent Application Dock

private struct DesktopDockView: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    let canvasSize: CGSize
    var compact: Bool = false

    private var agent: Agent? { app.agent(tab.sessionId) }

    var body: some View {
        HStack(spacing: compact ? 2 : 5) {
            ForEach(DesktopAppKind.allCases) { kind in
                dockIcon(kind)
            }
        }
        .padding(.horizontal, compact ? 4 : 8)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)
    }

    private func dockIcon(_ kind: DesktopAppKind) -> some View {
        let isOpen = tab.windows[kind]?.isOpen == true
        let isFocused = tab.focusedApp == kind && tab.windows[kind]?.isMinimized == false
        let badgeCount: Int = {
            switch kind {
            case .chat: return agent?.approval != nil ? 1 : 0
            case .terminal: return tab.engine.terminalEntries.filter(\.isRunning).count
            case .photos: return tab.engine.sessionImages.count
            default: return 0
            }
        }()

        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                tab.openApp(kind, userInitiated: true)
            }
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: kind.icon)
                        .font(.system(size: compact ? 16 : 18, weight: .medium))
                        .foregroundStyle(isFocused ? Theme.accent : Theme.textDim)
                        .frame(width: compact ? 36 : 42, height: compact ? 32 : 36)
                        .background(isFocused ? Theme.accent.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))

                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(kind == .chat ? Theme.yellow : Theme.accent, in: Capsule())
                            .offset(x: 6, y: -5)
                    }
                }
                .background {
                    GeometryReader { iconGeo in
                        Color.clear.onAppear {
                            recordDockCenter(kind: kind, frame: iconGeo.frame(in: .named("desktopCanvas")))
                        }
                        .onChange(of: canvasSize) { _, _ in
                            recordDockCenter(kind: kind, frame: iconGeo.frame(in: .named("desktopCanvas")))
                        }
                    }
                }

                // Open-app indicator dot
                Circle()
                    .fill(isOpen ? (isFocused ? Theme.accent : Theme.text.opacity(0.65)) : Color.clear)
                    .frame(width: 4.5, height: 4.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .help(kind.title)
        .accessibilityLabel(Text(kind.title))
        .accessibilityIdentifier("dock.\(kind.rawValue)")
    }

    private func recordDockCenter(kind: DesktopAppKind, frame: CGRect) {
        guard canvasSize.width > 10, canvasSize.height > 10 else { return }
        // Same units as windows and the pointer: fractions of the window area.
        let areaH = max(canvasSize.height - VirtualDesktopView.dockReserve, 200)
        let nx = min(max(frame.midX / canvasSize.width, 0.02), 0.98)
        let ny = frame.midY / areaH
        tab.dockIconCenters[kind] = CGPoint(x: nx, y: ny)
    }
}

// MARK: - Animated Virtual Mouse Pointer Overlay

private struct VirtualMouseOverlay: View {
    let mouse: VirtualMouseState
    let canvasSize: CGSize

    @State private var rippleScale: CGFloat = 0.3
    @State private var rippleOpacity: Double = 0.0

    var body: some View {
        let pt = CGPoint(
            x: mouse.position.x * canvasSize.width,
            y: mouse.position.y * canvasSize.height
        )

        ZStack(alignment: .topLeading) {
            // Subtle click ripple
            Circle()
                .stroke(Theme.accent, lineWidth: 2.2)
                .frame(width: 34, height: 34)
                .scaleEffect(rippleScale)
                .opacity(rippleOpacity)
                .offset(x: -17, y: -17)

            // Crisp pointer arrow
            CursorPointerShape()
                .fill(Color.black)
                .overlay {
                    CursorPointerShape()
                        .stroke(Color.white, lineWidth: 1.8)
                }
                .frame(width: 19, height: 24)
                .scaleEffect(mouse.isClicking ? 0.86 : 1.0)
                .shadow(color: Color.black.opacity(0.42), radius: 5, x: 1, y: 3)

            // Floating agent action pill
            if let tag = mouse.statusTag, !tag.isEmpty {
                Label(tag, systemImage: "cursorarrow.motionlines")
                    .fixedSize(horizontal: true, vertical: true)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.onAccent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.accent.opacity(0.92), in: Capsule())
                    .shadow(color: Color.black.opacity(0.25), radius: 6, y: 2)
                    .offset(x: 18, y: 18)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .frame(width: 19, height: 24, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: false)
        .position(x: pt.x + 9.5, y: pt.y + 12)
        .onChange(of: mouse.clickCount) { _, _ in
            rippleScale = 0.25
            rippleOpacity = 0.85
            withAnimation(.easeOut(duration: 0.38)) {
                rippleScale = 1.45
                rippleOpacity = 0.0
            }
        }
    }
}

private struct CursorPointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + 1, y: rect.minY + 1))
        p.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 4))
        p.addLine(to: CGPoint(x: rect.minX + 6.5, y: rect.maxY - 8.5))
        p.addLine(to: CGPoint(x: rect.minX + 10.5, y: rect.maxY - 1))
        p.addLine(to: CGPoint(x: rect.minX + 13.5, y: rect.maxY - 2.5))
        p.addLine(to: CGPoint(x: rect.minX + 9.5, y: rect.maxY - 10))
        p.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 10))
        p.closeSubpath()
        return p
    }
}

// MARK: - Curated Native Wallpapers (Light & Dark)

private struct DesktopWallpaperView: View {
    @Environment(\.colorScheme) private var colorScheme
    let wallpaper: DesktopWallpaper

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            LinearGradient(colors: baseColors(dark: dark), startPoint: .topLeading, endPoint: .bottomTrailing)

            RadialGradient(
                colors: [glowPrimary(dark: dark), Color.clear],
                center: UnitPoint(x: 0.22, y: 0.18),
                startRadius: 20,
                endRadius: 560
            )

            RadialGradient(
                colors: [glowSecondary(dark: dark), Color.clear],
                center: UnitPoint(x: 0.82, y: 0.78),
                startRadius: 30,
                endRadius: 620
            )

            // Layered dunes give the desktop depth without competing with windows.
            WallpaperDune(crest: 0.58, amplitude: 0.07, phase: 0.2)
                .fill(LinearGradient(colors: [duneColor(dark: dark, layer: 0).opacity(dark ? 0.55 : 0.45), duneColor(dark: dark, layer: 0).opacity(0.0)], startPoint: .top, endPoint: .bottom))
            WallpaperDune(crest: 0.70, amplitude: 0.05, phase: 1.4)
                .fill(LinearGradient(colors: [duneColor(dark: dark, layer: 1).opacity(dark ? 0.75 : 0.55), duneColor(dark: dark, layer: 1).opacity(dark ? 0.35 : 0.2)], startPoint: .top, endPoint: .bottom))
            WallpaperDune(crest: 0.82, amplitude: 0.04, phase: 2.6)
                .fill(LinearGradient(colors: [duneColor(dark: dark, layer: 2).opacity(dark ? 0.9 : 0.6), duneColor(dark: dark, layer: 2).opacity(dark ? 0.7 : 0.4)], startPoint: .top, endPoint: .bottom))
        }
        .drawingGroup()
    }

    private func duneColor(dark: Bool, layer: Int) -> Color {
        let k = Double(layer) * 0.04
        switch wallpaper {
        case .studioAurora:
            return dark ? Color(red: 0.10 + k, green: 0.14 + k, blue: 0.28 + k) : Color(red: 0.62 - k, green: 0.70 - k, blue: 0.90 - k)
        case .coastalGlass:
            return dark ? Color(red: 0.05 + k, green: 0.20 + k, blue: 0.26 + k) : Color(red: 0.52 - k, green: 0.78 - k, blue: 0.84 - k)
        case .emberStudio:
            return dark ? Color(red: 0.26 + k, green: 0.12 + k, blue: 0.10 + k) : Color(red: 0.94 - k, green: 0.72 - k, blue: 0.60 - k)
        case .monochromePro:
            return dark ? Color(white: 0.16 + k) : Color(white: 0.80 - k)
        }
    }

    private func baseColors(dark: Bool) -> [Color] {
        switch wallpaper {
        case .studioAurora:
            return dark
                ? [Color(red: 0.05, green: 0.07, blue: 0.13), Color(red: 0.08, green: 0.09, blue: 0.18), Color(red: 0.04, green: 0.06, blue: 0.10)]
                : [Color(red: 0.90, green: 0.93, blue: 0.98), Color(red: 0.85, green: 0.89, blue: 0.97), Color(red: 0.92, green: 0.95, blue: 0.99)]
        case .coastalGlass:
            return dark
                ? [Color(red: 0.04, green: 0.10, blue: 0.14), Color(red: 0.06, green: 0.15, blue: 0.20), Color(red: 0.03, green: 0.07, blue: 0.11)]
                : [Color(red: 0.88, green: 0.95, blue: 0.97), Color(red: 0.83, green: 0.92, blue: 0.95), Color(red: 0.91, green: 0.96, blue: 0.98)]
        case .emberStudio:
            return dark
                ? [Color(red: 0.10, green: 0.07, blue: 0.08), Color(red: 0.14, green: 0.09, blue: 0.10), Color(red: 0.06, green: 0.05, blue: 0.07)]
                : [Color(red: 0.96, green: 0.93, blue: 0.90), Color(red: 0.94, green: 0.89, blue: 0.86), Color(red: 0.97, green: 0.94, blue: 0.92)]
        case .monochromePro:
            return dark
                ? [Color(red: 0.08, green: 0.085, blue: 0.095), Color(red: 0.11, green: 0.115, blue: 0.13), Color(red: 0.06, green: 0.065, blue: 0.075)]
                : [Color(red: 0.92, green: 0.93, blue: 0.94), Color(red: 0.88, green: 0.89, blue: 0.91), Color(red: 0.94, green: 0.94, blue: 0.95)]
        }
    }

    private func glowPrimary(dark: Bool) -> Color {
        switch wallpaper {
        case .studioAurora:  return Color(red: 0.28, green: 0.44, blue: 0.96).opacity(dark ? 0.26 : 0.20)
        case .coastalGlass:  return Color(red: 0.14, green: 0.72, blue: 0.76).opacity(dark ? 0.24 : 0.20)
        case .emberStudio:   return Color(red: 0.92, green: 0.44, blue: 0.26).opacity(dark ? 0.22 : 0.18)
        case .monochromePro: return Color.white.opacity(dark ? 0.07 : 0.45)
        }
    }

    private func glowSecondary(dark: Bool) -> Color {
        switch wallpaper {
        case .studioAurora:  return Color(red: 0.18, green: 0.76, blue: 0.68).opacity(dark ? 0.18 : 0.16)
        case .coastalGlass:  return Color(red: 0.22, green: 0.48, blue: 0.92).opacity(dark ? 0.20 : 0.16)
        case .emberStudio:   return Color(red: 0.86, green: 0.62, blue: 0.22).opacity(dark ? 0.18 : 0.14)
        case .monochromePro: return Color.black.opacity(dark ? 0.22 : 0.06)
        }
    }
}

private struct WallpaperDune: Shape {
    let crest: CGFloat      // relative height of the dune's mean line (0 = top)
    let amplitude: CGFloat  // relative wave height
    let phase: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let steps = 48
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let y = crest + amplitude * (sin(t * .pi * 1.6 + phase) * 0.7 + sin(t * .pi * 3.4 + phase * 1.7) * 0.3)
            p.addLine(to: CGPoint(x: rect.minX + t * rect.width, y: rect.minY + y * rect.height))
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
