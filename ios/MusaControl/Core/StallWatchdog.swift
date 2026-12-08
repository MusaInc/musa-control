import Foundation

/// UI-test diagnostics only: a background thread pings the main thread; when
/// it goes unanswered for 4 s, writes `musa-stall` in the app's tmp folder so
/// CI can sample the process while it is stuck. Never runs in normal use.
enum StallWatchdog {
    static func start() {
        let marker = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("musa-stall")
        try? FileManager.default.removeItem(at: marker)
        let t = Thread {
            var lastPong = Date()
            let box = PongBox()
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                if box.take() { lastPong = Date() }
                DispatchQueue.main.async { box.give() }
                let stalled = Date().timeIntervalSince(lastPong)
                if stalled > 4 {
                    try? "stalled \(Int(stalled))s at \(Date())\n".write(to: marker, atomically: true, encoding: .utf8)
                    NSLog("MUSA MAIN STALL %.1fs", stalled)
                }
            }
        }
        t.name = "stall-watchdog"
        t.start()
    }
}

private final class PongBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pong = false
    func give() { lock.lock(); pong = true; lock.unlock() }
    func take() -> Bool { lock.lock(); defer { pong = false; lock.unlock() }; return pong }
}
