import SwiftUI

/// Keeps visited session desktops alive until they close or iOS requests memory.
struct MultiAgentDesktopShell: View {
    @Environment(AppModel.self) private var app

    @State private var visited = Set<String>()

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            ChromeTabBar(showNewTabSheet: $app.showNewDesktopTab)

            if case .offline(let msg) = app.phase {
                OfflineBar(message: msg)
            }

            if let activeTab = app.desktopTabs.activeTab {
                ZStack {
                    ForEach(app.desktopTabs.tabs.filter { $0.id == activeTab.id || visited.contains($0.id) }) { tab in
                        let selected = activeTab.id == tab.id
                        SessionDesktopHost(tab: tab, selected: selected)
                            .zIndex(selected ? 1 : 0)
                            .allowsHitTesting(selected)
                            .accessibilityHidden(!selected)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: activeTab.id, initial: true) { _, id in
                    visited.formIntersection(app.desktopTabs.tabs.map(\.id))
                    visited.insert(id)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    visited = [activeTab.id]
                }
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

/// UIKit and WebKit descendants of an invisible SwiftUI stack can still be
/// exposed to VoiceOver or keyboard focus. Hide the entire native subtree.
private struct SessionDesktopHost: UIViewControllerRepresentable {
    @Environment(AppModel.self) private var app
    @Environment(TerminalStore.self) private var terminals
    let tab: AgentDesktopTab
    let selected: Bool

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let desktop = VirtualDesktopView(tab: tab)
            .environment(app)
            .environment(app.desktop)
            .environment(terminals)
        return UIHostingController(rootView: AnyView(desktop))
    }

    func updateUIViewController(_ controller: UIHostingController<AnyView>, context: Context) {
        let view = controller.view!
        if !selected && !view.isHidden { view.endEditing(true) }
        view.isHidden = !selected
        view.accessibilityElementsHidden = !selected
        controller.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
    }
}
