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
