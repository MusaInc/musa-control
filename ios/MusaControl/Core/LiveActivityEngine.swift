import Foundation
import Observation

// MARK: - Live Surfaces & Playback Types

/// Working surfaces that Musa Control automatically transitions between as an
/// agent reads, searches, edits, runs commands, renders visuals or drives a browser.
enum LiveSurface: String, CaseIterable, Identifiable, Hashable {
    case codeEditor
    case codeSearch
    case terminal
    case imageViewer
    case visualArtifact
    case browser
    case desktop
    case fileBrowser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codeEditor: return "Editor"
        case .codeSearch: return "Search"
        case .terminal: return "Terminal"
        case .imageViewer: return "Images"
        case .visualArtifact: return "Visuals"
        case .browser: return "Browser"
        case .desktop: return "Desktop"
        case .fileBrowser: return "Files"
        }
    }

    var icon: String {
        switch self {
        case .codeEditor: return "doc.text"
        case .codeSearch: return "magnifyingglass"
        case .terminal: return "terminal"
        case .imageViewer: return "photo"
        case .visualArtifact: return "sparkles.rectangle.stack"
        case .browser: return "safari"
        case .desktop: return "display"
        case .fileBrowser: return "folder"
        }
    }
}

/// Clearly distinguishes genuine live streams from locally reconstructed playback.
enum PlaybackOrigin: String, Equatable, Hashable {
    case liveStream
    case reconstructed

    var badge: String {
        switch self {
        case .liveStream: return "Live"
        case .reconstructed: return "Animated"
        }
    }
}

enum PlaybackSpeed: String, CaseIterable, Identifiable, Equatable, Codable {
    case slow
    case normal
    case fast
    case instant

    var id: String { rawValue }

    var label: String {
        switch self {
        case .slow: return "0.6×"
        case .normal: return "1×"
        case .fast: return "2×"
        case .instant: return "Instant"
        }
    }

    var multiplier: Double {
        switch self {
        case .slow: return 0.6
        case .normal: return 1.0
        case .fast: return 2.0
        case .instant: return 100.0
        }
    }
}

struct EditPair: Equatable, Hashable {
    let old: String
    let new: String
}

enum LiveActionPayload: Equatable {
    case openFile(project: String?, path: String, startLine: Int?, limit: Int?)
    case editFile(project: String?, path: String, diff: String?, edits: [EditPair], writtenContent: String?, revisionId: Int?, changeType: String)
    case searchCode(project: String?, query: String, path: String?, tool: String)
    case runCommand(sessionId: String?, command: String, description: String?, isTest: Bool, isGit: Bool, output: String?, ok: Bool?, exitCode: Int?, isRunning: Bool)
    case showImage(project: String?, path: String?, screenshotId: Int?, title: String, via: String?)
    case showVisual(project: String, path: String, kind: String)
    case showBrowser(project: String?, url: String?)
    /// A page the agent itself fetched or navigated to (WebFetch, Playwright or
    /// Chrome navigate, MCP fetch) or the query of its web search.
    case openWeb(url: String?, query: String?, tool: String)
    case showDesktop(appName: String?)
}

struct LiveAction: Identifiable, Equatable {
    let id: String
    let ts: Double
    let sessionId: String?
    let agentLabel: String
    let projectId: String?
    let surface: LiveSurface
    let origin: PlaybackOrigin
    let title: String
    let subtitle: String?
    let payload: LiveActionPayload
    let sourceEvent: TimelineEvent?

    static func == (lhs: LiveAction, rhs: LiveAction) -> Bool {
        lhs.id == rhs.id && lhs.ts == rhs.ts && lhs.surface == rhs.surface && lhs.payload == rhs.payload
    }
}

private extension LiveAction {
    var commandReference: String? {
        let detail = sourceEvent?.detail
        return detail?["commandRef"]?.string ?? detail?["itemId"]?.string ?? detail?["toolUseId"]?.string
    }

    func canReplaceQueued(_ previous: LiveAction) -> Bool {
        guard sessionId == previous.sessionId, projectId == previous.projectId,
              abs(ts - previous.ts) <= 5_000 else { return false }
        switch (previous.payload, payload) {
        case let (.openFile(_, a, _, _), .openFile(_, b, _, _)),
             let (.openFile(_, a, _, _), .editFile(_, b, _, _, _, _, _)):
            return a == b
        case let (.runCommand(_, a, _, _, _, _, _, _, true), .runCommand(_, b, _, _, _, _, _, _, false)):
            return a == b && commandReference != nil && commandReference == previous.commandReference
        default:
            return false
        }
    }
}

struct LiveOpenFile: Identifiable, Equatable {
    let id: String
    let projectId: String?
    let path: String
    var displayName: String { (path as NSString).lastPathComponent }
    var lastAction: String
    var lastTs: Double
}

struct LiveTerminalEntry: Identifiable, Equatable {
    let id: String
    let command: String
    let description: String?
    var output: String
    var isRunning: Bool
    let isTest: Bool
    let isGit: Bool
    var ok: Bool?
    var exitCode: Int?
    var imageCommand: String? = nil
    var cwd: String? = nil
    var resultEventId: Int? = nil
    var durationMs: Double? = nil
    var commandReference: String? = nil
    let startedAt: Double
    var origin: PlaybackOrigin
}

struct LiveWebVisit: Identifiable, Equatable {
    let id: String
    let url: String?
    let query: String?
    let tool: String
    let ts: Double
}

struct LiveImageItem: Identifiable, Equatable {
    let id: String
    let projectId: String?
    let path: String?
    let screenshotId: Int?
    let title: String
    let ts: Double
    var request: ImageRequest? = nil
    var imageCommand: String? = nil
    let via: String?
}

// MARK: - Activity Interpreter (Pure, Deterministic)

enum LiveActivityInterpreter {
    /// The folder a filesystem-browsing command looks at ("." for the current
    /// one), or nil when the command does something else. Only the first
    /// command of a chain counts: `cd src && ls` → "src", `ls -la docs | head` → "docs".
    static func navigationTarget(_ command: String) -> String? {
        let first = command.components(separatedBy: CharacterSet(charactersIn: "|;&\n")).first ?? command
        var words = first.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let verb = words.first else { return nil }
        words.removeFirst()
        let args = words.filter { !$0.hasPrefix("-") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        switch verb {
        case "cd": return args.first ?? "~"
        case "ls", "tree", "exa", "eza": return args.last ?? "."
        case "find", "fd": return args.first.flatMap { $0.hasPrefix("/") || $0.hasPrefix(".") || $0.hasPrefix("~") ? $0 : nil } ?? "."
        default: return nil
        }
    }

    /// Translates any raw Musa Control `TimelineEvent` (from Claude, Codex, Gemini,
    /// file watcher, screenshot detector, or Visualiser) into a visual `LiveAction`.
    /// Never invents code, commands, output, or visuals.
    static func interpret(_ ev: TimelineEvent, projects: [Project] = [], agentName: String? = nil) -> LiveAction? {
        let label = shortAgentLabel(agentName ?? ev.detail?["agent"]?.string, session: ev.session)
        let followView = ev.follow?["view"]?.string
        let detail = ev.detail

        let isTestStart = ev.kind == "agent.test" && detail?["output"]?.string == nil
            && detail?["ok"]?.bool == nil && detail?["exitCode"]?.int == nil
        switch isTestStart ? "agent.command" : ev.kind {
        case "agent.read":
            guard let path = detail?["path"]?.string ?? ev.follow?["path"]?.string, !path.isEmpty else { return nil }
            let startLine = detail?["startLine"]?.int
            let limit = detail?["limit"]?.int
            let name = (path as NSString).lastPathComponent
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: .codeEditor,
                origin: .liveStream,
                title: "Reading \(name)",
                subtitle: startLine.map { "Line \($0)" },
                payload: .openFile(project: ev.project, path: path, startLine: startLine, limit: limit),
                sourceEvent: ev
            )

        case "agent.edit", "file.changed":
            guard let path = detail?["path"]?.string ?? ev.follow?["path"]?.string, !path.isEmpty else { return nil }
            let diff = detail?["diff"]?.string
            var edits: [EditPair] = []
            for item in detail?["edits"]?.array ?? [] {
                if let old = item["old"]?.string, let new = item["new"]?.string {
                    edits.append(EditPair(old: old, new: new))
                }
            }
            let written = detail?["writtenContent"]?.string
            let revId = detail?["revision"]?.int
            let changeType = detail?["change"]?.string ?? detail?["changeType"]?.string ?? detail?["tool"]?.string ?? "update"
            let name = (path as NSString).lastPathComponent
            let verb = (changeType == "add" || changeType == "write" || changeType == "Write") ? "Writing" : (changeType == "delete" ? "Deleting" : "Editing")
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: .codeEditor,
                origin: .reconstructed,
                title: "\(verb) \(name)",
                subtitle: ev.project,
                payload: .editFile(
                    project: ev.project,
                    path: path,
                    diff: diff,
                    edits: edits,
                    writtenContent: written,
                    revisionId: revId,
                    changeType: changeType
                ),
                sourceEvent: ev
            )

        case "agent.command", "agent.git":
            let cmd = detail?["command"]?.string ?? ev.title
            if followView == "vnc" {
                let appName = ev.follow?["app"]?.string ?? detail?["guiApp"]?.string
                return LiveAction(
                    id: ev.stableId,
                    ts: ev.ts,
                    sessionId: ev.session,
                    agentLabel: label,
                    projectId: ev.project,
                    surface: .desktop,
                    origin: .liveStream,
                    title: appName.map { "Driving \($0)" } ?? "Desktop activity",
                    subtitle: cmd,
                    payload: .showDesktop(appName: appName),
                    sourceEvent: ev
                )
            }
            if followView == "preview" {
                return LiveAction(
                    id: ev.stableId,
                    ts: ev.ts,
                    sessionId: ev.session,
                    agentLabel: label,
                    projectId: ev.project,
                    surface: .browser,
                    origin: .liveStream,
                    title: "Live Preview",
                    subtitle: cmd,
                    payload: .showBrowser(project: ev.project, url: ev.follow?["url"]?.string),
                    sourceEvent: ev
                )
            }
            let isGit = ev.kind == "agent.git" || detail?["isGit"]?.bool == true
            let isTest = ev.kind == "agent.test" || followView == "tests"
            let desc = detail?["description"]?.string
            let output = detail?["output"]?.string
            let ok = detail?["ok"]?.bool
            let exitCode = detail?["exitCode"]?.int
            let hasResult = output != nil || ok != nil || exitCode != nil
            // Looking around the filesystem (cd, ls, find, tree) shows in Files.
            let browsing = !isGit && !isTest && navigationTarget(cmd) != nil
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: browsing ? .fileBrowser : .terminal,
                origin: hasResult ? .reconstructed : .liveStream,
                title: desc?.isEmpty == false ? desc! : "$ \(cmd.prefix(80))",
                subtitle: isTest ? "Tests" : (isGit ? "Git" : (browsing ? "Files" : "Shell")),
                payload: .runCommand(
                    sessionId: ev.session,
                    command: cmd,
                    description: desc,
                    isTest: isTest,
                    isGit: isGit,
                    output: output,
                    ok: ok,
                    exitCode: exitCode,
                    isRunning: !hasResult
                ),
                sourceEvent: ev
            )

        case "terminal.command", "agent.command_done", "agent.command_failed", "agent.test":
            let cmd = detail?["command"]?.string ?? ev.title
            let output = detail?["output"]?.string ?? ""
            let exitCode = detail?["exitCode"]?.int
            let isTest = ev.kind == "agent.test" || detail?["test"]?.bool == true || followView == "tests"
            let isGit = detail?["isGit"]?.bool == true
            let ok: Bool? = ev.kind == "agent.command_failed" ? false : (detail?["ok"]?.bool ?? exitCode.map { $0 == 0 })
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: .terminal,
                origin: .reconstructed,
                title: isTest ? (ok == false ? "Tests failed" : ok == true ? "Tests passed" : "Tests finished") : (ok == false ? "Command failed" : "Command finished"),
                subtitle: String(cmd.prefix(100)),
                payload: .runCommand(
                    sessionId: ev.session,
                    command: cmd,
                    description: nil,
                    isTest: isTest,
                    isGit: isGit,
                    output: output,
                    ok: ok,
                    exitCode: exitCode,
                    isRunning: false
                ),
                sourceEvent: ev
            )

        case "agent.image", "screenshot.new":
            let path = detail?["path"]?.string ?? detail?["rel"]?.string ?? ev.follow?["path"]?.string
            let screenshotId = detail?["id"]?.int
            let via = detail?["via"]?.string ?? detail?["source"]?.string
            guard path != nil || screenshotId != nil else { return nil }
            let name = path.map { ($0 as NSString).lastPathComponent } ?? ev.title
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: .imageViewer,
                origin: .liveStream,
                title: name,
                subtitle: via == "read" || via == "view" ? "Inspecting image" : "Generated visual",
                payload: .showImage(project: ev.project, path: path, screenshotId: screenshotId, title: name, via: via),
                sourceEvent: ev
            )

        case "visual.output":
            guard let project = ev.project, let path = detail?["path"]?.string, !path.isEmpty else { return nil }
            let kind = detail?["kind"]?.string ?? "image"
            let name = (path as NSString).lastPathComponent
            let isImg = kind == "image"
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: project,
                surface: isImg ? .imageViewer : .visualArtifact,
                origin: .liveStream,
                title: name,
                subtitle: "Visualiser · \(kind)",
                payload: .showVisual(project: project, path: path, kind: kind),
                sourceEvent: ev
            )

        case "agent.tool":
            let tool = detail?["tool"]?.string ?? ev.title
            if followView == "web" {
                let url = ev.follow?["url"]?.string
                let query = ev.follow?["query"]?.string
                guard url != nil || query != nil else { return nil }
                let host = url.flatMap { URL(string: $0)?.host } ?? ""
                return LiveAction(
                    id: ev.stableId,
                    ts: ev.ts,
                    sessionId: ev.session,
                    agentLabel: label,
                    projectId: ev.project,
                    surface: .browser,
                    origin: .liveStream,
                    title: url != nil ? "Opening \(host.isEmpty ? "page" : host)" : "Searching the web",
                    subtitle: url ?? query,
                    payload: .openWeb(url: url, query: query, tool: tool),
                    sourceEvent: ev
                )
            }
            if followView == "vnc" {
                return LiveAction(
                    id: ev.stableId,
                    ts: ev.ts,
                    sessionId: ev.session,
                    agentLabel: label,
                    projectId: ev.project,
                    surface: .desktop,
                    origin: .liveStream,
                    title: ev.title,
                    subtitle: tool,
                    payload: .showDesktop(appName: tool),
                    sourceEvent: ev
                )
            }
            if followView == "search" || ["Grep", "Glob", "LS", "grep_search", "find_by_name", "search_file_content", "list_directory"].contains(tool) {
                let query = detail?["query"]?.string ?? ev.follow?["query"]?.string ?? ev.title
                let path = detail?["path"]?.string ?? ev.follow?["path"]?.string
                return LiveAction(
                    id: ev.stableId,
                    ts: ev.ts,
                    sessionId: ev.session,
                    agentLabel: label,
                    projectId: ev.project,
                    surface: .codeSearch,
                    origin: .liveStream,
                    title: "Searching \(query.prefix(60))",
                    subtitle: path.map { ($0 as NSString).lastPathComponent } ?? tool,
                    payload: .searchCode(project: ev.project, query: query, path: path, tool: tool),
                    sourceEvent: ev
                )
            }
            return nil

        case "build.started", "build.finished":
            let cmd = detail?["command"]?.string ?? ev.title
            let isRunning = ev.kind == "build.started"
            let ok = detail?["status"]?.string == "succeeded" ? true : (detail?["status"]?.string == "failed" ? false : nil)
            return LiveAction(
                id: ev.stableId,
                ts: ev.ts,
                sessionId: ev.session,
                agentLabel: label,
                projectId: ev.project,
                surface: .terminal,
                origin: isRunning ? .liveStream : .reconstructed,
                title: ev.title,
                subtitle: "Build",
                payload: .runCommand(
                    sessionId: ev.session,
                    command: cmd,
                    description: ev.title,
                    isTest: false,
                    isGit: false,
                    output: detail?["tail"]?.string,
                    ok: ok,
                    exitCode: detail?["exitCode"]?.int,
                    isRunning: isRunning
                ),
                sourceEvent: ev
            )

        default:
            return nil
        }
    }

    static func shortAgentLabel(_ raw: String?, session: String?) -> String {
        let s = (raw ?? session ?? "").lowercased()
        if s.contains("claude") { return "Claude" }
        if s.contains("codex") { return "Codex" }
        if s.contains("gemini") || s.contains("antigravity") { return "Gemini" }
        return "Agent"
    }
}

// MARK: - Local Edit Reconstructor (Genuine Before/After Only)

enum EditAnimationStep: Equatable {
    case moveCursor(line: Int, col: Int)
    case selectLines(ClosedRange<Int>)
    case deleteLines(ClosedRange<Int>)
    case insertLine(index: Int, text: String)
    case settle(changedLines: Set<Int>)
}

struct ReconstructedEdit: Equatable {
    let beforeLines: [String]
    let afterLines: [String]
    let steps: [EditAnimationStep]
    let changedLines: Set<Int>       // 1-based line numbers in afterLines
    let firstChangedLine: Int        // 1-based
    let isReconstructed: Bool
}

enum EditReconstructor {
    /// Reconstructs genuine before-and-after code states and animation steps from
    /// real file content, real `Edit`/`MultiEdit` pairs, real unified diffs, or real
    /// written file content. Never fabricates code.
    static func reconstruct(
        currentFileText: String?,
        previousFileText: String? = nil,
        diff: String? = nil,
        edits: [EditPair] = [],
        writtenContent: String? = nil
    ) -> ReconstructedEdit {
        // Case 1: Explicit previous + current text (e.g. from /api/revisions/:id)
        if let prev = previousFileText, let curr = currentFileText, prev != curr {
            return buildFromPair(before: prev, after: curr)
        }

        // Case 2: Exact old -> new pairs (Claude Edit/MultiEdit, Antigravity diffBlock)
        if !edits.isEmpty {
            if let curr = currentFileText {
                // The file on disk is usually already in the "after" state; reconstruct
                // the genuine "before" state by reversing the edit(s) where they match.
                var before = curr
                var reversedAny = false
                for e in edits.reversed() {
                    if !e.new.isEmpty, let range = before.range(of: e.new) {
                        before.replaceSubrange(range, with: e.old)
                        reversedAny = true
                    } else if e.new.isEmpty && !e.old.isEmpty {
                        // Pure deletion — show the deleted snippet context
                        reversedAny = false
                    }
                }
                if reversedAny && before != curr {
                    return buildFromPair(before: before, after: curr)
                }
                // Or if the file on disk is still in the "before" state:
                var after = curr
                var appliedAny = false
                for e in edits {
                    if !e.old.isEmpty, let range = after.range(of: e.old) {
                        after.replaceSubrange(range, with: e.new)
                        appliedAny = true
                    }
                }
                if appliedAny && after != curr {
                    return buildFromPair(before: curr, after: after)
                }
            }
            // Fallback to the genuine edit snippet itself (before -> after)
            let before = edits.map(\.old).joined(separator: "\n")
            let after = edits.map(\.new).joined(separator: "\n")
            return buildFromPair(before: before, after: after)
        }

        // Case 3: Unified diff
        if let diff, !diff.isEmpty {
            let parsed = DiffParser.parse(diff)
            if let first = parsed.first, !first.lines.isEmpty {
                if let curr = currentFileText, let rebuilt = reconstructFromUnifiedDiff(current: curr, file: first) {
                    return rebuilt
                }
                // Show the genuine hunk before/after lines
                var before: [String] = []
                var after: [String] = []
                for l in first.lines {
                    switch l.kind {
                    case .context:
                        before.append(l.text)
                        after.append(l.text)
                    case .removed:
                        before.append(l.text)
                    case .added:
                        after.append(l.text)
                    case .hunk, .meta:
                        break
                    }
                }
                return buildFromLines(before: before, after: after)
            }
        }

        // Case 4: Full written content (new file or overwrite)
        if let written = writtenContent, !written.isEmpty {
            let afterLines = splitLines(written)
            let beforeLines = previousFileText.map(splitLines) ?? []
            return buildFromLines(before: beforeLines, after: afterLines)
        }

        // Case 5: Read-only / no diff available
        let lines = splitLines(currentFileText ?? "")
        return ReconstructedEdit(
            beforeLines: lines,
            afterLines: lines,
            steps: [],
            changedLines: [],
            firstChangedLine: 1,
            isReconstructed: false
        )
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n")
    }

    private static func buildFromPair(before: String, after: String) -> ReconstructedEdit {
        buildFromLines(before: splitLines(before), after: splitLines(after))
    }

    private static func buildFromLines(before: [String], after: [String]) -> ReconstructedEdit {
        // Find minimal changed span (prefix/suffix trim) for smooth, accurate animation.
        var prefix = 0
        let minLen = min(before.count, after.count)
        while prefix < minLen && before[prefix] == after[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix) && before[before.count - 1 - suffix] == after[after.count - 1 - suffix] {
            suffix += 1
        }

        let removedCount = before.count - prefix - suffix
        let addedCount = after.count - prefix - suffix
        var steps: [EditAnimationStep] = []
        let anchorLine = max(1, prefix + 1)

        steps.append(.moveCursor(line: anchorLine, col: 0))
        if removedCount > 0 {
            let range = prefix...(prefix + removedCount - 1)
            steps.append(.selectLines(range))
            steps.append(.deleteLines(range))
        }
        if addedCount > 0 {
            // Cap animated lines to keep massive edits snappy (still shows every line in final buffer!)
            for offset in 0..<addedCount {
                let idx = prefix + offset
                steps.append(.insertLine(index: idx, text: after[idx]))
            }
        }

        var changed = Set<Int>()
        if addedCount > 0 {
            for idx in prefix..<(prefix + addedCount) {
                changed.insert(idx + 1) // 1-based
            }
        } else if removedCount > 0 {
            changed.insert(min(max(1, prefix + 1), max(1, after.count)))
        }
        steps.append(.settle(changedLines: changed))

        return ReconstructedEdit(
            beforeLines: before,
            afterLines: after,
            steps: steps,
            changedLines: changed,
            firstChangedLine: anchorLine,
            isReconstructed: true
        )
    }

    private static func reconstructFromUnifiedDiff(current: String, file: DiffFile) -> ReconstructedEdit? {
        let afterLines = splitLines(current)
        var changed = Set<Int>()
        var firstLine: Int?
        for l in file.lines {
            if l.kind == .added, let n = l.newNo {
                changed.insert(n)
                if firstLine == nil { firstLine = n }
            }
        }
        // Reverse-apply hunks onto `afterLines` to recover genuine `beforeLines`.
        var beforeLines = afterLines
        var hunks: [(newStart: Int, lines: [DiffLine])] = []
        var curStart: Int?
        var curLines: [DiffLine] = []
        for l in file.lines {
            if l.kind == .hunk {
                if let s = curStart { hunks.append((s, curLines)) }
                curStart = parseHunkNewStart(l.text)
                curLines = []
            } else if l.kind != .meta {
                curLines.append(l)
            }
        }
        if let s = curStart { hunks.append((s, curLines)) }
        guard !hunks.isEmpty else { return nil }

        // Apply hunks in reverse order so indices stay valid.
        for hunk in hunks.reversed() {
            let startIdx = max(0, hunk.newStart - 1)
            let newBlock = hunk.lines.filter { $0.kind == .context || $0.kind == .added }.map(\.text)
            let oldBlock = hunk.lines.filter { $0.kind == .context || $0.kind == .removed }.map(\.text)
            if startIdx + newBlock.count <= beforeLines.count {
                let slice = Array(beforeLines[startIdx..<(startIdx + newBlock.count)])
                if slice == newBlock {
                    beforeLines.replaceSubrange(startIdx..<(startIdx + newBlock.count), with: oldBlock)
                }
            }
        }

        if beforeLines == afterLines {
            // Diff didn't match current file verbatim (e.g. subsequent edits happened).
            // Still highlight the real changed lines without faking a before state.
            let line = firstLine ?? 1
            return ReconstructedEdit(
                beforeLines: afterLines,
                afterLines: afterLines,
                steps: [.moveCursor(line: line, col: 0), .settle(changedLines: changed)],
                changedLines: changed,
                firstChangedLine: line,
                isReconstructed: true
            )
        }
        return buildFromLines(before: beforeLines, after: afterLines)
    }

    private static func parseHunkNewStart(_ header: String) -> Int? {
        guard let plus = header.firstIndex(of: "+") else { return nil }
        let rest = header[header.index(after: plus)...]
        let digits = rest.prefix { $0.isNumber }
        return Int(digits)
    }
}

// MARK: - Live Activity Engine (Follow Agent + Adaptive Playback Queue)

@MainActor
@Observable
final class LiveActivityEngine {
    // Follow Agent controls (auto-following ON by default)
    var isFollowing: Bool = true
    var isPaused: Bool = false
    var speed: PlaybackSpeed = .normal
    var pinnedSurface: LiveSurface? = nil
    var pinnedFilePath: String? = nil
    var cinemaMode: Bool = false

    // Session & stage state
    var activeSessionId: String? = nil
    var currentAction: LiveAction? = nil
    var reviewingHistory = false
    var activeSurface: LiveSurface = .codeEditor
    private(set) var codeAction: LiveAction?
    var history: [LiveAction] = []
    var historyIndex: Int = -1
    var pendingQueue: [LiveAction] = []

    // Rich surface state
    var openFiles: [LiveOpenFile] = []
    var terminalEntries: [LiveTerminalEntry] = []
    var activeTerminalEntryId: String? = nil
    var sessionImages: [LiveImageItem] = []
    var activeImageId: String? = nil
    var previousImageId: String? = nil
    var webVisits: [LiveWebVisit] = []

    /// Bumps whenever an animation should restart or advance.
    var playbackTick: Int = 0

    private let maxHistory = 120
    private let maxQueue = 40
    private let maxTerminalEntries = 24
    private let maxOpenFiles = 16
    private let maxImages = 40
    private let maxWebVisits = 30

    /// Playback scheduling: each presented action stays on screen for a short,
    /// speed-scaled dwell so the desktop stays readable. Actions that arrive
    /// meanwhile queue (coalesced, and played faster the further behind the
    /// desktop falls) instead of cutting each other off. The dwell timer always
    /// advances the queue, whichever app is in front.
    @ObservationIgnored private var advanceTask: Task<Void, Never>? = nil
    @ObservationIgnored private var unclaimedOutput: [String: String] = [:]
    @ObservationIgnored private(set) var isPresenting = false

    var queuedCount: Int { pendingQueue.count }
    var canStepBack: Bool { historyIndex > 0 }
    var canStepForward: Bool { historyIndex >= 0 && historyIndex < history.count - 1 }
    var isAtLatest: Bool { history.isEmpty || (historyIndex == history.count - 1 && pendingQueue.isEmpty) }
    var isPinned: Bool { pinnedSurface != nil || pinnedFilePath != nil }

    /// Automatically accelerates animations when real agent activity arrives
    /// faster than it can be played back.
    var reduceMotion = false
    var effectiveSpeedMultiplier: Double {
        if reduceMotion { return 100 }
        if speed == .instant { return 100.0 }
        let base = speed.multiplier
        switch pendingQueue.count {
        case 0...2: return base
        case 3...5: return base * 2.2
        case 6...9: return base * 4.5
        default: return 100.0
        }
    }

    // MARK: - Ingestion

    func ingest(_ event: TimelineEvent, projects: [Project] = [], agentName: String? = nil) {
        // Filter to active session if one is focused (still accept project-scoped visuals/screenshots)
        if let active = activeSessionId, let evSession = event.session, evSession != active {
            return
        }
        guard let action = LiveActivityInterpreter.interpret(event, projects: projects, agentName: agentName) else {
            return
        }
        // Deduplicate by stable ID
        if history.contains(where: { $0.id == action.id }) {
            return
        }

        // Always update backing surface collections immediately (even if paused!)
        recordSurfaceArtifacts(for: action)

        // Append to history
        history.append(action)
        if history.count > maxHistory {
            let overflow = history.count - maxHistory
            history.removeFirst(overflow)
            historyIndex = max(-1, historyIndex - overflow)
        }

        // If paused or user is inspecting older history, queue without disrupting the screen
        guard isFollowing && !isPaused else {
            enqueue(action)
            return
        }

        // Respect pinned surface or file
        if let pinnedFile = pinnedFilePath {
            if case .editFile(_, let p, _, _, _, _, _) = action.payload, p == pinnedFile {
                present(action)
            } else if case .openFile(_, let p, _, _) = action.payload, p == pinnedFile {
                present(action)
            }
            return
        }
        if let pinned = pinnedSurface, pinned != action.surface {
            return
        }

        // While the previous action is still on screen (or others are waiting), queue + coalesce
        if isPresenting || !pendingQueue.isEmpty {
            enqueue(action)
            return
        }

        present(action)
    }

    /// Streams genuine live command output into the active terminal entry.
    func ingestCommandDelta(sessionId: String, reference: String?, delta: String) {
        if let active = activeSessionId, active != sessionId { return }
        let running = terminalEntries.indices.filter { terminalEntries[$0].isRunning }
        let index: Int?
        if let reference {
            index = running.last { terminalEntries[$0].commandReference == reference }
        } else {
            index = running.count == 1 ? running.first : nil
        }
        if let idx = index {
            let combined = terminalEntries[idx].output + delta
            terminalEntries[idx].output = combined.count > 24_000 ? String(combined.suffix(24_000)) : combined
            terminalEntries[idx].origin = .liveStream
        } else if let reference, unclaimedOutput[reference] != nil || unclaimedOutput.count < maxTerminalEntries {
            unclaimedOutput[reference] = String(((unclaimedOutput[reference] ?? "") + delta).suffix(24_000))
        }
    }

    func finishRunningCommands() {
        for index in terminalEntries.indices where terminalEntries[index].isRunning {
            terminalEntries[index].isRunning = false
        }
        unclaimedOutput.removeAll()
    }

    /// Seeds the stage when switching to an existing agent session.
    func seedSession(_ sessionId: String?, events: [TimelineEvent], projects: [Project] = [], agentName: String? = nil) {
        let switched = activeSessionId != sessionId
        activeSessionId = sessionId
        if switched {
            advanceTask?.cancel()
            isPresenting = false
            history = []
            historyIndex = -1
            pendingQueue = []
            openFiles = []
            terminalEntries = []
            unclaimedOutput.removeAll()
            activeTerminalEntryId = nil
            sessionImages = []
            activeImageId = nil
            previousImageId = nil
            webVisits = []
            currentAction = nil
            codeAction = nil
            pinnedSurface = nil
            pinnedFilePath = nil
        }

        let liveHistory = history
        let liveIDs = Set(liveHistory.map(\.id))
        let earlier = events
            .filter { sessionId == nil || $0.session == sessionId }
            .compactMap { LiveActivityInterpreter.interpret($0, projects: projects, agentName: agentName) }
            .filter { !liveIDs.contains($0.id) && $0.ts <= (liveHistory.first?.ts ?? .infinity) }
        guard !earlier.isEmpty else { return }

        let selected = currentAction?.id
        history = Array((earlier + liveHistory).suffix(maxHistory))
        // A live event can arrive while the history request is in flight.
        // Preserve the live surface state in that case.
        if liveHistory.isEmpty {
            history.forEach { recordSurfaceArtifacts(for: $0) }
            codeAction = history.last { $0.surface == .codeEditor || $0.surface == .codeSearch }
        }
        historyIndex = selected.flatMap { id in history.firstIndex { $0.id == id } } ?? -1
        if currentAction == nil, let last = history.last {
            historyIndex = history.count - 1
            applyPresentation(last, navigate: false)
        }
    }

    // MARK: - Playback & Follow Controls

    func pauseFollowing() {
        stopReplay()
        advanceTask?.cancel()
        isPresenting = false
        isPaused = true
        isFollowing = false
    }

    func resumeFollowing() {
        stopReplay()
        isPaused = false
        isFollowing = true
        if !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            present(next)
        } else if let last = history.last, historyIndex != history.count - 1 {
            present(last)
        }
    }

    func togglePause() {
        if isPaused || !isFollowing { resumeFollowing() } else { pauseFollowing() }
    }

    func catchUpInstantly() {
        stopReplay()
        advanceTask?.cancel()
        isPresenting = false
        pendingQueue.removeAll()
        isPaused = false
        isFollowing = true
        pinnedSurface = nil
        pinnedFilePath = nil
        if let last = history.last {
            historyIndex = history.count - 1
            isJumpingToLive = true
            applyPresentation(last)
            isJumpingToLive = false
        }
    }

    func togglePinCurrent() {
        if isPinned {
            unpin()
        } else {
            pinnedSurface = activeSurface
            if case .editFile(_, let p, _, _, _, _, _) = currentAction?.payload {
                pinnedFilePath = p
            } else if case .openFile(_, let p, _, _) = currentAction?.payload {
                pinnedFilePath = p
            }
        }
    }

    func unpin() {
        pinnedSurface = nil
        pinnedFilePath = nil
    }

    func stepBack() {
        stopReplay()
        guard canStepBack else { return }
        isPaused = true
        isFollowing = false
        historyIndex -= 1
        let action = history[historyIndex]
        applyPresentation(action, navigate: false)
    }

    func stepForward() {
        stopReplay()
        guard canStepForward else { return }
        historyIndex += 1
        let action = history[historyIndex]
        applyPresentation(action, navigate: false)
        isPaused = true
        isFollowing = false
    }

    func jumpToHistory(_ index: Int) {
        stopReplay()
        guard history.indices.contains(index) else { return }
        isPaused = true
        isFollowing = false
        historyIndex = index
        applyPresentation(history[index], navigate: false)
    }

    /// Focuses a specific action (e.g. tapped from the conversation) without
    /// interrupting the running agent.
    func focusAction(_ action: LiveAction) {
        isPaused = true
        isFollowing = false
        recordSurfaceArtifacts(for: action)
        if let idx = history.lastIndex(where: { $0.id == action.id }) {
            historyIndex = idx
        } else {
            history.append(action)
            historyIndex = history.count - 1
        }
        applyPresentation(action)
    }

    func selectSurfaceManually(_ surface: LiveSurface) {
        activeSurface = surface
        // Manual switch pauses auto-following so the user isn't yanked away
        isPaused = true
        isFollowing = false
    }

    // MARK: - Replay

    /// Replays recorded actions from `index` onwards at the playback pace.
    /// Replay redraws the apps from history only: it never reloads pages,
    /// reruns commands or dispatches `onPresent`, so the remote machine and
    /// the live desktop state are untouched. Live actions keep queueing.
    private(set) var isReplaying = false
    @ObservationIgnored private var replayTask: Task<Void, Never>? = nil
    /// Called for each replayed step so the desktop can bring its app forward.
    @ObservationIgnored var onReplayStep: ((LiveAction) -> Void)? = nil

    func startReplay(from index: Int) {
        guard history.indices.contains(index) else { return }
        advanceTask?.cancel()
        isPresenting = false
        isPaused = true
        isFollowing = false
        isReplaying = true
        historyIndex = index
        applyPresentation(history[index], navigate: false)
        onReplayStep?(history[index])
        scheduleReplayStep()
    }

    func stopReplay() {
        replayTask?.cancel()
        replayTask = nil
        isReplaying = false
    }

    private func scheduleReplayStep() {
        replayTask?.cancel()
        guard isReplaying, history.indices.contains(historyIndex) else { return }
        let current = history[historyIndex]
        let speedUp = reduceMotion || speed == .instant ? 100 : speed.multiplier
        let seconds = Self.dwellSeconds(for: current) * ActivityDirector.dwellScale(for: current) / speedUp
        replayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, seconds) * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isReplaying else { return }
            guard self.historyIndex + 1 < self.history.count else { self.isReplaying = false; return }
            self.historyIndex += 1
            let next = self.history[self.historyIndex]
            self.applyPresentation(next, navigate: false)
            self.onReplayStep?(next)
            self.scheduleReplayStep()
        }
    }

    /// Called by LiveCodeEditorView when an edit finishes typing so the next
    /// queued action plays without waiting out the rest of the edit's dwell.
    /// Other surfaces (and file reads, which "finish" instantly) rely on the
    /// dwell timer so they stay visible long enough to follow.
    func notifyAnimationFinished(for actionID: String? = nil) {
        guard actionID == nil || actionID == currentAction?.id, case .editFile = currentAction?.payload else { return }
        advance()
    }

    /// How long an action stays on screen at 1× before the next one plays.
    /// Edits get a ceiling sized to their text; the editor usually ends them sooner.
    static func dwellSeconds(for action: LiveAction) -> Double {
        switch action.payload {
        case .editFile(_, _, let diff, let edits, let written, _, _):
            let chars = edits.reduce(0) { $0 + $1.new.count } + (written?.count ?? 0) + (diff?.count ?? 0) / 2
            return min(7.0, 2.0 + Double(chars) / 300.0)
        case .openFile: return 1.0
        case .searchCode: return 1.1
        case .runCommand(_, _, _, _, _, _, _, _, let isRunning): return isRunning ? 1.2 : 1.4
        case .showImage, .showVisual: return 1.9
        case .showBrowser, .openWeb: return 1.7
        case .showDesktop: return 1.0
        }
    }

    private func scheduleAdvance(after seconds: Double) {
        advanceTask?.cancel()
        isPresenting = true
        let ns = UInt64(max(0.05, seconds) * 1_000_000_000)
        advanceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }

    private func advance() {
        advanceTask?.cancel()
        advanceTask = nil
        isPresenting = false
        guard isFollowing && !isPaused, !pendingQueue.isEmpty else { return }
        present(pendingQueue.removeFirst())
    }

    // MARK: - Internal Queueing & Coalescing

    private func enqueue(_ action: LiveAction) {
        // A read followed by its edit or a command followed by its result
        // belongs to one on-screen action. The original events stay in history.
        if let last = pendingQueue.last, action.canReplaceQueued(last) {
            pendingQueue[pendingQueue.count - 1] = action
            return
        }
        pendingQueue.append(action)
        // Far behind: skim runs of reading and housekeeping (history keeps them).
        if pendingQueue.count >= 6 { pendingQueue = ActivityDirector.skim(pendingQueue) }
        if isFollowing && !isPaused && isPresenting && pendingQueue.count == 4 {
            scheduleAdvance(after: 0.10)
        }
        if pendingQueue.count > maxQueue {
            pendingQueue.removeFirst(pendingQueue.count - maxQueue)
        }
    }

    @ObservationIgnored private(set) var isJumpingToLive = false

    private func present(_ action: LiveAction) {
        if let idx = history.lastIndex(where: { $0.id == action.id }) {
            historyIndex = idx
        } else {
            historyIndex = max(0, history.count - 1)
        }
        applyPresentation(action)
        scheduleAdvance(after: Self.dwellSeconds(for: action) * ActivityDirector.dwellScale(for: action) / effectiveSpeedMultiplier)
    }

    /// Called whenever an action becomes the visible one (live, queued,
    /// caught-up or stepped to), so the owning desktop can move its pointer and
    /// windows even while its tab is in the background.
    @ObservationIgnored var onPresent: ((LiveAction) -> Void)? = nil

    private func applyPresentation(_ action: LiveAction, navigate: Bool = true) {
        reviewingHistory = !navigate
        currentAction = action
        activeSurface = action.surface
        switch action.payload {
        case .openFile, .editFile, .searchCode:
            codeAction = action
        case .showImage, .showVisual:
            if activeImageId != action.id, sessionImages.contains(where: { $0.id == action.id }) {
                previousImageId = activeImageId
                activeImageId = action.id
            }
        case .runCommand:
            if let entry = terminalEntries.last(where: { $0.id == action.id || ($0.resultEventId != nil && $0.resultEventId == action.sourceEvent?.id) }) {
                activeTerminalEntryId = entry.id
            }
        default: break
        }
        playbackTick &+= 1
        if navigate { onPresent?(action) }
    }

    private func recordSurfaceArtifacts(for action: LiveAction) {
        switch action.payload {
        case .openFile(let project, let path, _, _):
            upsertOpenFile(projectId: project, path: path, label: "Read", ts: action.ts)

        case .editFile(let project, let path, _, _, _, _, let changeType):
            let label = changeType == "delete" ? "Deleted" : (["add", "write", "Write"].contains(changeType) ? "Wrote" : "Edited")
            upsertOpenFile(projectId: project, path: path, label: label, ts: action.ts)

        case .runCommand(_, let cmd, let desc, let isTest, let isGit, let output, let ok, let exitCode, let isRunning):
            let reference = action.commandReference
            let buffered = reference.flatMap { unclaimedOutput.removeValue(forKey: $0) }
            let match = terminalEntries.lastIndex {
                guard $0.isRunning else { return false }
                if let reference { return $0.commandReference == reference }
                return $0.command == cmd && $0.commandReference == nil
            }
            if !isRunning, let idx = match {
                terminalEntries[idx].isRunning = false
                if let output, !output.isEmpty { terminalEntries[idx].output = output }
                terminalEntries[idx].resultEventId = action.sourceEvent?.id
                terminalEntries[idx].durationMs = action.sourceEvent?.detail?["durationMs"]?.number
                terminalEntries[idx].cwd = action.sourceEvent?.detail?["cwd"]?.string ?? terminalEntries[idx].cwd
                terminalEntries[idx].ok = ok
                terminalEntries[idx].exitCode = exitCode
                terminalEntries[idx].imageCommand = action.sourceEvent?.imageCommand ?? terminalEntries[idx].imageCommand
            } else {
                let entry = LiveTerminalEntry(
                    id: action.id,
                    command: cmd,
                    description: desc,
                    output: (output?.isEmpty == false ? output : buffered) ?? "",
                    isRunning: isRunning,
                    isTest: isTest,
                    isGit: isGit,
                    ok: ok,
                    exitCode: exitCode,
                    imageCommand: action.sourceEvent?.imageCommand,
                    cwd: action.sourceEvent?.detail?["cwd"]?.string, resultEventId: action.sourceEvent?.id, durationMs: action.sourceEvent?.detail?["durationMs"]?.number,
                    commandReference: reference, startedAt: action.ts,
                    origin: action.origin
                )
                appendTerminalEntry(entry)
            }

        case .showImage(let project, let path, let screenshotId, let title, let via):
            let item = LiveImageItem(
                id: action.id,
                projectId: project,
                path: path,
                screenshotId: screenshotId,
                title: title,
                ts: action.ts,
                request: action.sourceEvent?.imageRequest(),
                imageCommand: action.sourceEvent?.imageCommand,
                via: via
            )
            appendImageItem(item)

        case .showVisual(let project, let path, let kind) where kind == "image":
            let item = LiveImageItem(
                id: action.id,
                projectId: project,
                path: path,
                screenshotId: nil,
                title: (path as NSString).lastPathComponent,
                ts: action.ts,
                via: "visual"
            )
            appendImageItem(item)

        case .openWeb(let url, let query, let tool):
            if !webVisits.contains(where: { $0.id == action.id }) {
                webVisits.append(LiveWebVisit(id: action.id, url: url, query: query, tool: tool, ts: action.ts))
                if webVisits.count > maxWebVisits { webVisits.removeFirst(webVisits.count - maxWebVisits) }
            }

        default:
            break
        }
    }

    private func upsertOpenFile(projectId: String?, path: String, label: String, ts: Double) {
        let key = "\(projectId ?? ""):\(path)"
        if let idx = openFiles.firstIndex(where: { $0.id == key }) {
            openFiles[idx].lastAction = label
            openFiles[idx].lastTs = ts
            let item = openFiles.remove(at: idx)
            openFiles.insert(item, at: 0)
        } else {
            openFiles.insert(LiveOpenFile(id: key, projectId: projectId, path: path, lastAction: label, lastTs: ts), at: 0)
            if openFiles.count > maxOpenFiles {
                openFiles.removeLast(openFiles.count - maxOpenFiles)
            }
        }
    }

    private func appendTerminalEntry(_ entry: LiveTerminalEntry) {
        if let idx = terminalEntries.firstIndex(where: { $0.id == entry.id }) {
            terminalEntries[idx] = entry
        } else {
            terminalEntries.append(entry)
            if terminalEntries.count > maxTerminalEntries {
                terminalEntries.remove(at: terminalEntries.firstIndex(where: { !$0.isRunning }) ?? 0)
            }
        }
        if activeTerminalEntryId == nil { activeTerminalEntryId = entry.id }
    }

    private func appendImageItem(_ item: LiveImageItem) {
        if !sessionImages.contains(where: { $0.id == item.id }) {
            sessionImages.append(item)
            if sessionImages.count > maxImages {
                sessionImages.removeFirst(sessionImages.count - maxImages)
            }
        }
        if activeImageId == nil { activeImageId = item.id }
    }
}
