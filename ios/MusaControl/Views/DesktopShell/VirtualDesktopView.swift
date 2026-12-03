import SwiftUI

/// One independent macOS-inspired Virtual Desktop for a single AI agent tab.
/// Hosts the wallpaper, translucent top menu bar, movable & resizable windows,
/// bottom application dock, fullscreen mode, and the animated virtual mouse.
struct VirtualDesktopView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    let tab: AgentDesktopTab

    @State private var canvasSize: CGSize = CGSize(width: 1100, height: 740)

    private var agent: Agent? { app.agent(tab.sessionId) }
    private var project: Project? { app.project(tab.projectId ?? agent?.project) }

    var body: some View {
        VStack(spacing: 0) {
            desktopMenuBar
            desktopCanvas
        }
        .task(id: tab.sessionId) {
            await seedTabHistoryIfNeeded()
        }
        // Pointer and window choreography is driven by the engine (onPresent),
        // so background tabs keep following their agent too.
        .onChange(of: tab.persistSignature) { _, _ in
            app.desktopTabs.persist()
        }
    }

    // MARK: - Translucent Top Menu Bar

    private var desktopMenuBar: some View {
        HStack(spacing: 10) {
            // Active app name & wallpaper menu
            Menu {
                ForEach(DesktopAppKind.allCases) { kind in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            tab.openApp(kind, userInitiated: true)
                        }
                    } label: {
                        Label(kind.title, systemImage: kind.icon)
                    }
                }
                Divider()
                Menu("Wallpaper") {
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
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: (tab.fullscreenApp ?? tab.focusedApp ?? .code).icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text((tab.fullscreenApp ?? tab.focusedApp ?? .code).title)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Theme.text)
                }
            }
            .buttonStyle(.plain)

            if let project {
                Text("·")
                    .foregroundStyle(Theme.textFaint)
                Label(project.name, systemImage: project.icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
            }

            if tab.fullscreenApp != nil {
                Button {
                    withAnimation(.snappy(duration: 0.22)) { tab.fullscreenApp = nil }
                } label: {
                    Label("Exit Fullscreen", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            // Center: Approval alert or live activity ticker
            if let approval = agent?.approval {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        tab.openApp(.chat, userInitiated: true)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                        Text("Approval needed: \(approval.question)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Theme.yellow, in: Capsule())
                }
                .buttonStyle(.plain)
            } else if let act = tab.engine.currentAction {
                HStack(spacing: 6) {
                    Text(act.agentLabel)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Theme.accent, in: Capsule())
                    Text(act.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                    Text(act.origin.badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(act.origin == .liveStream ? Theme.green : Theme.textFaint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((act.origin == .liveStream ? Theme.green : Theme.textFaint).opacity(0.14), in: Capsule())
                }
                .frame(maxWidth: 380)
            }

            Spacer(minLength: 8)

            // Right: Agent Control vs Manual Control + Follow Agent + Speed + History + Chat shortcut
            HStack(spacing: 6) {
                if let agent {
                    AgentStatusBadge(agent: agent)
                }
                if tab.controlMode == .manual {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) { tab.returnToAgentControl() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "cursorarrow.motionlines")
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.engine.queuedCount > 0 ? "Follow Agent (\(tab.engine.queuedCount))" : "Follow Agent")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("desktop.follow.agent")
                } else {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { tab.takeManualControl() }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Theme.green).frame(width: 6.5, height: 6.5)
                            Text("Agent Control")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Image(systemName: "pause.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textDim)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Theme.green.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Pause automatic desktop control (agent keeps running)")
                    .accessibilityIdentifier("desktop.agent.control")
                }

                // History stepper
                if tab.engine.history.count > 1 {
                    HStack(spacing: 1) {
                        Button {
                            tab.takeManualControl()
                            tab.engine.stepBack()
                            if let act = tab.engine.currentAction {
                                tab.openApp(DesktopAppKind.forSurface(act.surface), userInitiated: false)
                            }
                        } label: {
                            Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(!tab.engine.canStepBack)
                        .foregroundStyle(tab.engine.canStepBack ? Theme.text : Theme.textFaint.opacity(0.35))

                        Text("\(max(1, tab.engine.historyIndex + 1))/\(tab.engine.history.count)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.textDim)

                        Button {
                            tab.engine.stepForward()
                            if let act = tab.engine.currentAction {
                                tab.openApp(DesktopAppKind.forSurface(act.surface), userInitiated: false)
                            }
                        } label: {
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(!tab.engine.canStepForward)
                        .foregroundStyle(tab.engine.canStepForward ? Theme.text : Theme.textFaint.opacity(0.35))
                    }
                    .padding(.horizontal, 4)
                    .background(Theme.raised.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                }

                // Speed selector
                Menu {
                    ForEach(PlaybackSpeed.allCases) { s in
                        Button {
                            tab.engine.speed = s
                        } label: {
                            HStack {
                                Text(s.label)
                                if tab.engine.speed == s { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Text(tab.engine.speed.label)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.raised.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                }

                // Persistent Agent Chat shortcut
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        tab.openApp(.chat, userInitiated: true)
                    }
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(tab.focusedApp == .chat ? Theme.accent : Theme.textDim)
                        .frame(width: 26, height: 24)
                        .background(tab.focusedApp == .chat ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Open Agent Chat")

                // Live clock
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text(ctx.date, format: .dateTime.hour().minute())
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textDim)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 0.75) }
    }

    // MARK: - Desktop Canvas (Wallpaper + Windows + Dock + Virtual Mouse)

    private var desktopCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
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
                } else if size.width < 700 {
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
                    ForEach(tab.openWindowsSorted) { win in
                        DesktopWindowChrome(
                            window: win,
                            tab: tab,
                            canvasSize: size,
                            isFocused: tab.focusedApp == win.id
                        ) {
                            DesktopAppContentView(kind: win.id, tab: tab)
                        }
                        .zIndex(win.zIndex)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }

                    // 3. Bottom translucent Application Dock
                    VStack {
                        Spacer()
                        DesktopDockView(tab: tab, canvasSize: size)
                            .padding(.bottom, 10)
                    }
                    .zIndex(9_000)
                }

                // 4. Animated Virtual Mouse Pointer (never blocks real user touches)
                if tab.controlMode == .agent && tab.mouse.isVisible {
                    VirtualMouseOverlay(mouse: tab.mouse, canvasSize: size)
                        .zIndex(10_000)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "desktopCanvas")
            .onAppear { canvasSize = size }
            .onChange(of: size) { _, newSize in canvasSize = newSize }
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
    let canvasSize: CGSize
    let isFocused: Bool
    @ViewBuilder let content: () -> Content

    /// Live drag/resize deltas in points. The window's model rect is written
    /// once when the gesture ends, so dragging re-renders only this window and
    /// stays at display rate instead of invalidating the whole desktop per frame.
    @GestureState private var dragDelta: CGSize = .zero
    @GestureState private var resizeDelta: CGSize = .zero

    private var usableHeight: CGFloat { max(canvasSize.height - 74, 240) }

    private var frameRect: CGRect {
        let usableH = usableHeight
        let base = CGRect(
            x: window.normalizedRect.origin.x * canvasSize.width,
            y: window.normalizedRect.origin.y * usableH,
            width: max(300, window.normalizedRect.width * canvasSize.width),
            height: max(220, window.normalizedRect.height * usableH)
        )
        return CGRect(
            x: base.minX + dragDelta.width,
            y: base.minY + dragDelta.height,
            width: max(300, base.width + resizeDelta.width),
            height: max(220, base.height + resizeDelta.height)
        )
    }

    private func commit(move: CGSize = .zero, resize: CGSize = .zero) {
        let w = max(canvasSize.width, 1), h = usableHeight
        let r = window.normalizedRect
        tab.updateWindowRect(window.id, to: CGRect(
            x: r.origin.x + move.width / w,
            y: r.origin.y + move.height / h,
            width: r.width + resize.width / w,
            height: r.height + resize.height / h
        ), userInitiated: true)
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
                                withAnimation(.snappy(duration: 0.18)) { tab.focusWindow(window.id, userInitiated: true) }
                            }
                    }
                }
        }
        .frame(width: rect.width, height: rect.height)
        .background(Theme.bg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isFocused ? Theme.accent.opacity(0.45) : Theme.lineStrong.opacity(0.7), lineWidth: isFocused ? 1.25 : 1)
        }
        .shadow(color: Color.black.opacity(isFocused ? 0.34 : 0.18), radius: isFocused ? 24 : 12, y: isFocused ? 12 : 6)
        .overlay(alignment: .bottomTrailing) {
            resizeHandle
        }
        .position(x: rect.midX, y: rect.midY)
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            // macOS-inspired window controls
            HStack(spacing: 7) {
                windowButton(color: Color(red: 1.0, green: 0.37, blue: 0.34), icon: "xmark") {
                    withAnimation(.snappy(duration: 0.2)) { tab.closeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 1.0, green: 0.74, blue: 0.18), icon: "minus") {
                    withAnimation(.snappy(duration: 0.2)) { tab.minimizeApp(window.id, userInitiated: true) }
                }
                windowButton(color: Color(red: 0.16, green: 0.79, blue: 0.26), icon: "plus") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) { tab.toggleMaximize(window.id, userInitiated: true) }
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                Image(systemName: window.id.icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isFocused ? Theme.accent : Theme.textFaint)
                Text(window.id.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isFocused ? Theme.text : Theme.textDim)
            }

            Spacer(minLength: 6)

            Button {
                withAnimation(.snappy(duration: 0.24)) { tab.toggleFullscreen(window.id, userInitiated: true) }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.textFaint)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Fullscreen \(window.id.title)")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.75) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($dragDelta) { value, state, _ in state = value.translation }
                .onChanged { _ in
                    if !isFocused { tab.focusWindow(window.id, userInitiated: true) }
                }
                .onEnded { value in commit(move: value.translation) }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                tab.toggleMaximize(window.id, userInitiated: true)
            }
        }
    }

    private func windowButton(color: Color, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(isFocused ? color : Theme.textFaint.opacity(0.35))
                .frame(width: 12, height: 12)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .opacity(isFocused ? 0.75 : 0)
                }
        }
        .buttonStyle(.plain)
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(Theme.textFaint.opacity(0.65))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .updating($resizeDelta) { value, state, _ in state = value.translation }
                    .onChanged { _ in
                        if !isFocused { tab.focusWindow(window.id, userInitiated: true) }
                    }
                    .onEnded { value in commit(resize: value.translation) }
            )
            .accessibilityIdentifier("window.\(window.id.rawValue).resize")
    }
}

// MARK: - Translucent Application Dock

private struct DesktopDockView: View {
    @Environment(AppModel.self) private var app
    let tab: AgentDesktopTab
    let canvasSize: CGSize
    var compact: Bool = false

    private var agent: Agent? { app.agent(tab.sessionId) }

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            ForEach(DesktopAppKind.allCases) { kind in
                dockIcon(kind)
            }
        }
        .padding(.horizontal, compact ? 8 : 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.28), radius: 20, y: 8)
    }

    private func dockIcon(_ kind: DesktopAppKind) -> some View {
        let isOpen = tab.windows[kind]?.isOpen == true
        let isFocused = tab.focusedApp == kind && tab.windows[kind]?.isMinimized == false
        let colors = kind.accentColors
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
                if isFocused && !compact {
                    tab.minimizeApp(kind, userInitiated: true)
                } else {
                    tab.openApp(kind, userInitiated: true)
                }
            }
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [colors.0, colors.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: compact ? 34 : 44, height: compact ? 34 : 44)
                        .overlay {
                            Image(systemName: kind.icon)
                                .font(.system(size: compact ? 15 : 19, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(isFocused ? 0.55 : 0.18), lineWidth: isFocused ? 1.5 : 0.8)
                        }
                        .shadow(color: colors.0.opacity(isFocused ? 0.45 : 0.2), radius: isFocused ? 8 : 3, y: 3)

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
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .help(kind.title)
        .accessibilityLabel(Text(kind.title))
        .accessibilityIdentifier("dock.\(kind.rawValue)")
    }

    private func recordDockCenter(kind: DesktopAppKind, frame: CGRect) {
        guard canvasSize.width > 10, canvasSize.height > 10 else { return }
        let nx = min(max(frame.midX / canvasSize.width, 0.05), 0.95)
        let ny = min(max(frame.midY / canvasSize.height, 0.80), 0.98)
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
                Text(tag)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.accent.opacity(0.92), in: Capsule())
                    .shadow(color: Color.black.opacity(0.25), radius: 6, y: 2)
                    .offset(x: 18, y: 18)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .position(x: pt.x + 8, y: pt.y + 10)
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

/// "Agent working" / "Needs approval" / "Idle" for the tab's session.
private struct AgentStatusBadge: View {
    let agent: Agent

    var body: some View {
        let (label, color): (String, Color) = {
            if agent.approval != nil { return ("Needs approval", Theme.yellow) }
            if !agent.isLive { return ("Ended", Theme.textFaint) }
            switch agent.status {
            case "working": return ("Agent working", Theme.green)
            case "approval": return ("Needs approval", Theme.yellow)
            case "paused": return ("Paused", Theme.yellow)
            default: return ("Idle", Theme.textDim)
            }
        }()
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
        }
        .accessibilityIdentifier("desktop.agent.status")
    }
}
