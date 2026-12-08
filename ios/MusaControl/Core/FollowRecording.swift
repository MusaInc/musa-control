#if DEBUG && targetEnvironment(simulator)
import UIKit

/// A read-only transport dataset used by the simulator recording job. Only
/// synthetic test projects created by the three real provider runs are supplied.
enum FollowRecording {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-FollowRecording") &&
        ProcessInfo.processInfo.arguments.contains("-UITestFixtures")
    static let folder = URL.documentsDirectory.appendingPathComponent("FollowRecording")
    static func data(_ name: String) -> Data? {
        guard enabled, name == (name as NSString).lastPathComponent else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }
    static let versions: [String: String] = {
        guard let d = data("images.json") else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
    }()
    static func response(path: String, url: URL) -> (Data, String)? {
        let json = "application/json"
        if path == "/api/me", let d = FixtureTransport.fixture("me") { return (d, json) }
        if ["/api/projects", "/api/agents"].contains(path), let d = data(url.lastPathComponent + ".json") { return (d, json) }
        if path == "/api/timeline" || path.hasSuffix("/timeline") || path.hasSuffix("/previews") { return (Data("[]".utf8), json) }
        let parts = path.split(separator: "/")
        if parts.count == 3, parts[1] == "revisions", let id = Int(parts[2]),
           let d = data("revision-\(id).json") { return (d, json) }
        let version = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value
        if let file = version ?? versions[path], let d = data(file), file.hasSuffix(".png") { return (d, "image/png") }
        return nil
    }
}

/// Samples main run-loop display callbacks only during a captured replay.
@MainActor final class FollowFrameSample: NSObject {
    private var link: CADisplayLink?
    private var intervals: [Double] = []
    private var previous: Double?
    func begin() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    @objc private func frame(_ display: CADisplayLink) {
        if let previous { intervals.append((display.timestamp - previous) * 1000) }
        previous = display.timestamp
    }
    func finish() {
        link?.invalidate()
        guard !intervals.isEmpty else { return }
        let ms = intervals.sorted()
        let result: [String: Any] = ["frames": ms.count, "p95Ms": ms[Int(Double(ms.count - 1) * 0.95)],
                                     "over33ms": ms.filter { $0 > 33.4 }.count, "maxMs": ms.last!,
                                     "fps": Double(ms.count) * 1000 / ms.reduce(0,+),
                                     "idleTimerDisabled": UIApplication.shared.isIdleTimerDisabled]
        if let d = try? JSONSerialization.data(withJSONObject: result) {
            try? d.write(to: FollowRecording.folder.appendingPathComponent("metrics.json"), options: .atomic)
        }
    }
}
#endif
