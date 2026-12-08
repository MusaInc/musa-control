import SwiftUI

/// Keeps visited session desktops alive until they close or iOS requests memory.
struct MultiAgentDesktopShell: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            ChromeTabBar(showNewTabSheet: $app.showNewDesktopTab)
            #if DEBUG && targetEnvironment(simulator)
            if FollowRecording.enabled {
                Text("Recorded VPS session · pauses shortened").font(Theme.caption)
                    .foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            #endif

            if case .offline(let msg) = app.phase {
                OfflineBar(message: msg)
            }

            if let activeTab = app.desktopTabs.activeTab {
                SessionDesktopHost(tab: activeTab, openIDs: Set(app.desktopTabs.tabs.map(\.id)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyDesktopLaunchpad
            }
        }
        .background(Theme.bg)
        .sheet(isPresented: $app.showNewDesktopTab) {
            NewDesktopTabSheet()
        }
        // A leaf marker, not the container: an identifier on the container would
        // replace every child's identifier (dock, tabs, machine switcher) for UI tests.
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("Musa Control desktop")
                .accessibilityIdentifier("desktop.shell")
                .allowsHitTesting(false)
        }
    }

    private var emptyDesktopLaunchpad: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.bg, Theme.accent.opacity(0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Image("SidebarMark")
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)

                VStack(spacing: 6) {
                    Text("No agents open")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text("Each tab is an agent with its own desktop. It starts in your home folder and can work anywhere your account can.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textDim)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                Button {
                    app.showNewDesktopTab = true
                } label: {
                    Label("New Agent Tab", systemImage: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut("t", modifiers: .command)
                .accessibilityIdentifier("desktop.empty.new")
            }
            .padding(32)
        }
    }
}

/// Keep inactive hosting controllers in memory, outside the responder and
/// accessibility trees. Each controller retains its own SwiftUI and UIKit state.
private struct SessionDesktopHost: UIViewControllerRepresentable {
    @Environment(AppModel.self) private var app
    @Environment(TerminalStore.self) private var terminals
    let tab: AgentDesktopTab
    let openIDs: Set<String>

    func makeUIViewController(context: Context) -> DesktopContainer { DesktopContainer() }

    func updateUIViewController(_ container: DesktopContainer, context: Context) {
        container.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        container.show(tab.id, openIDs: openIDs) {
            let desktop = VirtualDesktopView(tab: tab)
                .environment(app)
                .environment(app.desktop)
                .environment(terminals)
            return UIHostingController(rootView: AnyView(desktop))
        }
    }
}

private final class DesktopContainer: UIViewController {
    private var desktops: [String: UIViewController] = [:]
    private var selectedID: String?

    func show(_ id: String, openIDs: Set<String>, make: () -> UIViewController) {
        desktops = desktops.filter { openIDs.contains($0.key) }
        guard selectedID != id else { return }
        if let old = children.first {
            old.view.endEditing(true)
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        let next = desktops[id] ?? make()
        desktops[id] = next
        selectedID = id
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next.view)
        next.didMove(toParent: self)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        desktops = desktops.filter { $0.key == selectedID }
    }
}
