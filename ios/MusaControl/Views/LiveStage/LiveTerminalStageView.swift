import SwiftUI
import UIKit

/// Live Terminal Stage: animates genuine commands being typed, streams real
/// stdout/stderr as it arrives, supports multiple command/tmux sessions without
/// clutter, and keeps all terminal text selectable and copyable.
struct LiveTerminalStageView: View {
    @Environment(AppModel.self) private var app
    let engine: LiveActivityEngine
    let action: LiveAction?
    var revealImage: ((LiveImageItem) -> Void)? = nil

    @State private var typedCommand: String = ""
    @State private var typingTask: Task<Void, Never>? = nil
    @State private var tmuxScreenTail: String = ""
    @State private var terminalImage: InspectionImage?

    private var activeEntry: LiveTerminalEntry? {
        if let id = engine.activeTerminalEntryId, let found = engine.terminalEntries.first(where: { $0.id == id }) {
            return found
        }
        return engine.terminalEntries.last
    }

    private var activeAgent: Agent? {
        app.agent(engine.activeSessionId ?? app.focusedAgent)
    }

    private var liveOutputText: String {
        guard let entry = activeEntry else { return "" }
        if entry.isRunning {
            if let sid = engine.activeSessionId ?? app.focusedAgent,
               let streamed = app.streamingCommandOutput[sid], !streamed.isEmpty {
                return streamed
            }
            if !entry.output.isEmpty { return entry.output }
            if !tmuxScreenTail.isEmpty { return tmuxScreenTail }
        }
        return entry.output
    }

    /// The command the agent is waiting on approval for: the newest one that
    /// hasn't finished while an approval request is open. Shown in yellow,
    /// never as running or failed.
    private func awaitsApproval(_ entry: LiveTerminalEntry) -> Bool {
        guard entry.isRunning, activeAgent?.approval != nil else { return false }
        return engine.terminalEntries.last(where: { $0.isRunning })?.id == entry.id
    }

    private var isGenuineLiveStream: Bool {
        guard let entry = activeEntry else { return false }
        if !entry.isRunning { return false }
        if let sid = engine.activeSessionId ?? app.focusedAgent,
           let streamed = app.streamingCommandOutput[sid], !streamed.isEmpty {
            return true
        }
        return entry.origin == .liveStream
    }

    var body: some View {
        VStack(spacing: 0) {
            sessionStrip
            terminalHeader
            terminalBody
        }
        .background(Color(Theme.terminalBg))
        .task(id: activeEntry?.id) {
            await animateCommandTyping()
        }
        .task(id: "\(activeEntry?.id ?? ""):\(activeEntry?.isRunning ?? false)") {
            await pollTmuxIfNeeded()
        }
        .onChange(of: engine.isPaused) { _, paused in
            if paused { typingTask?.cancel(); typedCommand = activeEntry?.command ?? "" }
        }
        .sheet(item: $terminalImage) { image in
            FullScreenInspector(item: .images([image], initial: 0))
        }
        .onDisappear {
            typingTask?.cancel()
        }
    }

    // MARK: - Multi-Session Strip

    private var sessionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(engine.terminalEntries.reversed()) { entry in
                    let selected = entry.id == activeEntry?.id
                    Button {
                        engine.activeTerminalEntryId = entry.id
                    } label: {
                        HStack(spacing: 5) {
                            statusIndicator(for: entry)
                            Text(shortCommandTitle(entry))
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.65))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }

                if let tmux = activeAgent?.tmux?.session {
                    Button {
                        app.attachTerminal(tmux)
                    } label: {
                        Label("Interactive SSH", systemImage: "rectangle.and.arrow.up.right.and.arrow.down.left")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color.black.opacity(0.32))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    // MARK: - Header

    private var terminalHeader: some View {
        HStack(spacing: 8) {
            if let entry = activeEntry {
                if awaitsApproval(entry) {
                    Button {
                        app.desktopTabs.tab(for: engine.activeSessionId ?? "")?.focusWindow(.chat, userInitiated: false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "hand.raised.fill").font(.system(size: 10.5))
                            Text("Needs your approval").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Theme.yellow)
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .background(Theme.yellow.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("terminal.awaitingApproval")
                } else if entry.isRunning {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Theme.green)
                            .frame(width: 7, height: 7)
                        Text(isGenuineLiveStream ? "Live stream" : "Running")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.green)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Theme.green.opacity(0.15), in: Capsule())
                } else {
                    let ok = entry.ok ?? true
                    HStack(spacing: 4) {
                        Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 11))
                        Text(entry.exitCode.map { "Exit \($0)" } ?? (ok ? "Completed" : "Failed"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(ok ? Theme.green : Theme.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background((ok ? Theme.green : Theme.red).opacity(0.15), in: Capsule())
                }

                if typedCommand != entry.command && !engine.isPaused {
                    Text("Command replay").font(.caption2).foregroundStyle(.secondary)
                }
                if entry.isTest {
                    Text("Tests")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.16), in: Capsule())
                } else if entry.isGit {
                    Text("Git")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }

                if let ms = entry.durationMs {
                    Text(String(format: "%.2f s", ms / 1000)).font(Theme.monoSmall)
                }
                if let cwd = entry.cwd {
                    Text(cwd).font(Theme.monoSmall).lineLimit(1).truncationMode(.head)
                }
                if let desc = entry.description, !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                }
            } else {
                Text("Terminal Stage")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
            }

            Spacer(minLength: 6)

            if let entry = activeEntry {
                Menu {
                    Button("Copy command") { UIPasteboard.general.string = entry.command }
                    Button("Copy output") { UIPasteboard.general.string = liveOutputText }
                    Button("Copy both") { UIPasteboard.general.string = "$ " + entry.command + "\n" + liveOutputText }
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color.black.opacity(0.22))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    // MARK: - Selectable Terminal Body

    private var terminalBody: some View {
        ScrollViewReader { proxy in
            if let entry = activeEntry {
                ScrollView([.vertical]) {
                    VStack(alignment: .leading, spacing: 10) {
                        // Prompt + animated command line
                        HStack(alignment: .top, spacing: 6) {
                            Text(promptPrefix)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.green)
                            Text(typedCommand + (entry.isRunning && typedCommand.count < entry.command.count ? "▍" : ""))
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.white)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        // Genuine terminal output
                        if !liveOutputText.isEmpty {
                            Text(TerminalOutputStyle.attributed(liveOutputText))
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if entry.isRunning {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .tint(Theme.green)
                                    .scaleEffect(0.75)
                                Text("Executing command…")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.55))
                            }
                            .padding(.top, 4)
                        }

                        if let command = entry.imageCommand {
                            ForEach(engine.sessionImages.filter { $0.imageCommand == command }) { item in
                                if let request = item.request {
                                    let thumb = ImageRequest(path: request.path, query: request.query.merging(["w": "960"]) { _, width in width })
                                    AuthImage(path: thumb.path, query: thumb.query) {
                                        if let revealImage { revealImage(item); return }
                                        terminalImage = InspectionImage(id: item.id, title: item.title, subtitle: Fmt.time(item.ts), apiPath: request.path, query: request.query)
                                    }
                                    .frame(maxWidth: 540, maxHeight: 340, alignment: .leading)
                                    .accessibilityLabel("Inspect \(item.title)")
                                }
                            }
                        }

                        Color.clear.frame(height: 1).id("term-bottom")
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .textSelection(.enabled)
                .onChange(of: liveOutputText.count) { _, _ in
                    guard engine.isFollowing && !engine.isPaused else { return }
                    withAnimation(engine.reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        proxy.scrollTo("term-bottom", anchor: .bottom)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.white.opacity(0.35))
                    Text("Live Terminal Stage")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("Commands, builds and test runs appear here automatically as the agent executes them.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Helpers

    private var promptPrefix: String {
        // Where the agent is: its repository, else its folder (~ for home).
        if let a = activeAgent {
            if let r = a.repo { return "\(r.name) $" }
            if let dir = a.workdir ?? a.cwd { return "\(PathText.place(dir, home: app.homePath)) $" }
        }
        let proj = app.project(action?.projectId)?.name ?? "~"
        return "\(proj) $"
    }

    private func statusIndicator(for entry: LiveTerminalEntry) -> some View {
        Group {
            if awaitsApproval(entry) {
                Circle().fill(Theme.yellow).frame(width: 6, height: 6)
            } else if entry.isRunning {
                Circle().fill(Theme.green).frame(width: 6, height: 6)
            } else if entry.ok == false {
                Circle().fill(Theme.red).frame(width: 6, height: 6)
            } else {
                Circle().fill(Color.white.opacity(0.45)).frame(width: 6, height: 6)
            }
        }
    }

    private func shortCommandTitle(_ entry: LiveTerminalEntry) -> String {
        let cleaned = entry.command.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count > 26 ? String(cleaned.prefix(25)) + "…" : cleaned
    }

    private func animateCommandTyping() async {
        typingTask?.cancel()
        tmuxScreenTail = ""
        guard let entry = activeEntry else {
            typedCommand = ""
            return
        }
        let full = entry.command
        let mult = engine.effectiveSpeedMultiplier
        if engine.isPaused || mult >= 50.0 || full.count > 240 {
            typedCommand = full
            return
        }
        typedCommand = ""
        typingTask = Task { @MainActor in
            let chunk = full.count > 80 ? 4 : 2
            var idx = full.startIndex
            while idx < full.endIndex {
                if Task.isCancelled { return }
                let next = full.index(idx, offsetBy: chunk, limitedBy: full.endIndex) ?? full.endIndex
                typedCommand = String(full[..<next])
                idx = next
                let delayNs = UInt64(max(16.7, 18.0 / max(0.4, mult)) * 1_000_000)
                try? await Task.sleep(nanoseconds: delayNs)
            }
            typedCommand = full
        }
    }

    private func pollTmuxIfNeeded() async {
        guard let entry = activeEntry, entry.isRunning,
              let sid = engine.activeSessionId ?? app.focusedAgent,
              app.agent(sid)?.tmux != nil else { return }
        while !Task.isCancelled && entry.isRunning {
            if let cap = try? await app.client.get("/api/agents/\(sid.pathSegment)/screen", ["ansi": "0", "lines": "160"], as: ScreenCapture.self) {
                tmuxScreenTail = cap.text ?? ""
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
    }
}


/// Colours genuine command output for reading at a glance: failures red,
/// passes green, warnings amber. Text is never changed, only coloured. Long
/// output shows its tail (Copy output still copies everything), which keeps
/// layout cheap while a build streams thousands of lines.
enum TerminalOutputStyle {
    static let maxLines = 600

    /// Terminal control sequences (colours, cursor moves) as raw text.
    private static let ansi = try? NSRegularExpression(pattern: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]|\u{1B}\\][^\u{07}]*\u{07}")

    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}"), let ansi else { return text }
        return ansi.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    static func attributed(_ raw: String) -> AttributedString {
        let text = stripANSI(raw)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var out = AttributedString()
        if lines.count > maxLines {
            let hidden = lines.count - maxLines
            lines = Array(lines.suffix(maxLines))
            var note = AttributedString("… \(hidden) earlier lines (Copy output copies all)\n")
            note.foregroundColor = Color.white.opacity(0.4)
            out += note
        }
        for (i, line) in lines.enumerated() {
            var a = AttributedString(String(line) + (i == lines.count - 1 ? "" : "\n"))
            if let c = color(for: line) { a.foregroundColor = c }
            out += a
        }
        return out
    }

    static func color<S: StringProtocol>(for line: S) -> Color? {
        let l = line.lowercased()
        if l.contains("error") || l.contains("failed") || l.contains("fail:") || l.contains("exception") || l.contains("traceback") || l.contains("✗") || l.contains("fatal") {
            return Color(red: 1.0, green: 0.55, blue: 0.53)
        }
        if l.contains("warning") || l.contains("warn ") || l.hasPrefix("warn") { return Color(red: 0.96, green: 0.80, blue: 0.42) }
        if l.contains("passed") || l.contains("✓") || l.contains("success") || l.contains(" ok") || l.hasPrefix("ok ") { return Color(red: 0.50, green: 0.86, blue: 0.62) }
        return nil
    }
}
