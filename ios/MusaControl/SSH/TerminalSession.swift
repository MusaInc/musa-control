import Foundation
import UIKit
import Observation
import SwiftTerm
import Citadel
import NIOCore
import NIOSSH
import CryptoKit

/// Verifies the server's host key against fingerprints pinned from the
/// gateway. A mismatch refuses the connection.
final class PinnedHostKeyValidator: NIOSSHClientServerAuthenticationDelegate {
    let pins: Set<String>
    private(set) var seen: String?
    init(pins: [String]) { self.pins = Set(pins) }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        let fp = SSHKeys.fingerprint(openSSH: line) ?? "?"
        seen = fp
        if pins.contains(fp) { validationCompletePromise.succeed(()) }
        else { validationCompletePromise.fail(SSHFailure.hostKeyMismatch(fp)) }
    }
}

enum SSHFailure: LocalizedError {
    case notConfigured, hostKeyMismatch(String), refused(String), closed
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "SSH isn't set up yet. Open Settings → SSH and install this \(Device.name)'s key."
        case .hostKeyMismatch(let fp): return "The server's SSH host key (\(fp)) doesn't match the pinned key. Connection refused."
        case .refused(let reason): return reason
        case .closed: return "Connection closed"
        }
    }
}

private final class DesktopTerminalView: SwiftTerm.TerminalView {
    var reviewPaste: ((String) -> Void)?
    override func paste(_ sender: Any?) {
        if let value = UIPasteboard.general.string, let reviewPaste { reviewPaste(value) }
        else { super.paste(sender) }
    }
}

/// One terminal tab: a real SSH PTY attached to a named tmux session, so
/// closing the tab or losing the network never kills the remote work. The
/// SwiftTerm view lives here (not in SwiftUI) so scrollback survives tab and
/// layout changes.
@MainActor
@Observable
final class TerminalSession: NSObject, Identifiable, TerminalViewDelegate {
    enum State: Equatable { case idle, connecting, connected, reconnecting(Int, String), failed(String), closed }
    let id = UUID()
    let tmuxName: String
    let directory: String?
    let owner: String?
    private let gateway: GatewayClient?
    var title: String
    var state: State = .idle
    @ObservationIgnored var onDesktopLink: ((URL) -> Void)?
    var pendingPaste: String?
    var lastLatencyMs: Int?
    @ObservationIgnored let view: SwiftTerm.TerminalView
    @ObservationIgnored private var client: SSHClient?
    @ObservationIgnored private var writer: TTYStdinWriter?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var wantOpen = false
    @ObservationIgnored private var size = (cols: 120, rows: 36)

    init(tmuxName: String, title: String? = nil, directory: String? = nil, fontSize: CGFloat = 13, owner: String? = nil, gateway: GatewayClient? = nil) {
        self.owner = owner
        self.gateway = gateway
        self.tmuxName = tmuxName
        self.title = title ?? tmuxName
        self.directory = directory
        self.view = DesktopTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        (view as? DesktopTerminalView)?.reviewPaste = { [weak self] value in self?.pendingPaste = value }
        view.terminalDelegate = self
        view.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        view.nativeBackgroundColor = Theme.terminalBg
        view.nativeForegroundColor = Theme.terminalFg
        view.backgroundColor = view.nativeBackgroundColor
    }

    func setFontSize(_ s: CGFloat) { view.font = UIFont.monospacedSystemFont(ofSize: s, weight: .regular) }

    func open() {
        wantOpen = true
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    /// Detach: the tmux session keeps running on the server.
    func close() {
        wantOpen = false
        task?.cancel(); task = nil
        let c = client; client = nil; writer = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        Task { try? await c?.close() }
        state = .closed
    }

    func reconnectNow() { close(); open() }

    private func run() async {
        var attempt = 0
        while wantOpen && !Task.isCancelled {
            state = attempt == 0 ? .connecting : .reconnecting(attempt, lastError ?? "")
            do {
                try await connectOnce()
                attempt = 0
            } catch {
                if Task.isCancelled { break }
                lastError = error.localizedDescription
                if case SSHFailure.refused = error { state = .failed(error.localizedDescription); wantOpen = false; break }
                if case SSHFailure.hostKeyMismatch = error { state = .failed(error.localizedDescription); wantOpen = false; break }
                if case SSHFailure.notConfigured = error { state = .failed(error.localizedDescription); wantOpen = false; break }
            }
            guard wantOpen && !Task.isCancelled else { break }
            attempt += 1
            let delay = min(20.0, 0.7 * pow(2.0, Double(min(attempt, 5))))
            state = .reconnecting(attempt, lastError ?? "Connection lost")
            view.feed(text: "\r\n\u{1b}[2m[connection lost — reconnecting in \(Int(delay)) s; your tmux session keeps running]\u{1b}[0m\r\n")
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        if !Task.isCancelled { task = nil }
    }
    @ObservationIgnored private var lastError: String?

    /// Machines reached through the relay have no SSH from the iPad: the
    /// same tmux session is attached over the relay's WebSocket instead.
    private func connectSocket(base: URL, token: String) async throws {
        let t0 = Date()
        var comps = URLComponents(url: base.appendingPathComponent("api/terminal/ws"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        var items = [URLQueryItem(name: "session", value: tmuxName), URLQueryItem(name: "cols", value: String(size.cols)), URLQueryItem(name: "rows", value: String(size.rows))]
        if let owner { items.append(URLQueryItem(name: "owner", value: owner)) }
        if let directory { items.append(URLQueryItem(name: "dir", value: directory)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: req)
        socket = task
        task.resume()
        let term = view
        var first = true
        defer { if socket === task { socket = nil } }
        while true {
            let msg: URLSessionWebSocketTask.Message
            do { msg = try await task.receive() }
            catch {
                if task.closeCode == .policyViolation {
                    let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
                    throw SSHFailure.refused(reason == "Bad session name" ? "Update the VPS companion to use a session-owned shell." : (reason ?? "Session unavailable"))
                }
                throw error
            }
            try Task.checkCancellation()
            guard socket === task else { throw SSHFailure.closed }
            if first { first = false; state = .connected; lastLatencyMs = Int(Date().timeIntervalSince(t0) * 1000) }
            switch msg {
            case .data(let data):
                let bytes = await Task.detached { Array(data) }.value
                for start in stride(from: 0, to: bytes.count, by: 16384) {
                    try Task.checkCancellation()
                    term.feed(byteArray: bytes[start..<min(start + 16384, bytes.count)])
                    if start + 16384 < bytes.count { await Task.yield() }
                }
            case .string(let s): term.feed(text: s)
            @unknown default: break
            }
        }
    }

    private func connectOnce() async throws {
        if let gateway, let token = gateway.token {
            try await connectSocket(base: gateway.base, token: token)
            return
        }
        if owner != nil { throw SSHFailure.notConfigured }
        if let m = MachineStore.active, m.usesSocketTerminal {
            guard let token = m.token else { throw SSHFailure.notConfigured }
            let base: URL
            if m.kind == .relay, let cid = m.cloudId { base = CloudAuth.machineBase(cid) }
            else if let url = m.url { base = try HostedConnection.url(url) }
            else { throw SSHFailure.notConfigured }
            try await connectSocket(base: base, token: token)
            return
        }
        guard let s = SSHSettings.stored, s.keyInstalled, !s.pinnedFingerprints.isEmpty else { throw SSHFailure.notConfigured }
        let t0 = Date()
        let validator = PinnedHostKeyValidator(pins: s.pinnedFingerprints)
        let c = try await SSHClient.connect(
            host: s.host, port: s.port,
            authenticationMethod: .ed25519(username: s.user, privateKey: SSHKeys.privateKey()),
            hostKeyValidator: .custom(validator),
            reconnect: .never)
        lastLatencyMs = Int(Date().timeIntervalSince(t0) * 1000)
        client = c
        state = .connected
        let req = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true, term: "xterm-256color",
            terminalCharacterWidth: size.cols, terminalRowHeight: size.rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0,
            terminalModes: .init([.ECHO: 1]))
        // Values captured up front: the PTY closure runs off the main actor.
        let cols = size.cols, rows = size.rows
        let dir = directory.map { " -c " + Self.shellQuote($0) } ?? ""
        let cmd = "stty -echo; exec tmux new-session -A -s \(Self.shellQuote(tmuxName))\(dir)\r"
        let term = view
        try await c.withPTY(req) { [weak self] inbound, outbound in
            await MainActor.run { self?.writer = outbound }
            // Attach (or create) the persistent tmux session, replacing the login shell.
            try await outbound.write(ByteBuffer(string: cmd))
            try? await outbound.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
            for try await chunk in inbound {
                switch chunk {
                case .stdout(let buf), .stderr(let buf):
                    let bytes = Array(buf.readableBytesView)
                    await MainActor.run { term.feed(byteArray: bytes[...]) }
                }
            }
        }
        writer = nil
        try? await c.close()
        client = nil
        throw SSHFailure.closed
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Type text into the terminal (e.g. from a snippet or a paste button).
    func send(text: String) { send(bytes: Array(text.utf8)) }

    private func send(bytes: [UInt8]) {
        if let socket { socket.send(.data(Data(bytes))) { _ in }; return }
        guard let writer else { return }
        Task { try? await writer.write(ByteBuffer(bytes: bytes)) }
    }

    @discardableResult
    func copyRecentLines(_ limit: Int = 100) -> Int {
        let data = view.getTerminal().getBufferAsData()
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        while let last = lines.last,
              last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.removeLast()
        }

        let recent = lines.suffix(max(1, limit))
        guard !recent.isEmpty else { return 0 }
        UIPasteboard.general.string = recent.joined(separator: "\n")
        return recent.count
    }

    // MARK: TerminalViewDelegate

    nonisolated func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        Task { @MainActor in self.send(bytes: bytes) }
    }
    nonisolated func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor in
            self.size = (newCols, newRows)
            if let ws = self.socket { ws.send(.string("{\"type\":\"resize\",\"cols\":\(newCols),\"rows\":\(newRows)}")) { _ in } }
            if let w = self.writer { Task { try? await w.changeSize(cols: newCols, rows: newRows, pixelWidth: 0, pixelHeight: 0) } }
        }
    }
    nonisolated func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {
        Task { @MainActor in if !title.isEmpty { self.title = title } }
    }
    nonisolated func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    nonisolated func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    nonisolated func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link) else { return }
        Task { @MainActor in
            if let onDesktopLink = self.onDesktopLink { onDesktopLink(url) }
            else if self.owner == nil { await UIApplication.shared.open(url) }
        }
    }
    nonisolated func bell(source: SwiftTerm.TerminalView) {}
    nonisolated func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
        if let s = String(data: content, encoding: .utf8) { Task { @MainActor in UIPasteboard.general.string = s } }
    }
    nonisolated func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}

/// All open terminal tabs, restored on launch (tmux names persist).
@MainActor
@Observable
final class TerminalStore {
    static let shared = TerminalStore()
    var sessions: [TerminalSession] = []
    var selected: UUID?
    var splitWith: UUID?
    var fontSize: CGFloat = CGFloat(UserDefaults.standard.object(forKey: "terminalFontSize") as? Double ?? 13)

    /// Terminals owned by workspace panels. Not tabs, not persisted as tabs,
    /// and disconnected when their panel goes away (the tmux session stays).
    /// Earlier builds added every panel terminal to the saved tabs and
    /// reconnected all of them on each foreground, leaking SSH connections.
    @ObservationIgnored private var panelSessions: [String: TerminalSession] = [:]

    private var tabsKey: String { MachineStore.scoped("terminalTabs", MachineStore.activeId) }

    init() { load() }

    /// Tabs belong to a machine: switching detaches this machine's terminals
    /// (their tmux sessions keep running) and restores the other's.
    func switchMachine(_ id: String) {
        (sessions + Array(panelSessions.values)).forEach { $0.close() }
        sessions = []; panelSessions = [:]; splitWith = nil; selected = nil
        load()
    }

    private func load() {
        let saved = UserDefaults.standard.stringArray(forKey: tabsKey) ?? []
        let tabs = saved.filter { !$0.hasPrefix("mc-ws-") }
        for name in tabs { sessions.append(TerminalSession(tmuxName: name, fontSize: fontSize)) }
        if tabs.count != saved.count { UserDefaults.standard.set(tabs, forKey: tabsKey) }
        selected = sessions.first?.id
    }

    func panelSession(_ name: String, title: String?, directory: String?) -> TerminalSession {
        if let s = sessions.first(where: { $0.tmuxName == name }) { return s }
        if let s = panelSessions[name] { return s }
        let s = TerminalSession(tmuxName: name, title: title, directory: directory, fontSize: fontSize)
        panelSessions[name] = s
        return s
    }

    func desktopSession(owner: String, gateway: GatewayClient) -> TerminalSession {
        let key = "desktop/" + owner
        if let existing = panelSessions[key] { return existing }
        let terminal = TerminalSession(tmuxName: key, title: "Shell", fontSize: fontSize, owner: owner, gateway: gateway)
        panelSessions[key] = terminal
        return terminal
    }

    func forgetDesktop(_ owner: String) {
        panelSessions.removeValue(forKey: "desktop/" + owner)?.close()
    }

    func releasePanel(_ name: String) {
        guard let s = panelSessions[name], s.view.window == nil else { return }
        s.close()
    }

    /// Background: detach everything (tmux keeps the work running).
    func suspendAll() { (sessions + Array(panelSessions.values)).forEach { if $0.state != .closed && $0.state != .idle { $0.close() } } }
    /// Foreground: reconnect only terminals that are actually on screen; the
    /// rest reconnect when shown (TerminalPane.onAppear).
    func resumeVisible() { (sessions + Array(panelSessions.values)).forEach { if $0.view.window != nil { $0.open() } } }

    func persist() { UserDefaults.standard.set(sessions.map(\.tmuxName), forKey: tabsKey) }

    @discardableResult
    func open(tmux: String, title: String? = nil, directory: String? = nil) -> TerminalSession {
        if let s = sessions.first(where: { $0.tmuxName == tmux }) { selected = s.id; s.open(); return s }
        let s = TerminalSession(tmuxName: tmux, title: title, directory: directory, fontSize: fontSize)
        sessions.append(s); selected = s.id; persist(); s.open()
        return s
    }

    func newShell(directory: String? = nil, label: String? = nil) {
        var n = 1
        while sessions.contains(where: { $0.tmuxName == "mc-term-\(n)" }) { n += 1 }
        open(tmux: "mc-term-\(n)", title: label ?? "shell \(n)", directory: directory)
    }

    func close(_ s: TerminalSession) {
        s.close()
        sessions.removeAll { $0.id == s.id }
        if selected == s.id { selected = sessions.last?.id }
        if splitWith == s.id { splitWith = nil }
        persist()
    }

    func setFontSize(_ v: CGFloat) {
        fontSize = v; UserDefaults.standard.set(Double(v), forKey: "terminalFontSize")
        (sessions + Array(panelSessions.values)).forEach { $0.setFontSize(v) }
    }

    var current: TerminalSession? { sessions.first { $0.id == selected } }

    /// The terminal that owns a (first-responder) view, for the keyboard-focus indicator.
    func owner(of view: UIView) -> TerminalSession? {
        (sessions + Array(panelSessions.values)).first { $0.view === view }
    }
    func panel(named name: String) -> TerminalSession? { panelSessions[name] ?? sessions.first { $0.tmuxName == name } }
}
