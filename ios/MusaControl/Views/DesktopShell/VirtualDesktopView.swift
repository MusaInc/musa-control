import SwiftUI

/// One independent virtual desktop for a single agent tab: wallpaper, a
/// slim menu bar that says what the agent is doing, real windows (drag,
/// resize, snap, tile, pin, overview), the dock and the agent's pointer.
struct VirtualDesktopView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    let tab: AgentDesktopTab

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var worktreeError: String?
    @State private var creatingWorktree = false
    @State private var showsDesktopMenu = false
    @State private var canvasSize: CGSize = CGSize(width: 1100, height: 740)

    private var agent: Agent? { app.agent(tab.sessionId) }

    var body: some View {
        VStack(spacing: 0) {
            desktopMenuBar
            if let repo = agent?.repo, app.agents.contains(where: { $0.id != tab.sessionId && $0.isLive && $0.repo?.path == repo.path }) {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.yellow)
                    Text("Another session is working in \(repo.name)").foregroundStyle(Theme.textDim)
                    Spacer()
                    Button("Open an isolated worktree") { Task { await openWorktree(repo.path) } }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                        .disabled(creatingWorktree)
                }
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 5)
                .background(Theme.yellow.opacity(0.08))
            }
            desktopCanvas
                .simultaneousGesture(TapGesture().onEnded { if !tab.showOverview { tab.takeManualControl() } })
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

    // MARK: - Menu Bar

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

            if !Device.isPhone, let placeText {
                HStack(spacing: 4) {
                    Image(systemName: agent?.repo != nil ? "arrow.triangle.branch" : "folder")
                        .font(.system(size: 10, weight: .semibold))
                    Text(placeText)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 200, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("desktop.place")
            }

            if tab.fullscreenApp != nil {
                Button {
                    withAnimation(Motion.snap) { tab.fullscreenApp = nil }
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

            HStack(spacing: 4) {
                FollowControl(tab: tab)
                if !Device.isPhone, tab.controlMode == .manual && !tab.engine.isReplaying { historyStepper }
                menuBarButton("clock.arrow.circlepath", "Activity timeline", active: tab.showTimeline, id: "desktop.timeline") {
                    withAnimation(Motion.panel) { tab.showTimeline.toggle() }
                }
                menuBarButton("rectangle.3.group", "Show all windows", active: tab.showOverview, id: "desktop.overview") {
                    withAnimation(Motion.overview) { tab.showOverview.toggle() }
                }
                menuBarButton("bubble.left.and.bubble.right.fill", "Agent Chat", active: tab.focusedApp == .chat, id: "desktop.chat") {
                    withAnimation(Motion.window) { tab.focusWindow(.chat, userInitiated: true) }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
    }

    private func menuBarButton(_ icon: String, _ label: String, active: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Theme.accent : Theme.textDim)
                .frame(width: 34, height: 32)
                .background(active ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var appMenu: some View {
        Button {
            showsDesktopMenu.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "macwindow")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.accent)
                if !Device.isPhone {
                    Text("Desktop").font(.system(size: 12, weight: .semibold))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Desktop options")
        .accessibilityIdentifier("desktop.appmenu")
        .popover(isPresented: $showsDesktopMenu, arrowEdge: .top) {
            @Bindable var tab = tab
            @Bindable var engine = tab.engine
            VStack(alignment: .leading, spacing: 10) {
                desktopMenuRow("Arrange Windows", icon: "rectangle.3.group") {
                    withAnimation(Motion.snap) { tab.arrangeWindows() }
                }
                desktopMenuRow("Show All Windows", icon: "square.grid.2x2") {
                    withAnimation(Motion.overview) { tab.showOverview = true }
                }
                Divider()
                Toggle("Arrange for Agent Activity", isOn: $tab.autoArrange)
                    .font(.system(size: 13, weight: .medium))
                    .tint(Theme.accent)
                Text("Playback speed").font(Theme.caption).foregroundStyle(Theme.textDim)
                Picker("Playback Speed", selection: $engine.speed) {
                    ForEach(PlaybackSpeed.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Wallpaper", selection: $tab.wallpaper) {
                    ForEach(DesktopWallpaper.allCases) { Text($0.title).tag($0) }
                }
                .font(.system(size: 13, weight: .medium))
            }
            .padding(16)
            .frame(width: 282)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func desktopMenuRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            showsDesktopMenu = false
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One indicator: an approval request, else what the agent is doing now
    /// (only while it really works), else what it did last.
    @ViewBuilder private var activityIndicator: some View {
        if let approval = agent?.approval {
            Button {
                withAnimation(Motion.window) { tab.focusWindow(.chat, userInitiated: true) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 10.5))
                    Text("Needs approval · \(approval.question)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 11).padding(.vertical, 4)
                .background(Theme.yellow, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("desktop.approval")
        } else if let act = tab.engine.currentAction {
            let working = agent?.displayStatus == "working"
            let replaying = tab.engine.isReplaying || (tab.controlMode == .manual && !tab.engine.isAtLatest)
            let scene = replaying ? ActivityDirector.scene(for: [act]) : tab.scene
            HStack(spacing: 7) {
                Image(systemName: scene.icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(scene.color)
                    .frame(width: 20, height: 20)
                    .background(scene.color.opacity(0.14), in: Circle())
                    .symbolEffect(.pulse, isActive: working && !replaying && !reduceMotion && !DesktopDebug.noSymbolFX)
                if replaying {
                    MiniBadge(text: "Replay", color: Theme.textDim)
                } else if working {
                    MiniBadge(text: scene == .idle ? "Now" : scene.label, color: scene.color)
                }
                Text(working || replaying ? act.title : "Last: \(act.title)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(working ? Theme.text : Theme.textFaint)
                    .lineLimit(1).truncationMode(.middle)
                if act.origin == .reconstructed && working && !replaying {
                    Text("reconstructed")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                        .help("Shown from the agent's recorded edit or command, not a live stream")
                }
            }
            .frame(maxWidth: 460)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("desktop.activity")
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
                .monospacedDigit()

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
        .background(Theme.raised.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - Desktop Canvas (Wallpaper + Windows + Dock + Pointer)

    /// Height kept clear for the dock below the windows.
    static let dockReserve: CGFloat = 78

    private var desktopCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            let area = CGSize(width: size.width, height: max(size.height - Self.dockReserve, 200))
            let windowsShown = tab.openWindowsSorted
            let overview: [DesktopAppKind: CGRect] = tab.showOverview
                ? Dictionary(uniqueKeysWithValues: zip(windowsShown.map(\.id),
                    WindowLayout.overview(windowsShown.map(\.normalizedRect), canvas: area)))
                : [:]
            ZStack(alignment: .topLeading) {
                DesktopWallpaperView(wallpaper: tab.wallpaper)
                    .ignoresSafeArea(edges: .bottom)
                    .blur(radius: tab.showOverview && !reduceMotion ? 18 : 0)
                    .overlay { if tab.showOverview { Theme.scrim.opacity(0.5) } }
                    .contentShape(Rectangle())
                    .onTapGesture { if tab.showOverview { withAnimation(Motion.overview) { tab.showOverview = false } } }

                if let fsApp = tab.fullscreenApp {
                    DesktopAppContentView(kind: fsApp, tab: tab)
                        .frame(width: size.width, height: size.height)
                        .background(Theme.bg)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else if Device.isPhone || size.width < 700 {
                    // Split View / Slide Over: too narrow for overlapping windows, so the
                    // focused app fills the space above the dock (the dock still switches).
                    VStack(spacing: 0) {
                        Group {
                            if tab.showOverview {
                                compactOverview
                            } else {
                                let kind = tab.focusedApp ?? .chat
                                DesktopAppContentView(kind: kind, tab: tab).id(kind)
                            }
                        }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.bg)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: Theme.shadow, radius: 10, y: 4)
                            .padding(.horizontal, 6)
                            .padding(.top, 6)
                            .transition(.opacity)
                        DesktopDockView(tab: tab, canvasSize: size, compact: true)
                            .padding(.vertical, 6)
                    }
                } else {
                    if let preview = tab.snapPreview {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.accent.opacity(0.12))
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.accent.opacity(0.55), lineWidth: 1.5))
                            .frame(width: preview.width * area.width, height: preview.height * area.height)
                            .offset(x: preview.minX * area.width, y: preview.minY * area.height)
                            .allowsHitTesting(false)
                            .zIndex(8_000)
                            .transition(.opacity)
                    }

                    ForEach(windowsShown) { win in
                        DesktopWindowChrome(
                            window: win,
                            tab: tab,
                            area: area,
                            isFocused: tab.focusedApp == win.id,
                            overviewRect: overview[win.id]
                        ) {
                            DesktopAppContentView(kind: win.id, tab: tab)
                        }
                        .zIndex(tab.layer(of: win))
                        .transition(dockTransition(for: win, area: area))
                    }

                    if tab.showOverview {
                        overviewLabels(windowsShown, overview, area: area)
                            .zIndex(200_000)
                        VStack {
                            Button {
                                withAnimation(Motion.overview) { tab.showOverview = false }
                            } label: {
                                Text(windowsShown.isEmpty ? "No open windows · Done" : "Done")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                    .background(.black.opacity(0.45), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.escape, modifiers: [])
                            .accessibilityIdentifier("overview.done")
                            .padding(.top, 10)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .zIndex(200_001)
                    }

                    VStack {
                        Spacer()
                        HStack(alignment: .bottom, spacing: 14) {
                            DesktopDockView(tab: tab, canvasSize: size)
                            Spacer(minLength: 0)
                            FollowActivityStrip(tab: tab, capacity: size.width >= 1060 ? 3 : 1)
                                .frame(maxWidth: size.width >= 1060 ? 510 : 230)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                    }
                    .zIndex(300_000)
                }

                if tab.showTimeline {
                    HStack {
                        Spacer()
                        ActivityTimelinePanel(tab: tab)
                            .frame(width: size.width < 700 ? max(1, size.width - 16) : min(360, size.width * 0.42))
                            .padding(.top, 8).padding(.trailing, 8).padding(.bottom, Self.dockReserve)
                    }
                    .zIndex(400_000)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                // The agent's pointer (never blocks real touches).
            if !Device.isPhone && size.width >= 700 && tab.controlMode == .agent && tab.mouse.isVisible && !tab.showOverview && !DesktopDebug.noPointer {
                    VirtualMouseOverlay(mouse: tab.mouse, canvasSize: area)
                        .zIndex(500_000)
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

    private var compactOverview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Open windows").font(.headline)
                Spacer()
                Button("Done") { tab.showOverview = false }
                    .keyboardShortcut(.escape, modifiers: [])
                    .accessibilityIdentifier("overview.done")
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) {
                    ForEach(tab.openWindowsSorted) { window in
                        Button {
                            tab.showOverview = false
                            tab.focusWindow(window.id, userInitiated: true)
                        } label: {
                            HStack(spacing: 8) {
                                AppGlyph(kind: window.id, size: 23)
                                Text(window.id.title).font(Theme.caption)
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .frame(minHeight: 54)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("overview.\(window.id.rawValue)")
                    }
                }
            }
        }
        .padding(16)
    }

    /// Windows open from, and minimize into, their dock icon.
    private func dockTransition(for win: DesktopWindowState, area: CGSize) -> AnyTransition {
        guard !reduceMotion, !DesktopDebug.noDockTransition, let dock = tab.dockIconCenters[win.id], win.normalizedRect.width > 0, win.normalizedRect.height > 0 else {
            return .opacity
        }
        let r = win.normalizedRect
        let anchor = UnitPoint(x: (dock.x - r.minX) / r.width, y: (dock.y - r.minY) / r.height)
        return .asymmetric(
            insertion: .scale(scale: 0.18, anchor: anchor).combined(with: .opacity),
            removal: .scale(scale: 0.06, anchor: anchor).combined(with: .opacity)
        )
    }

    /// Mission Control: the app name under each scaled window.
    private func overviewLabels(_ wins: [DesktopWindowState], _ frames: [DesktopAppKind: CGRect], area: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(wins) { win in
                if let f = frames[win.id] {
                    HStack(spacing: 6) {
                        AppGlyph(kind: win.id, size: 18)
                        Text(win.id.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        if win.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8)) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.42), in: Capsule())
                    .fixedSize()
                    .position(x: f.midX * area.width, y: f.maxY * area.height + 18)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .transition(.opacity)
    }

    private func seedTabHistoryIfNeeded() async {
        guard tab.engine.history.isEmpty else { return }
        if let timeline = try? await app.client.get("/api/agents/\(tab.sessionId.pathSegment)/timeline", ["limit": "120"], as: [TimelineEvent].self) {
            // Presenting the latest action opens its app through the engine's onPresent hook.
            tab.engine.seedSession(tab.sessionId, events: timeline, projects: app.projects, agentName: agent?.agentName)
        }
    }
}

/// A small coloured label (Live, Replay, scene).
struct MiniBadge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// An app's icon: a continuous squircle in the app's colours.
struct AppGlyph: View {
    let kind: DesktopAppKind
    var size: CGFloat = 40
    var body: some View {
        let (a, b) = kind.accentColors
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [a, b], startPoint: .top, endPoint: .bottom))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: max(0.5, size / 60))
            }
            .overlay {
                Image(systemName: kind.icon)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: size / 40, y: size / 80)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Window Chrome

private struct DesktopWindowChrome<Content: View>: View {
    let window: DesktopWindowState
    let tab: AgentDesktopTab
    /// The window area above the dock, in points.
    let area: CGSize
    let isFocused: Bool
    /// Where Mission Control draws this window (normalized), when it is showing.
    var overviewRect: CGRect? = nil
    @ViewBuilder let content: () -> Content

    typealias Edges = WindowEdges

    /// Live drag/resize deltas in points. The window's model rect is written
    /// once when the gesture ends, so dragging re-renders only this window and
    /// stays at display rate instead of invalidating the whole desktop per frame.
    @GestureState private var dragDelta: CGSize = .zero
    @GestureState private var resize: (edges: Edges, delta: CGSize)? = nil
    @State private var lastZone: WindowLayout.SnapZone? = nil
    @State private var hovering = false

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

    /// The agent is working in this window right now.
    private var agentHere: Bool {
        tab.controlMode == .agent && tab.engine.currentAction.map { DesktopAppKind(rawValue: ActivityDirector.app(for: $0).rawValue) == window.id } == true
    }

    private var dragging: Bool { dragDelta != .zero || resize != nil }

    var body: some View {
        let rect = frameRect
        let radius: CGFloat = window.isMaximized ? 10 : 13
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accent = tab.engine.currentAction?.surface.activityColor ?? Theme.lineStrong
        VStack(spacing: 0) {
            titleBar
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay {
                    // Click-to-focus like macOS: only a background window catches the
                    // first tap. The focused window's content gets every touch directly
                    // (terminal, web pages and editors keep their own gestures).
                    if !isFocused && overviewRect == nil {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(Motion.quick) { tab.focusWindow(window.id, userInitiated: false) }
                            }
                    }
                }
                .allowsHitTesting(overviewRect == nil)
        }
        .frame(width: rect.width, height: rect.height)
        .background(Theme.bg)
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(agentHere && isFocused ? accent.opacity(0.7) : (isFocused ? Theme.lineStrong : Theme.line),
                              lineWidth: agentHere && isFocused ? 1.5 : 0.75)
                .allowsHitTesting(false)
        }
        // Two shadows: a tight contact shadow and a soft ambient one, deeper
        // for the focused and the dragged window.
        .shadow(color: Theme.shadow.opacity(isFocused ? 0.55 : 0.35), radius: 1.5, y: 1)
        .shadow(color: Theme.shadow.opacity(dragging ? 1 : (isFocused ? 0.85 : 0.4)),
                radius: dragging ? 34 : (isFocused ? 24 : 10), y: dragging ? 18 : (isFocused ? 12 : 5))
        .overlay { if overviewRect == nil { resizeHandles(size: rect.size) } }
        .overlay {
            if overviewRect != nil {
                shape.fill(Color.white.opacity(0.001))
                    .overlay { if hovering { shape.strokeBorder(Theme.accent, lineWidth: 3) } }
                    .onHover { hovering = $0 }
                    .onTapGesture {
                        withAnimation(Motion.overview) {
                            tab.showOverview = false
                            tab.focusWindow(window.id, userInitiated: true)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Show \(window.id.title)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("overview.\(window.id.rawValue)")
            }
        }
        .scaleEffect(overviewScale(rect), anchor: .center)
        .position(overviewCenter ?? CGPoint(x: rect.midX, y: rect.midY))
    }

    private func overviewScale(_ rect: CGRect) -> CGFloat {
        guard let o = overviewRect, rect.width > 0 else { return 1 }
        return o.width * area.width / rect.width
    }

    private var overviewCenter: CGPoint? {
        overviewRect.map { CGPoint(x: $0.midX * area.width, y: $0.midY * area.height) }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                windowButton(color: Color(red: 1.0, green: 0.37, blue: 0.34), icon: "xmark", label: "Close") {
                    withAnimation(Motion.window) { tab.closeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 1.0, green: 0.74, blue: 0.18), icon: "minus", label: "Minimize") {
                    withAnimation(Motion.window) { tab.minimizeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 0.16, green: 0.79, blue: 0.26), icon: window.isMaximized ? "arrow.down.right.and.arrow.up.left" : "plus", label: window.isMaximized ? "Restore" : "Maximize") {
                    withAnimation(Motion.snap) { tab.toggleMaximize(window.id, userInitiated: false) }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                AppGlyph(kind: window.id, size: 15)
                    .opacity(isFocused ? 1 : 0.6)
                Text(window.id.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isFocused ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .accessibilityIdentifier("window.\(window.id.rawValue).title")
                if agentHere {
                    Circle().fill(tab.engine.currentAction?.surface.activityColor ?? Theme.green)
                        .frame(width: 6, height: 6)
                        .help("The agent is working here")
                        .accessibilityLabel("Agent working here")
                }
            }
            .layoutPriority(-1)

            Spacer(minLength: 4)

            Button {
                withAnimation(Motion.quick) { tab.togglePin(window.id) }
            } label: {
                Image(systemName: window.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(window.pinned ? Theme.accent : Theme.textFaint)
                    .rotationEffect(.degrees(window.pinned ? 0 : 35))
                    .frame(width: 26, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.pinned ? "Unpin: the agent may cover this window" : "Pin: keep this window visible while following")
            .accessibilityLabel(window.pinned ? "Unpin \(window.id.title)" : "Pin \(window.id.title)")
            .accessibilityIdentifier("window.\(window.id.rawValue).pin")

            layoutMenu
        }
        .padding(.leading, 6)
        .padding(.trailing, 2)
        .frame(height: 34)
        .background(isFocused ? Theme.surface : Theme.raised)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("desktopCanvas"))
                .updating($dragDelta) { value, state, _ in state = value.translation }
                .onChanged { value in
                    if !tab.isManipulatingWindow { tab.isManipulatingWindow = true }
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
                    tab.isManipulatingWindow = false
                    let zone = WindowLayout.snapZone(pointer: pointer(value.location), metrics)
                    lastZone = nil
                    if let zone {
                        withAnimation(Motion.snap) { tab.snap(window.id, to: zone) }
                    } else {
                        tab.snapPreview = nil
                        commit(move: value.translation)
                    }
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(Motion.snap) {
                tab.toggleMaximize(window.id, userInitiated: false)
            }
        }
        .allowsHitTesting(overviewRect == nil)
    }

    private var layoutMenu: some View {
        Menu {
            Button { withAnimation(Motion.snap) { tab.toggleFullscreen(window.id, userInitiated: false) } } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Divider()
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .left) } } label: { Label("Left Half", systemImage: "rectangle.lefthalf.filled") }
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .right) } } label: { Label("Right Half", systemImage: "rectangle.righthalf.filled") }
            Divider()
            Button { withAnimation(Motion.snap) { tab.snapThird(window.id, to: .left) } } label: { Label("Left Third", systemImage: "rectangle.leadingthird.inset.filled") }
            Button { withAnimation(Motion.snap) { tab.snapThird(window.id, to: .center) } } label: { Label("Center Third", systemImage: "rectangle.center.inset.filled") }
            Button { withAnimation(Motion.snap) { tab.snapThird(window.id, to: .right) } } label: { Label("Right Third", systemImage: "rectangle.trailingthird.inset.filled") }
            Button { withAnimation(Motion.snap) { tab.snapThird(window.id, to: .leftTwo) } } label: { Label("Left Two Thirds", systemImage: "rectangle.split.3x1") }
            Button { withAnimation(Motion.snap) { tab.snapThird(window.id, to: .rightTwo) } } label: { Label("Right Two Thirds", systemImage: "rectangle.split.3x1") }
            Divider()
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .topLeft) } } label: { Label("Top Left", systemImage: "rectangle.inset.topleft.filled") }
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .topRight) } } label: { Label("Top Right", systemImage: "rectangle.inset.topright.filled") }
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .bottomLeft) } } label: { Label("Bottom Left", systemImage: "rectangle.inset.bottomleft.filled") }
            Button { withAnimation(Motion.snap) { tab.snap(window.id, to: .bottomRight) } } label: { Label("Bottom Right", systemImage: "rectangle.inset.bottomright.filled") }
            Divider()
            Button { withAnimation(Motion.snap) { tab.arrangeWindows() } } label: { Label("Arrange All Windows", systemImage: "rectangle.3.group") }
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textFaint)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Window layout")
        .accessibilityIdentifier("window.\(window.id.rawValue).layout")
    }

    /// A point in the desktop canvas, normalized to the window area.
    private func pointer(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x / max(area.width, 1), y: p.y / max(area.height, 1))
    }

    /// Ends a move where the finger left it (the gesture offset and the model
    /// change land in the same frame, so nothing jumps), then the magnet and
    /// on-screen clamp apply.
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
                .fill(isFocused ? color : Theme.textFaint.opacity(0.3))
                .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                .frame(width: 12, height: 12)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .opacity(isFocused ? 0.8 : 0)
                }
                .frame(width: 22, height: 30)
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
            grip([.leading]).frame(width: 12, height: max(size.height - 64, 0)).position(x: 3, y: size.height / 2 + 16)
            grip([.trailing]).frame(width: 12, height: max(size.height - 64, 0)).position(x: size.width - 3, y: size.height / 2 + 16)
            grip([.bottom]).frame(width: max(size.width - 64, 0), height: 12).position(x: size.width / 2, y: size.height - 3)
            grip([.bottom, .leading]).frame(width: 28, height: 28).position(x: 9, y: size.height - 9)
            grip([.bottom, .trailing])
                .overlay {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.textFaint.opacity(0.5))
                        .allowsHitTesting(false)
                }
                .frame(width: 28, height: 28).position(x: size.width - 9, y: size.height - 9)
                .accessibilityIdentifier("window.\(window.id.rawValue).resize")
        }
    }

    private func grip(_ edges: Edges) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("desktopCanvas"))
                    .updating($resize) { value, state, _ in state = (edges, value.translation) }
                    .onChanged { _ in
                        if !tab.isManipulatingWindow { tab.isManipulatingWindow = true }
                        if !isFocused { tab.focusWindow(window.id, userInitiated: false) }
                    }
                    .onEnded { value in
                        tab.isManipulatingWindow = false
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

// MARK: - Dock

private struct DesktopDockView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: AgentDesktopTab
    let canvasSize: CGSize
    var compact: Bool = false

    /// Pointer x inside the dock while hovering (trackpad / mouse), for magnification.
    @State private var hoverX: CGFloat? = nil

    private var agent: Agent? { app.agent(tab.sessionId) }
    private var iconSize: CGFloat { compact ? 34 : 42 }
    private var spacing: CGFloat { compact ? 6 : 10 }
    private var pad: CGFloat { compact ? 8 : 12 }

    var body: some View {
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(Array(DesktopAppKind.allCases.enumerated()), id: \.element) { index, kind in
                dockIcon(kind, index: index)
            }
        }
        .padding(.horizontal, pad)
        .padding(.top, 8)
        .padding(.bottom, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
        .shadow(color: Theme.shadow.opacity(0.6), radius: 16, y: 6)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let p): withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.8)) { hoverX = p.x }
            case .ended: withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { hoverX = nil }
            }
        }
    }

    /// Mouse and trackpad users get the familiar magnification; touch doesn't hover.
    private func magnification(index: Int) -> CGFloat {
        guard let hoverX, !compact, !reduceMotion else { return 1 }
        let center = pad + CGFloat(index) * (iconSize + spacing) + iconSize / 2
        let d = abs(hoverX - center)
        return 1 + 0.32 * max(0, 1 - d / (iconSize * 2.1))
    }

    private func dockIcon(_ kind: DesktopAppKind, index: Int) -> some View {
        let isOpen = tab.windows[kind]?.isOpen == true
        let isFocused = tab.focusedApp == kind && tab.windows[kind]?.isMinimized == false
        let agentHere = tab.controlMode == .agent && tab.engine.currentAction.map { DesktopAppKind(rawValue: ActivityDirector.app(for: $0).rawValue) == kind } == true
        let badgeCount: Int = {
            switch kind {
            case .chat: return agent?.approval != nil ? 1 : 0
            case .terminal: return tab.engine.terminalEntries.filter(\.isRunning).count
            case .photos: return tab.engine.sessionImages.count
            default: return 0
            }
        }()
        let scale = magnification(index: index)

        return Button {
            withAnimation(Motion.window) {
                tab.openApp(kind, userInitiated: true)
            }
        } label: {
            VStack(spacing: 4) {
                AppGlyph(kind: kind, size: iconSize)
                    .overlay(alignment: .topTrailing) {
                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(kind == .chat ? Theme.yellow : Color.red.opacity(0.9), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                                .offset(x: 6, y: -6)
                        }
                    }
                    .scaleEffect(scale, anchor: .bottom)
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

                // Running indicator; it glows while the agent works in that app.
                Circle()
                    .fill(isOpen ? (agentHere ? Theme.green : Theme.text.opacity(0.55)) : Color.clear)
                    .frame(width: 4, height: 4)
                    .shadow(color: agentHere ? Theme.green : .clear, radius: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DockPressStyle())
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
        let p = CGPoint(x: nx, y: ny)
        if tab.dockIconCenters[kind] != p { tab.dockIconCenters[kind] = p }
    }
}

/// Dock icons dip slightly under a finger, like a physical key.
private struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1, anchor: .bottom)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Agent Pointer

/// The agent's pointer: it travels along a gentle arc with natural
/// acceleration, changes shape for text, links and dragging, and clicks
/// with a ripple. Purely a viewing aid; it never touches the machine.
private struct VirtualMouseOverlay: View {
    let mouse: VirtualMouseState
    let canvasSize: CGSize

    @State private var progress: Double = 1
    @State private var rippleScale: CGFloat = 0.3
    @State private var rippleOpacity: Double = 0.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Theme.accent, lineWidth: 2.2)
                .frame(width: 34, height: 34)
                .scaleEffect(rippleScale)
                .opacity(rippleOpacity)
                .offset(x: -17, y: -17)

            pointerGlyph
                .scaleEffect(mouse.isClicking ? 0.84 : 1.0, anchor: .topLeading)
                .shadow(color: Color.black.opacity(0.38), radius: 4, x: 1, y: 2.5)
                .animation(.spring(response: 0.16, dampingFraction: 0.6), value: mouse.isClicking)

            if let tag = mouse.statusTag, !tag.isEmpty {
                Text(tag)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
                    .fixedSize()
                    .offset(x: 20, y: 22)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topLeading)))
            }
        }
        .frame(width: 19, height: 24, alignment: .topLeading)
        .modifier(CursorTravelEffect(progress: progress, path: mouse.path, fallback: mouse.position, size: canvasSize))
        .onAppear { startTravel() }
        .onChange(of: mouse.travel) { _, _ in startTravel() }
        .onChange(of: mouse.clickCount) { _, _ in
            rippleScale = 0.25
            rippleOpacity = 0.85
            withAnimation(.easeOut(duration: 0.38)) {
                rippleScale = 1.45
                rippleOpacity = 0.0
            }
        }
    }

    @ViewBuilder private var pointerGlyph: some View {
        switch mouse.style {
        case .arrow:
            CursorPointerShape()
                .fill(Color.black)
                .overlay { CursorPointerShape().stroke(Color.white, lineWidth: 1.6) }
                .frame(width: 19, height: 24)
        case .iBeam:
            IBeamShape()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .overlay { IBeamShape().stroke(Color.black, style: StrokeStyle(lineWidth: 1.8, lineCap: .round)) }
                .frame(width: 10, height: 22)
                .offset(x: -5, y: -3)
        case .pointingHand:
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 20))
                .foregroundStyle(.black, .white)
                .symbolRenderingMode(.palette)
                .background(Image(systemName: "hand.point.up.left").font(.system(size: 20)).foregroundStyle(.white))
                .offset(x: -6, y: -2)
        case .grab:
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 19))
                .foregroundStyle(.black)
                .background(Image(systemName: "hand.raised").font(.system(size: 19)).foregroundStyle(.white))
                .offset(x: -9, y: -8)
        }
    }

    /// Starts the latest travel from its beginning (the path already begins
    /// where the pointer is drawn), easing in and out like a hand.
    private func startTravel() {
        guard mouse.path != nil, mouse.travelDuration > 0 else { progress = 1; return }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { progress = 0 }
        let duration = mouse.travelDuration
        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.65, 0, 0.35, 1, duration: duration)) { progress = 1 }
        }
    }
}

/// Moves the pointer along its arc; `progress` is animated by SwiftUI, so the
/// motion is interpolated every frame at the display's refresh rate.
private struct CursorTravelEffect: ViewModifier, Animatable {
    var progress: Double
    let path: CursorPath?
    let fallback: CGPoint
    let size: CGSize

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = path?.point(at: CGFloat(progress)) ?? fallback
        return content.position(x: p.x * size.width + 9.5, y: p.y * size.height + 12)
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

/// A text caret: a vertical bar with short serifs.
private struct IBeamShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let mid = rect.midX
        p.move(to: CGPoint(x: mid, y: rect.minY + 2)); p.addLine(to: CGPoint(x: mid, y: rect.maxY - 2))
        p.move(to: CGPoint(x: rect.minX + 1, y: rect.minY + 1)); p.addQuadCurve(to: CGPoint(x: mid, y: rect.minY + 3), control: CGPoint(x: mid - 1, y: rect.minY + 1))
        p.move(to: CGPoint(x: rect.maxX - 1, y: rect.minY + 1)); p.addQuadCurve(to: CGPoint(x: mid, y: rect.minY + 3), control: CGPoint(x: mid + 1, y: rect.minY + 1))
        p.move(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1)); p.addQuadCurve(to: CGPoint(x: mid, y: rect.maxY - 3), control: CGPoint(x: mid - 1, y: rect.maxY - 1))
        p.move(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)); p.addQuadCurve(to: CGPoint(x: mid, y: rect.maxY - 3), control: CGPoint(x: mid + 1, y: rect.maxY - 1))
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
