import SwiftUI

// MARK: - Follow Agent control

/// Live · Catch up · Pause · Replay in one place. Pausing changes only what
/// this desktop shows; the agent keeps working on the machine.
struct FollowControl: View {
    let tab: AgentDesktopTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch tab.followState {
        case .live:
            HStack(spacing: 2) {
                capsule(id: "desktop.agent.control", help: "The desktop follows the agent. Tap to pause following (⌃⌘P); the agent keeps working.") {
                    withAnimation(Motion.quick) { tab.takeManualControl() }
                } label: {
                    LiveDot(active: !reduceMotion)
                    Text("Live").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text)
                }
                .background(Theme.green.opacity(0.13), in: Capsule())
            }
        case .catchingUp(let n):
            HStack(spacing: 4) {
                capsule(id: "desktop.agent.control", help: "Playing back \(n) waiting steps faster. Tap to jump to now.") {
                    withAnimation(Motion.quick) { tab.engine.catchUpInstantly() }
                } label: {
                    Image(systemName: "forward.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.blue)
                    Text("Catching up").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("\(n)").font(.system(size: 10.5, weight: .bold)).monospacedDigit().foregroundStyle(Theme.blue)
                }
                .background(Theme.blue.opacity(0.13), in: Capsule())
                pauseButton
            }
        case .paused(let waiting):
            followButton(waiting > 0 ? "Follow Agent · \(waiting)" : "Follow Agent")
        case .replay:
            HStack(spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "play.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textDim)
                    Text("Replaying").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textDim)
                    Button {
                        tab.engine.stopReplay()
                    } label: {
                        Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(Theme.textDim)
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop replay")
                    .accessibilityIdentifier("desktop.replay.stop")
                }
                .padding(.leading, 9).padding(.trailing, 3).padding(.vertical, 1.5)
                .background(Theme.raised, in: Capsule())
                followButton("Live")
            }
        }
    }

    private var pauseButton: some View {
        Button {
            withAnimation(Motion.quick) { tab.takeManualControl() }
        } label: {
            Image(systemName: "pause.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textDim)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Pause following (⌃⌘P)")
        .accessibilityLabel("Pause following")
        .accessibilityIdentifier("desktop.follow.pause")
    }

    private func followButton(_ title: String) -> some View {
        Button {
            withAnimation(Motion.window) { tab.returnToAgentControl() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "cursorarrow.motionlines").font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(Theme.accent, in: Capsule())
            .shadow(color: Theme.accent.opacity(0.35), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .help("Follow the agent again and catch up (⌃⌘L)")
        .accessibilityIdentifier("desktop.follow.agent")
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    private func capsule<L: View>(id: String, help: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            HStack(spacing: 5) { label() }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityIdentifier(id)
    }
}

/// A softly pulsing dot for genuine live following.
struct LiveDot: View {
    var active: Bool = true
    @State private var on = false
    var body: some View {
        Circle().fill(Theme.green).frame(width: 7, height: 7)
            .overlay(Circle().stroke(Theme.green.opacity(on ? 0 : 0.55), lineWidth: 3).scaleEffect(on ? 2.1 : 1))
            .onAppear { if active { withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { on = true } } }
            .accessibilityHidden(true)
    }
}

// MARK: - Activity timeline

/// Everything the agent did in this tab, grouped into chapters (exploring,
/// editing, debugging, testing…). Each step is marked Live (streamed as it
/// happened) or Reconstructed (redrawn from the agent's recorded edit or
/// command). Tapping a step inspects it; Replay plays from there.
struct ActivityTimelinePanel: View {
    let tab: AgentDesktopTab
    @State private var expanded: Set<String> = []

    var body: some View {
        let engine = tab.engine
        let chapters = ActivityChapters.build(engine.history)
        VStack(spacing: 0) {
            header(chapters)
            Divider().overlay(Theme.line)
            if chapters.isEmpty {
                EmptyNote(icon: "clock", text: "No activity yet", detail: "Steps appear here as the agent reads, edits, runs commands and opens pages.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(chapters.reversed()) { chapter in
                            chapterView(chapter, isLatest: chapter.id == chapters.last?.id)
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.hidden)
            }
            footer
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.lineStrong, lineWidth: 0.5))
        .shadow(color: Theme.shadow, radius: 24, y: 10)
        .accessibilityIdentifier("timeline.panel")
    }

    private func header(_ chapters: [ActivityChapter]) -> some View {
        HStack(spacing: 8) {
            Text("Activity").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Text("\(tab.engine.history.count) steps").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
            Spacer()
            Button {
                withAnimation(Motion.panel) { tab.showTimeline = false }
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
                    .frame(width: 26, height: 26).background(Theme.raised, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close activity")
            .accessibilityIdentifier("timeline.close")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func chapterView(_ chapter: ActivityChapter, isLatest: Bool) -> some View {
        let open = expanded.contains(chapter.id) || isLatest
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(Motion.quick) {
                    if expanded.contains(chapter.id) { expanded.remove(chapter.id) } else { expanded.insert(chapter.id) }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: chapter.scene.icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(chapter.scene.color)
                        .frame(width: 26, height: 26)
                        .background(chapter.scene.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(chapter.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        HStack(spacing: 5) {
                            Text(Fmt.time(chapter.startTs))
                            Text("·")
                            Text("\(chapter.indexes.count) step\(chapter.indexes.count == 1 ? "" : "s")")
                            if chapter.resolved {
                                Label("resolved", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green)
                            } else if chapter.hasFailure {
                                Label("failure", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.red)
                            }
                        }
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                        .labelStyle(.titleAndIcon)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textFaint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("timeline.chapter.\(chapter.id)")

            if open {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chapter.indexes, id: \.self) { i in
                        if tab.engine.history.indices.contains(i) { stepRow(tab.engine.history[i], index: i) }
                    }
                }
                .padding(.leading, 18)
                .overlay(alignment: .leading) {
                    Rectangle().fill(chapter.scene.color.opacity(0.25)).frame(width: 1.5).padding(.leading, 18).padding(.vertical, 4)
                }
                .transition(.opacity)
            }
        }
        .padding(4)
        .background(isLatest ? Theme.surface.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func stepRow(_ action: LiveAction, index: Int) -> some View {
        let current = index == tab.engine.historyIndex
        let future = index > tab.engine.historyIndex && tab.engine.historyIndex >= 0
        return Button {
            tab.takeManualControl()
            tab.engine.jumpToHistory(index)
            withAnimation(Motion.window) {
                tab.focusWindow(DesktopAppKind(rawValue: ActivityDirector.app(for: action).rawValue) ?? .code, userInitiated: false)
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: action.surface.icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(action.surface.activityColor)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.title)
                        .font(.system(size: 12, weight: current ? .semibold : .regular))
                        .foregroundStyle(future ? Theme.textFaint : Theme.text)
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Text(action.origin == .liveStream ? "Live" : "Reconstructed")
                            .foregroundStyle(action.origin == .liveStream ? Theme.green : Theme.textFaint)
                        if let sub = action.subtitle, !sub.isEmpty { Text("·"); Text(sub).lineLimit(1) }
                        if ActivityDirector.failed(action) { Text("· failed").foregroundStyle(Theme.red) }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                }
                Spacer(minLength: 0)
                Text(Fmt.time(action.ts)).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(Theme.textFaint)
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .background(current ? action.surface.activityColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { tab.replay(from: index) } label: { Label("Replay from Here", systemImage: "play.fill") }
        }
        .accessibilityLabel("\(action.title), \(action.origin == .liveStream ? "live" : "reconstructed")")
        .accessibilityIdentifier("timeline.step.\(action.id)")
    }

    private var footer: some View {
        let engine = tab.engine
        return HStack(spacing: 8) {
            if engine.isReplaying {
                Button { engine.stopReplay() } label: { Label("Stop", systemImage: "stop.fill") }
            } else {
                Button {
                    let start = engine.historyIndex >= 0 && engine.historyIndex < engine.history.count - 1
                        ? engine.historyIndex
                        : max(0, engine.history.count - 12)
                    tab.replay(from: start)
                } label: { Label("Replay", systemImage: "play.fill") }
                .disabled(engine.history.isEmpty)
                .accessibilityIdentifier("timeline.replay")
            }
            Spacer()
            Menu {
                ForEach(PlaybackSpeed.allCases) { sp in
                    Button { engine.speed = sp } label: {
                        if engine.speed == sp { Label(sp.label, systemImage: "checkmark") } else { Text(sp.label) }
                    }
                }
            } label: {
                Text(engine.speed.label).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Theme.raised, in: Capsule())
            }
            if tab.controlMode == .manual || engine.isReplaying {
                Button { withAnimation(Motion.window) { tab.returnToAgentControl() } } label: {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .controlSize(.small)
                .accessibilityIdentifier("timeline.live")
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 0.5) }
    }
}
