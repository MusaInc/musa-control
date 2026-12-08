import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Keychain.migrateAccessibility("deviceToken")
        Notifier.shared.setup()
        Task { await Notifier.shared.registerIfAllowed() }
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Notifier.shared.didRegister(deviceToken: deviceToken)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Notifier.shared.didFailToRegister(error)
    }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await Notifier.shared.handleRemote(userInfo)
    }
}

@main
struct MusaControlApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var app = AppModel()
    @State private var terminals = TerminalStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = "system"

    @AppStorage("display.keepIPadAwake") private var keepIPadAwake = true

    var body: some Scene {
        WindowGroup {
            RootView()
                .overlay { LockOverlay() }
                .environment(app)
                .environment(app.desktop)
                .environment(terminals)
                .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
                .tint(Theme.accent)
                .task {
                    if app.isPaired { await app.connect() }
                    if CloudAuth.token != nil { await Account.shared.refresh(); app.reloadMachines() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .openFromNotification)) { n in
                    // Deep link: the exact agent session, with its approval in view.
                    if let s = n.userInfo?["session"] as? String, !s.isEmpty {
                        let view = n.userInfo?["view"] as? String
                        let cloudId = n.userInfo?["machine"] as? String ?? ""
                        Task {
                            // A push from another linked machine: switch to it first.
                            if !cloudId.isEmpty, app.activeMachine?.cloudId != cloudId, let m = app.machines.first(where: { $0.cloudId == cloudId }) { await app.activate(m) }
                            app.focusApproval = view == "approval"
                            app.openAgent(s)
                            await app.refreshAgents()
                        }
                    }
                }
        }
        .onChange(of: keepIPadAwake && scenePhase == .active, initial: true) { _, active in
            DisplayWakePolicy.apply(active: active, idiom: UIDevice.current.userInterfaceIdiom)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                AppLock.shared.lock()
                app.suspend()
                terminals.suspendAll()
                Notifier.shared.scheduleRefresh()
            case .active:
                if app.isPaired { app.resume() }
                terminals.resumeVisible()
            default: break
            }
        }
        .commands { WorkspaceCommands(app: app) }
    }
}

@MainActor
enum DisplayWakePolicy {
    static func apply(active: Bool, idiom: UIUserInterfaceIdiom) {
        UIApplication.shared.isIdleTimerDisabled = active && idiom == .pad
    }
}

/// Physical keyboard map. App shortcuts use ⌘1–5, ⇧⌘ and ⌃⌘ so terminal and
/// remote-desktop keys (⌃C, ⌃D, Esc, Tab, arrows) always pass through.
struct WorkspaceCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandMenu("Desktop") {
            Button("New Agent Tab…") { app.showNewDesktopTab = true }
                .keyboardShortcut("t", modifiers: .command)
            Divider()
            ForEach(0..<9, id: \.self) { idx in
                Button("Switch to Tab \(idx + 1)") {
                    if app.desktopTabs.tabs.indices.contains(idx) {
                        let t = app.desktopTabs.tabs[idx]
                        app.desktopTabs.selectTab(t.id)
                        app.focusedAgent = t.sessionId
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(idx + 1))), modifiers: .command)
            }
            Divider()
            Button("Follow Agent (Auto Control)") {
                app.desktopTabs.activeTab?.returnToAgentControl()
            }.keyboardShortcut("l", modifiers: [.control, .command])
            Button("Pause / Manual Control") {
                app.desktopTabs.activeTab?.takeManualControl()
            }.keyboardShortcut("p", modifiers: [.control, .command])
            Divider()
            Button("Arrange Windows") {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { app.desktopTabs.activeTab?.arrangeWindows() }
            }.keyboardShortcut("a", modifiers: [.control, .command])
            Button("Snap Window Left") { snapFocused(.left) }.keyboardShortcut(.leftArrow, modifiers: [.control, .command])
            Button("Snap Window Right") { snapFocused(.right) }.keyboardShortcut(.rightArrow, modifiers: [.control, .command])
            Button("Maximize Window") { snapFocused(.maximize) }.keyboardShortcut(.upArrow, modifiers: [.control, .command])
            Button("Next Window") { app.desktopTabs.activeTab?.cycleFocus() }.keyboardShortcut("`", modifiers: .command)
            Button("Show All Windows") {
                if let tab = app.desktopTabs.activeTab { withAnimation(Motion.overview) { tab.showOverview.toggle() } }
            }.keyboardShortcut("o", modifiers: [.control, .command])
            Button("Activity Timeline") {
                if let tab = app.desktopTabs.activeTab { withAnimation(Motion.panel) { tab.showTimeline.toggle() } }
            }.keyboardShortcut("t", modifiers: [.control, .command])
            Button("Pin Window") {
                if let tab = app.desktopTabs.activeTab, let k = tab.focusedApp { tab.togglePin(k) }
            }.keyboardShortcut("k", modifiers: [.control, .command])
            Button("Minimize Window") {
                if let tab = app.desktopTabs.activeTab, let k = tab.focusedApp { withAnimation(.snappy(duration: 0.24)) { tab.minimizeApp(k, userInitiated: true) } }
            }.keyboardShortcut("m", modifiers: .command)
            Button("Close Window") {
                if let tab = app.desktopTabs.activeTab, let k = tab.focusedApp { withAnimation(.snappy(duration: 0.2)) { tab.closeApp(k, userInitiated: true) } }
            }.keyboardShortcut("w", modifiers: [.option, .command])
            Button("Agent Chat") {
                app.desktopTabs.activeTab?.focusWindow(.chat, userInitiated: false)
            }.keyboardShortcut("j", modifiers: .command)
            Button("Toggle Fullscreen App") {
                if let tab = app.desktopTabs.activeTab, let appKind = tab.fullscreenApp ?? tab.focusedApp {
                    tab.toggleFullscreen(appKind, userInitiated: true)
                }
            }.keyboardShortcut("f", modifiers: [.control, .command])
            Divider()
            Button("Quick Switcher…") { app.showSwitcher = true }.keyboardShortcut("k", modifiers: .command)
            Button("Quick Open File…") { app.showQuickOpen = true }.keyboardShortcut("p", modifiers: .command)
            Button("Machines & AI…") { app.sheet = .machines }.keyboardShortcut(",", modifiers: [.command, .shift])
            Button("Settings") { app.sheet = .settings }.keyboardShortcut(",", modifiers: .command)
            Button("Refresh") { Task { await app.refreshAll() } }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandMenu("Agent") {
            Button("New Agent Tab…") { app.showNewDesktopTab = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Interrupt Agent") { interruptFocusedAgent() }.keyboardShortcut(".", modifiers: .command)
            Divider()
            ForEach(DesktopAppKind.allCases) { kind in
                Button("Open \(kind.title)") {
                    app.desktopTabs.activeTab?.openApp(kind, userInitiated: true)
                }
            }
            Divider()
            Button(app.showFullScreenDesktop ? "Close Remote Desktop" : "Full-Screen Remote Desktop") { app.toggleDesktop() }
                .keyboardShortcut("d", modifiers: [.control, .command])
        }
    }

    func snapFocused(_ zone: WindowLayout.SnapZone) {
        guard let tab = app.desktopTabs.activeTab, let k = tab.focusedApp else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { tab.snap(k, to: zone) }
    }

    func interruptFocusedAgent() {
        let id = app.focusedAgent ?? app.agents.first { $0.isLive && $0.status == "working" }?.id
        guard let id else { return }
        Task { _ = try? await app.client.send("POST", "/api/agents/\(id.pathSegment)/interrupt", [:], as: OK.self); await app.refreshAgents() }
    }
}
