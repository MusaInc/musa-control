import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Activity Director
//
// The director reads the actions the engine has already interpreted from
// real agent events and decides how to *present* them: which app comes
// forward, which app sits beside it, how long the action stays on screen, and
// which routine steps can be skimmed when the agent is faster than playback.
// It never creates actions, commands, edits or output. It runs entirely on
// the device: no prompts, no model calls and no extra gateway requests.
// Foundation-only so it is unit-tested on Linux as well as in Xcode.

/// The app an action belongs on. Raw values match `DesktopAppKind`.
enum StageApp: String, CaseIterable, Equatable, Hashable {
    case code, terminal, files, photos, github, browser, chat, remoteDesktop
}

/// What the agent is doing, inferred from the last few real actions.
enum ActivityScene: String, Equatable, Hashable, CaseIterable {
    case idle, exploring, editing, debugging, testing, building, git, browsing, visuals, desktop

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .exploring: return "Exploring"
        case .editing: return "Editing"
        case .debugging: return "Debugging"
        case .testing: return "Testing"
        case .building: return "Building"
        case .git: return "Git"
        case .browsing: return "Browsing"
        case .visuals: return "Visuals"
        case .desktop: return "Desktop"
        }
    }

    var icon: String {
        switch self {
        case .idle: return "moon.zzz"
        case .exploring: return "binoculars"
        case .editing: return "pencil.line"
        case .debugging: return "ladybug"
        case .testing: return "checkmark.seal"
        case .building: return "hammer"
        case .git: return "arrow.triangle.branch"
        case .browsing: return "safari"
        case .visuals: return "photo.on.rectangle"
        case .desktop: return "display"
        }
    }
}

/// How much an action matters to someone watching.
enum ActivityImportance: Int, Comparable, Equatable {
    /// Repetitive housekeeping (listing folders, `cat`, `pwd`).
    case background = 0
    /// Reading and searching: context, not change.
    case routine = 1
    /// Commands, web pages, opened images.
    case notable = 2
    /// Changes and verdicts: edits, failures, test results, generated visuals.
    case key = 3

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// A window arrangement the director asks the desktop for.
enum StageArrangement: Equatable {
    /// One app large; the others stay where they are.
    case focus(StageApp)
    /// Two apps side by side (or stacked on a tall desktop).
    case split(primary: StageApp, secondary: StageApp, ratio: Double)

    var apps: [StageApp] {
        switch self {
        case .focus(let a): return [a]
        case .split(let a, let b, _): return [a, b]
        }
    }
}

/// The director's decision for one presented action.
struct DirectorCue: Equatable {
    let actionId: String
    let scene: ActivityScene
    let importance: ActivityImportance
    /// The app the action plays in.
    let app: StageApp
    /// Whether to bring `app` to the front now. False keeps the desktop
    /// steady when a minor step would only flash another app.
    let bringForward: Bool
    /// A new arrangement, only when the scene changed and has settled.
    let arrangement: StageArrangement?
    /// Short status for the menu bar, e.g. "Debugging · Editing api.ts".
    let caption: String
}

struct ActivityDirector {
    /// Seconds an app must have been in front before a routine action may replace it.
    static let minimumHold: Double = 1.4
    /// Seconds between two automatic arrangements.
    static let arrangementCooldown: Double = 6

    private(set) var scene: ActivityScene = .idle
    private(set) var recent: [LiveAction] = []
    private(set) var frontApp: StageApp? = nil
    private(set) var lastSwitchAt: Double = -.infinity
    private(set) var lastArrangedScene: ActivityScene? = nil
    private(set) var lastArrangedAt: Double = -.infinity
    private(set) var currentArrangement: StageArrangement? = nil

    init() {}

    /// Decides how to present `action`, at device time `now` (seconds).
    mutating func direct(_ action: LiveAction, now: Double) -> DirectorCue {
        recent.append(action)
        if recent.count > 8 { recent.removeFirst(recent.count - 8) }
        let newScene = Self.scene(for: recent)
        let importance = Self.importance(of: action)
        let app = Self.app(for: action)

        // Bring the app forward unless this is a minor step that would only
        // flash another window over one the viewer is still reading.
        let alreadyVisible = currentArrangement?.apps.contains(app) == true
        let held = now - lastSwitchAt < Self.minimumHold
        var forward = app != frontApp
        if forward && importance <= .routine && held && frontApp != nil { forward = false }
        if forward { frontApp = app; lastSwitchAt = now }

        // Rearrange only when the scene changes and the change is real: a key
        // action, or the same scene twice in a row, and not too often.
        var arrangement: StageArrangement? = nil
        // Housekeeping and reading never rearrange; a key action may do so
        // sooner than the cooldown, but never twice within two seconds.
        let settled = importance == .key || (importance == .notable && recent.count >= 2 && Self.scene(for: Array(recent.dropLast())) == newScene)
        let cooled = now - lastArrangedAt >= (importance == .key ? 2 : Self.arrangementCooldown)
        if newScene != lastArrangedScene, settled, cooled,
           let wanted = Self.arrangement(for: newScene, app: app, recent: recent), wanted != currentArrangement {
            arrangement = wanted
            currentArrangement = wanted
            lastArrangedScene = newScene
            lastArrangedAt = now
        } else if !alreadyVisible, forward, currentArrangement != nil, importance >= .notable {
            // The app left the arrangement: it simply comes forward.
            currentArrangement = nil
        }
        scene = newScene
        return DirectorCue(actionId: action.id, scene: newScene, importance: importance, app: app,
                           bringForward: forward, arrangement: arrangement,
                           caption: newScene == .idle ? action.title : "\(newScene.label) · \(action.title)")
    }

    /// Forget the arrangement (the user moved windows or closed one).
    mutating func arrangementBroken() {
        currentArrangement = nil
        lastArrangedScene = nil
    }

    mutating func reset() { self = ActivityDirector() }

    // MARK: Pure rules

    static func app(for action: LiveAction) -> StageApp {
        switch action.payload {
        case .runCommand(_, _, _, _, let isGit, _, _, _, _) where isGit: return .terminal
        default: break
        }
        switch action.surface {
        case .codeEditor, .codeSearch: return .code
        case .terminal: return .terminal
        case .imageViewer, .visualArtifact: return .photos
        case .browser: return .browser
        case .desktop: return .remoteDesktop
        case .fileBrowser: return .files
        }
    }

    static func importance(of action: LiveAction) -> ActivityImportance {
        switch action.payload {
        case .editFile: return .key
        case .openFile, .searchCode: return .routine
        case .showImage(_, _, _, _, let via):
            return via == "read" || via == "view" ? .notable : .key
        case .showVisual: return .key
        case .showBrowser, .openWeb: return .notable
        case .showDesktop: return .notable
        case .runCommand(_, let cmd, _, let isTest, let isGit, _, let ok, let exit, let running):
            if ok == false || (exit ?? 0) != 0 { return .key }
            if isTest && !running { return .key }
            if isTest || isGit || isBuild(cmd) { return .notable }
            return isHousekeeping(cmd) ? .background : .notable
        }
    }

    /// Commands that only look around: listing, printing, locating.
    static func isHousekeeping(_ command: String) -> Bool {
        let verb = firstWord(command)
        return ["ls", "pwd", "cd", "cat", "head", "tail", "wc", "echo", "which", "tree", "find", "fd",
                "rg", "grep", "sed", "awk", "stat", "file", "du", "df", "env", "date", "whoami", "nl"].contains(verb)
    }

    static func isBuild(_ command: String) -> Bool {
        let c = command.lowercased()
        let markers = ["xcodebuild", "swift build", "cargo build", "go build", "npm run build", "pnpm build", "yarn build",
                       "vite build", "tsc", "make", "gradle", "./gradlew", "cmake", "ninja", "godot --export", "docker build"]
        return markers.contains { m in c.hasPrefix(m) || c.contains(" " + m) || c.contains("&& " + m) }
    }

    static func isTestCommand(_ command: String) -> Bool {
        let c = command.lowercased()
        let markers = ["npm test", "npm run test", "pnpm test", "yarn test", "pytest", "go test", "cargo test", "swift test",
                       "xcodebuild test", "jest", "vitest", "playwright test", "rspec", "phpunit", "node --test", "make test"]
        return markers.contains { c.contains($0) }
    }

    private static func firstWord(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        let first = trimmed.split(whereSeparator: { $0 == " " || $0 == "|" || $0 == ";" || $0 == "&" }).first.map(String.init) ?? ""
        return (first as NSString).lastPathComponent
    }

    /// The scene the recent actions describe, most recent first. A failure
    /// followed by edits is debugging until a passing run closes it.
    static func scene(for recent: [LiveAction]) -> ActivityScene {
        guard let last = recent.last else { return .idle }
        // Debugging: a failure in the recent window that no success has closed yet.
        if let failIdx = recent.lastIndex(where: { failed($0) }),
           !recent[(failIdx + 1)...].contains(where: { passed($0) }) {
            return .debugging
        }
        switch last.payload {
        case .editFile: return .editing
        case .openFile, .searchCode: return .exploring
        case .showImage, .showVisual: return .visuals
        case .showBrowser, .openWeb: return .browsing
        case .showDesktop: return .desktop
        case .runCommand(_, let cmd, _, let isTest, let isGit, _, _, _, _):
            if isGit { return .git }
            if isTest || isTestCommand(cmd) { return .testing }
            if isBuild(cmd) { return .building }
            if isHousekeeping(cmd) { return .exploring }
            // A plain command right after edits is part of that editing.
            if recent.dropLast().last.map({ if case .editFile = $0.payload { return true } else { return false } }) == true {
                return .editing
            }
            return .building
        }
    }

    static func failed(_ a: LiveAction) -> Bool {
        if case .runCommand(_, _, _, _, _, _, let ok, let exit, let running) = a.payload, !running {
            return ok == false || (exit ?? 0) != 0
        }
        return false
    }

    static func passed(_ a: LiveAction) -> Bool {
        if case .runCommand(_, _, _, _, _, _, let ok, let exit, let running) = a.payload, !running {
            return ok == true && (exit ?? 0) == 0
        }
        return false
    }

    /// The arrangement that suits a scene: code beside the terminal while
    /// debugging, testing or building; the browser large while browsing.
    static func arrangement(for scene: ActivityScene, app: StageApp, recent: [LiveAction]) -> StageArrangement? {
        switch scene {
        case .debugging, .testing, .building:
            return .split(primary: .code, secondary: .terminal, ratio: 0.58)
        case .editing:
            // Editing with a terminal in play keeps both; pure editing focuses the code.
            let usedTerminal = recent.contains { if case .runCommand = $0.payload { return true } else { return false } }
            return usedTerminal ? .split(primary: .code, secondary: .terminal, ratio: 0.62) : .focus(.code)
        case .browsing: return .focus(.browser)
        case .visuals:
            let edited = recent.contains { if case .editFile = $0.payload { return true } else { return false } }
            return edited ? .split(primary: .photos, secondary: .code, ratio: 0.55) : .focus(.photos)
        case .git: return .split(primary: .terminal, secondary: .github, ratio: 0.5)
        case .exploring: return app == .files ? .split(primary: .files, secondary: .code, ratio: 0.42) : nil
        case .idle, .desktop: return nil
        }
    }

    /// Dwell multiplier: housekeeping flashes past, verdicts linger.
    static func dwellScale(for action: LiveAction) -> Double {
        switch importance(of: action) {
        case .background: return 0.45
        case .routine: return 0.7
        case .notable: return 1.0
        case .key: return 1.15
        }
    }

    /// When playback falls behind, skims a waiting queue: every notable and
    /// key action stays; runs of routine and background steps collapse to
    /// their last step. History keeps everything, so nothing is lost.
    static func skim(_ queue: [LiveAction]) -> [LiveAction] {
        var out: [LiveAction] = []
        for (i, a) in queue.enumerated() {
            let minor = importance(of: a) <= .routine
            let nextMinor = i + 1 < queue.count && importance(of: queue[i + 1]) <= .routine
            if minor && nextMinor { continue }
            out.append(a)
        }
        return out
    }
}

// MARK: - Chapters (timeline grouping)

/// A run of related actions shown as one entry in the activity timeline.
struct ActivityChapter: Identifiable, Equatable {
    let id: String
    let scene: ActivityScene
    let title: String
    let startTs: Double
    let endTs: Double
    /// Indexes into the engine's history, in order.
    let indexes: [Int]
    let hasFailure: Bool
    let resolved: Bool
}

enum ActivityChapters {
    /// Groups history into chapters: a new chapter starts when the scene
    /// changes or after a pause of more than `gap` seconds.
    static func build(_ history: [LiveAction], gap: Double = 120) -> [ActivityChapter] {
        var chapters: [ActivityChapter] = []
        var window: [LiveAction] = []
        var current: (scene: ActivityScene, idx: [Int])? = nil
        func close() {
            guard let c = current, let first = c.idx.first, let last = c.idx.last else { return }
            let acts = c.idx.map { history[$0] }
            let failure = acts.contains(where: ActivityDirector.failed)
            let resolved = failure && acts.last.map(ActivityDirector.passed) == true
            chapters.append(ActivityChapter(id: history[first].id, scene: c.scene, title: title(c.scene, acts),
                                            startTs: history[first].ts, endTs: history[last].ts,
                                            indexes: c.idx, hasFailure: failure, resolved: resolved))
        }
        for (i, a) in history.enumerated() {
            if let prev = window.last, (a.ts - prev.ts) / 1000 > gap { window = [] }
            window.append(a)
            if window.count > 8 { window.removeFirst() }
            var scene = ActivityDirector.scene(for: window)
            if scene == .idle { scene = .exploring }
            if let c = current {
                let gapped = i > 0 && (a.ts - history[i - 1].ts) / 1000 > gap
                // Debugging absorbs the edits and reruns that resolve it.
                let continues = c.scene == scene || (c.scene == .debugging && [.editing, .testing, .building].contains(scene))
                if continues && !gapped {
                    current?.idx.append(i)
                    continue
                }
                close()
            }
            current = (scene, [i])
        }
        close()
        return chapters
    }

    static func title(_ scene: ActivityScene, _ actions: [LiveAction]) -> String {
        let files = Set(actions.compactMap { a -> String? in
            switch a.payload {
            case .editFile(_, let p, _, _, _, _, _), .openFile(_, let p, _, _): return (p as NSString).lastPathComponent
            default: return nil
            }
        })
        switch scene {
        case .editing:
            return files.count == 1 ? "Editing \(files.first!)" : "Editing \(max(files.count, 1)) files"
        case .exploring:
            return files.count == 1 ? "Reading \(files.first!)" : (files.isEmpty ? "Looking around" : "Reading \(files.count) files")
        case .debugging:
            let resolved = actions.last.map(ActivityDirector.passed) == true
            return resolved ? "Fixed a failure" : "Investigating a failure"
        case .testing: return "Running tests"
        case .building: return "Running commands"
        case .git: return "Git"
        case .browsing: return "Browsing the web"
        case .visuals: return actions.count == 1 ? "Visual: \(actions[0].title)" : "\(actions.count) visuals"
        case .desktop: return "Remote desktop"
        case .idle: return "Idle"
        }
    }
}

// MARK: - Natural pointer motion

/// The virtual pointer's path between two points: a gentle arc (people don't
/// move a mouse in straight lines) with a duration from Fitts's law, so short
/// hops are quick and long travels ease in and out.
struct CursorPath: Equatable {
    let from: CGPoint
    let to: CGPoint
    let control: CGPoint

    init(from: CGPoint, to: CGPoint, aspect: CGFloat = 1.6) {
        self.from = from
        self.to = to
        let dx = to.x - from.x, dy = to.y - from.y
        let len = max(hypot(dx * aspect, dy), 1e-6)
        // Bow sideways by up to 12% of the distance, curving downward-right
        // like a right-handed wrist arc; tiny hops stay straight.
        let bow = min(0.12, len * 0.18)
        let nx = -dy / len, ny = dx * aspect / len
        let sign: CGFloat = dx >= 0 ? 1 : -1
        control = CGPoint(x: (from.x + to.x) / 2 + nx * bow * sign / aspect, y: (from.y + to.y) / 2 + ny * bow * sign)
    }

    /// Point at progress `t` in 0...1 (quadratic Bézier).
    func point(at t: CGFloat) -> CGPoint {
        let t = min(max(t, 0), 1), u = 1 - t
        return CGPoint(x: u * u * from.x + 2 * u * t * control.x + t * t * to.x,
                       y: u * u * from.y + 2 * u * t * control.y + t * t * to.y)
    }

    /// Travel time in seconds for a desktop `size` points wide/high at 1×.
    func duration(in size: CGSize, target: CGFloat = 24) -> Double {
        let d = hypot((to.x - from.x) * size.width, (to.y - from.y) * size.height)
        guard d > 1 else { return 0.08 }
        // Fitts: a + b·log2(D/W + 1), tuned so a full-screen travel is ~0.55 s.
        return min(0.62, 0.11 + 0.075 * log2(Double(d / target) + 1))
    }
}

// MARK: - Stage geometry

extension WindowLayout {
    /// Rects (normalized) for an arrangement. With `chatColumn`, the agent chat
    /// keeps a narrow column on the left of a wide desktop and the stage uses
    /// the rest; a tall desktop stacks the two apps instead of splitting them.
    static func stage(_ arrangement: StageArrangement, chatColumn: Bool, _ m: Metrics) -> [StageApp: CGRect] {
        let b = m.bounds
        var area = b
        var out: [StageApp: CGRect] = [:]
        let wide = m.canvas.width / max(m.canvas.height, 1) >= 1.15
        if chatColumn && wide && m.canvas.width >= 1000 && !arrangement.apps.contains(.chat) {
            let w = max(min(b.width * 0.27, 400 / m.canvas.width), m.minSize.width)
            out[.chat] = CGRect(x: b.minX, y: b.minY, width: w, height: b.height)
            area = CGRect(x: b.minX + w + m.gapX, y: b.minY, width: b.width - w - m.gapX, height: b.height)
        }
        switch arrangement {
        case .focus(let app):
            out[app] = area
        case .split(let primary, let secondary, let ratio):
            let r = CGFloat(min(max(ratio, 0.3), 0.75))
            if wide {
                var w1 = (area.width - m.gapX) * r
                w1 = min(max(w1, m.minSize.width), area.width - m.gapX - m.minSize.width)
                guard w1 >= m.minSize.width - 1e-9 else { out[primary] = area; return out }
                out[primary] = CGRect(x: area.minX, y: area.minY, width: w1, height: area.height)
                out[secondary] = CGRect(x: area.minX + w1 + m.gapX, y: area.minY, width: area.width - w1 - m.gapX, height: area.height)
            } else {
                var h1 = (area.height - m.gapY) * r
                h1 = min(max(h1, m.minSize.height), area.height - m.gapY - m.minSize.height)
                guard h1 >= m.minSize.height - 1e-9 else { out[primary] = area; return out }
                out[primary] = CGRect(x: area.minX, y: area.minY, width: area.width, height: h1)
                out[secondary] = CGRect(x: area.minX, y: area.minY + h1 + m.gapY, width: area.width, height: area.height - h1 - m.gapY)
            }
        }
        return out
    }

    /// Thirds layouts offered from a window's layout menu.
    enum Third: String, CaseIterable { case left, center, right, leftTwo, rightTwo }

    static func thirdRect(_ third: Third, _ m: Metrics) -> CGRect {
        let b = m.bounds
        let w = (b.width - 2 * m.gapX) / 3
        switch third {
        case .left: return CGRect(x: b.minX, y: b.minY, width: w, height: b.height)
        case .center: return CGRect(x: b.minX + w + m.gapX, y: b.minY, width: w, height: b.height)
        case .right: return CGRect(x: b.maxX - w, y: b.minY, width: w, height: b.height)
        case .leftTwo: return CGRect(x: b.minX, y: b.minY, width: 2 * w + m.gapX, height: b.height)
        case .rightTwo: return CGRect(x: b.minX + w + m.gapX, y: b.minY, width: 2 * w + m.gapX, height: b.height)
        }
    }

    /// Mission Control: `count` windows laid out as a grid of cells inside the
    /// canvas (normalized), each window scaled to fit its cell keeping its own
    /// aspect. Returns the frame each window is drawn at in the overview.
    static func overview(_ windows: [CGRect], canvas: CGSize, inset: CGFloat = 0.06) -> [CGRect] {
        let n = windows.count
        guard n > 0 else { return [] }
        let aspect = canvas.width / max(canvas.height, 1)
        var cols = max(1, Int((Double(n) * Double(aspect) / 1.4).squareRoot().rounded(.up)))
        cols = min(cols, n)
        let rows = Int((Double(n) / Double(cols)).rounded(.up))
        let area = CGRect(x: inset, y: inset * 1.4, width: 1 - 2 * inset, height: 1 - 2.4 * inset)
        let gx: CGFloat = 0.03, gy: CGFloat = 0.06
        let cw = (area.width - CGFloat(cols - 1) * gx) / CGFloat(cols)
        let ch = (area.height - CGFloat(rows - 1) * gy) / CGFloat(rows)
        return windows.enumerated().map { i, w in
            let row = i / cols
            let inRow = row == rows - 1 ? n - row * cols : cols
            let col = i - row * cols
            // Center a short last row.
            let rowOffset = CGFloat(cols - inRow) * (cw + gx) / 2
            let cell = CGRect(x: area.minX + rowOffset + CGFloat(col) * (cw + gx), y: area.minY + CGFloat(row) * (ch + gy), width: cw, height: ch)
            // Scale the window into the cell in points, keeping its aspect.
            let ww = max(w.width * canvas.width, 1), wh = max(w.height * canvas.height, 1)
            let s = min(cell.width * canvas.width / ww, cell.height * canvas.height / wh, 1)
            let fw = ww * s / canvas.width, fh = wh * s / canvas.height
            return CGRect(x: cell.midX - fw / 2, y: cell.midY - fh / 2, width: fw, height: fh)
        }
    }
}

/// Launch switches used by UI tests to isolate desktop features (each turns
/// one off). Absent in normal use, so every feature is on.
enum DesktopDebug {
    static let args = ProcessInfo.processInfo.arguments
    static let noPointer = args.contains("-noPointer")
    static let noSymbolFX = args.contains("-noSymbolFX")
    static let noDockTransition = args.contains("-noDockTransition")
    static let noDirectorLayout = args.contains("-noDirectorLayout")
}
