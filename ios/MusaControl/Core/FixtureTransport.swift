import Foundation

/// UI-test transport: answers API calls from JSON captured from the real
/// gateway (Resources/Fixtures), so layout screenshots can be produced on a
/// CI simulator with no route to the VPS. Only used when the app is launched
/// with -UITestFixtures; a normal launch never touches it.
struct FixtureTransport: GatewayTransport {
    /// Set once a UI test opens a new agent tab.
    static let launched = LockedFlag()
    /// Fixture timestamps are relative to this instant; every response is
    /// shifted so it lands at "now", so ages, auras and heartbeats look the
    /// same whenever the tests run.
    static let anchor: Double = 1794085331848
    private static let tsRe = try! NSRegularExpression(pattern: #"(?<![0-9.])1794[0-9]{9}(?![0-9])"#)

    static func rebased(_ d: Data, now: Double = Date().timeIntervalSince1970 * 1000) -> Data {
        guard let s = String(data: d, encoding: .utf8) else { return d }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in tsRe.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let v = Double(ns.substring(with: m.range)) ?? anchor
            out += String(Int64(v - anchor + now))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return Data(out.utf8)
    }

    static func fixture(_ name: String) -> Data? {
        guard let u = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else { return nil }
        return try? Data(contentsOf: u)
    }

    static let routes: [(method: String, pattern: String, file: String)] = [
        ("GET", "^/api/me$", "me.json"),
        ("GET", "^/api/providers$", "providers.json"),
        ("GET", "^/api/overview$", "overview.json"),
        ("GET", "^/api/projects$", "projects.json"),
        ("GET", "^/api/agents$", "agents.json"),
        ("GET", "^/api/fs/locate$", "fs-locate.json"),
        ("GET", "^/api/agents/[^/]+/timeline$", "agent-timeline.json"),
        ("GET", "^/api/agents/[^/]+/screen$", "agent-screen.json"),
        ("GET", "^/api/projects/[^/]+$", "project-detail.json"),
        ("GET", "^/api/projects/[^/]+/files$", "files.json"),
        ("GET", "^/api/projects/[^/]+/file$", "file.json"),
        ("GET", "^/api/projects/[^/]+/git/status$", "git-status.json"),
        ("GET", "^/api/projects/[^/]+/git/diff$", "git-diff.json"),
        ("GET", "^/api/projects/[^/]+/git/log$", "git-log.json"),
        ("GET", "^/api/projects/[^/]+/git/branches$", "git-branches.json"),
        ("GET", "^/api/projects/[^/]+/revisions$", "revisions.json"),
        ("GET", "^/api/revisions/\\d+/diff$", "revision-diff.json"),
        ("GET", "^/api/projects/[^/]+/previews$", "previews.json"),
        ("GET", "^/api/projects/[^/]+/builds$", "builds.json"),
        ("GET", "^/api/builds/[^/]+$", "build-log.json"),
        ("GET", "^/api/screenshots$", "screenshots.json"),
        ("GET", "^/api/timeline$", "timeline.json"),
        ("GET", "^/api/vnc/displays$", "displays.json"),
        ("GET", "^/api/visuals/status$", "visual-status.json"),
        ("GET", "^/api/visuals/[^/]+$", "visuals.json"),
        ("GET", "^/api/tmux$", "tmux.json"),
        ("GET", "^/api/devices$", "devices.json"),
        ("GET", "^/api/push$", "push.json"),
        ("GET", "^/api/trash$", "empty-array.json"),
        ("GET", "^/api/github/[^/]+/[^/]+/runs$", "runs.json"),
        ("GET", "^/api/github/[^/]+/[^/]+/pulls$", "empty-array.json"),
    ]

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        var path = url.path
        if let r = path.range(of: "/api/") { path = String(path[r.lowerBound...]) }
        let method = request.httpMethod ?? "GET"
        func reply(_ data: Data, _ status: Int = 200, type: String = "application/json") -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!)
        }
        #if DEBUG && targetEnvironment(simulator)
        if FollowRecording.enabled {
            if method == "GET", let (bytes, type) = FollowRecording.response(path: path, url: url) {
                return reply(bytes, type: type)
            }
            return reply(Data("{}".utf8), 404)
        }
        #endif
        if method == "GET", path.range(of: "^/api/projects/[^/]+/(thumb|raw)$", options: .regularExpression) != nil,
           let u = Bundle.main.url(forResource: "shot-1", withExtension: "jpg", subdirectory: "Fixtures"), let d = try? Data(contentsOf: u) { return reply(d, type: "image/jpeg") }
        if method == "GET", path.range(of: "^/api/(screenshots/\\d+/image|images/events/\\d+)$", options: .regularExpression) != nil {
            let id = path.split(separator: "/").first(where: { Int($0) != nil }) ?? "0"
            let n = (Int(id) ?? 0) % 4
            if let u = Bundle.main.url(forResource: "shot-\(n)", withExtension: "jpg", subdirectory: "Fixtures"), let d = try? Data(contentsOf: u) { return reply(d, type: "image/jpeg") }
        }
        // Visualiser outputs: pictures are the sample screenshots, text is a note.
        if method == "GET", path.range(of: "^/api/visuals/[^/]+/file$", options: .regularExpression) != nil {
            let rel = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value ?? ""
            if rel.hasSuffix(".txt") { return reply(Data("Swing tuning (sample)\n- rope length 14 m\n- release boost 1.2x\n".utf8), type: "text/plain") }
            if let u = Bundle.main.url(forResource: rel.contains("figure") ? "shot-2" : "shot-3", withExtension: "jpg", subdirectory: "Fixtures"), let d = try? Data(contentsOf: u) { return reply(d, type: "image/jpeg") }
        }
        // New tab: a session with no project, started in the sample home folder.
        // Later agent lists include it, as the real gateway's would.
        if method == "POST", path == "/api/agents" {
            Self.launched.withLock { $0 = true }
            return reply(Data(#"{"id":"new-1","tmux":null,"sessionKey":"claude:new-1","runtime":"structured"}"#.utf8))
        }
        if method == "GET", path == "/api/agents", Self.launched.withLock({ $0 }), let d = Self.fixture("agents"),
           var list = try? JSONSerialization.jsonObject(with: Self.rebased(d)) as? [[String: Any]] {
            let now = Date().timeIntervalSince1970 * 1000
            list.insert([
                "id": "claude:new-1", "agent": "claude", "agentName": "Claude Code", "sessionId": "new-1", "project": NSNull(),
                "projectInferred": false, "cwd": "/home/dev", "workdir": "/home/dev", "repo": NSNull(), "title": "New session",
                "customTitle": NSNull(), "archived": false, "status": "idle", "statusText": "Waiting for instructions",
                "lastActivity": now, "startedAt": now, "model": "sample-model", "pid": 4321, "mode": "structured", "runtime": "structured",
                "controllable": true, "queued": [] as [Any],
            ], at: 0)
            if let out = try? JSONSerialization.data(withJSONObject: list) { return reply(out) }
        }
        // Per-agent sessions and per-file contents when there's a fixture for
        // them; otherwise the shared sample below.
        if method == "GET", path.range(of: "^/api/agents/[^/]+/timeline$", options: .regularExpression) != nil {
            let id = String(path.split(separator: "/")[2]).replacingOccurrences(of: "%3A", with: ":")
            if let d = Self.fixture("agent-timeline-" + id.replacingOccurrences(of: ":", with: "-")) { return reply(Self.rebased(d)) }
        }
        if method == "GET", path.range(of: "^/api/projects/[^/]+/file$", options: .regularExpression) != nil,
           let rel = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value,
           let d = Self.fixture("file-" + (rel as NSString).lastPathComponent) { return reply(Self.rebased(d)) }
        for r in Self.routes where r.method == method && path.range(of: r.pattern, options: .regularExpression) != nil {
            if let d = Self.fixture((r.file as NSString).deletingPathExtension) { return reply(Self.rebased(d)) }
        }
        if method != "GET" { return reply(Data("{\"ok\":true}".utf8)) }
        return reply(Data("{\"error\":\"No fixture for \(path)\"}".utf8), 404)
    }
}

/// A tiny thread-safe Bool for the fixture transport's one piece of state.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func withLock<T>(_ body: (inout Bool) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
