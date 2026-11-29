import SwiftUI

/// Resizable, collapsible secondary workspace panel displayed beside an agent
/// conversation on iPad (Live Browser, Remote Desktop, Code Editor, Terminal,
/// or Image/Render Preview).
struct ResizableSplitWorkspace<Primary: View>: View {
    @Environment(AppModel.self) private var app
    @ViewBuilder let primary: () -> Primary
    @State private var dragStartRatio: Double?

    var body: some View {
        GeometryReader { geo in
            if let tool = app.splitTool, geo.size.width >= 760 {
                let ratio = min(max(app.splitRatio, 0.32), 0.68)
                let primaryWidth = (geo.size.width - 7) * ratio
                HStack(spacing: 0) {
                    primary()
                        .frame(width: primaryWidth)
                        .frame(maxHeight: .infinity)

                    splitDivider(totalWidth: geo.size.width)

                    SplitToolPane(tool: tool)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            } else {
                primary()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func splitDivider(totalWidth: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(Theme.line).frame(width: 1)
            Capsule()
                .fill(Theme.textFaint.opacity(0.45))
                .frame(width: 3, height: 32)
        }
        .frame(width: 7)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStartRatio == nil { dragStartRatio = app.splitRatio }
                    let base = dragStartRatio ?? app.splitRatio
                    let delta = Double(value.translation.width / max(totalWidth, 1))
                    app.splitRatio = min(max(base + delta, 0.32), 0.68)
                }
                .onEnded { _ in dragStartRatio = nil }
        )
        .onTapGesture(count: 2) {
            withAnimation(.snappy(duration: 0.2)) { app.splitRatio = 0.52 }
        }
        .accessibilityLabel(Text("Resize split workspace"))
    }
}

struct SplitToolPane: View {
    let tool: SplitTool
    @Environment(AppModel.self) private var app

    private var projectId: String {
        app.activeProjectId ?? app.projects.first?.id ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                toolSwitcher
                Spacer(minLength: 6)
                if case .desktop = tool {
                    IconButton(systemName: "arrow.up.left.and.arrow.down.right", help: "Full-screen Remote Desktop") {
                        app.showDesktop(follow: false)
                    }
                }
                IconButton(systemName: "xmark", help: "Close split panel (⌃⌘W)") {
                    app.closeSplit()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            Group {
                switch tool {
                case .browser:
                    if !projectId.isEmpty {
                        PreviewPanel(projectId: projectId)
                    } else {
                        EmptyNote(icon: "safari", text: "Select a project to inspect its dev server")
                    }
                case .desktop:
                    DesktopPane(chrome: .embedded)
                case .files:
                    FilesSectionView()
                case .terminal:
                    TerminalSectionView()
                case .image(let img):
                    SplitImagePreview(image: img)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
    }

    private var toolSwitcher: some View {
        HStack(spacing: 4) {
            toolTab(.browser, icon: "safari", label: "Browser")
            toolTab(.desktop, icon: "display", label: "Desktop")
            toolTab(.files, icon: "doc.text", label: "Editor")
            toolTab(.terminal, icon: "terminal", label: "Terminal")
            if case .image(let img) = tool {
                Label(img.title, systemImage: "photo")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.hover, in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private func toolTab(_ target: SplitTool, icon: String, label: String) -> some View {
        let active = tool == target
        return Button {
            if target == .desktop && !app.desktop.active {
                app.desktop.open(client: app.client, machine: app.activeMachine?.id, presentation: .split)
            }
            withAnimation(.snappy(duration: 0.18)) { app.splitTool = target }
        } label: {
            Label(label, systemImage: icon)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.accent : Theme.textDim)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(active ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

private struct SplitImagePreview: View {
    let image: InspectionImage
    @Environment(AppModel.self) private var app
    @State private var loaded: UIImage?

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let img = loaded {
                ZoomableImage(image: img)
            } else {
                ProgressView()
            }
        }
        .task(id: image.id) {
            loaded = await ImageCache.shared.image(client: app.client, path: image.apiPath, query: image.query)
        }
    }
}
