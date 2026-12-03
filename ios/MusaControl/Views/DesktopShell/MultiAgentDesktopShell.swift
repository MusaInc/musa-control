import SwiftUI

/// Primary iPad shell: Chrome-style multi-agent tab bar on top, with each tab
/// rendering its own independent macOS-inspired Virtual Desktop. Inactive tabs
/// remain preserved in `DesktopTabStore` without being rendered.
struct MultiAgentDesktopShell: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            ChromeTabBar(showNewTabSheet: $app.showNewDesktopTab)

            if case .offline(let msg) = app.phase {
                OfflineBar(message: msg)
            }

            if let activeTab = app.desktopTabs.activeTab {
                VirtualDesktopView(tab: activeTab)
                    .id(activeTab.id)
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
                colors: [Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.09, green: 0.11, blue: 0.20)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                Image("SidebarMark")
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(radius: 12)

                VStack(spacing: 6) {
                    Text("Musa Control Studio")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                    Text("Open a tab to launch an independent AI developer on its own desktop.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                }

                Button {
                    app.showNewDesktopTab = true
                } label: {
                    Label("New Agent Desktop", systemImage: "plus.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .accessibilityIdentifier("desktop.empty.new")
            }
            .padding(32)
        }
    }
}
