import SwiftUI

extension LiveSurface {
    var activityColor: Color {
        switch self {
        case .codeEditor, .codeSearch: Theme.purple
        case .terminal: Theme.green
        case .imageViewer, .visualArtifact: Theme.accent
        case .browser, .desktop: Theme.blue
        case .fileBrowser: Theme.yellow
        }
    }
}

/// A short history of the actions the desktop has actually presented. A busy
/// provider may be ahead of this view; queued actions stay in the engine.
struct FollowActivityStrip: View {
    let tab: AgentDesktopTab
    let capacity: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let engine = tab.engine
        let end = min(engine.history.count, max(0, engine.historyIndex + 1))
        let actions = engine.history.prefix(end).suffix(capacity)
        if !actions.isEmpty {
            HStack(spacing: 5) {
                ForEach(actions) { action in
                    let selected = action.id == engine.currentAction?.id
                    Button {
                        guard let index = engine.history.lastIndex(where: { $0.id == action.id }) else { return }
                        tab.takeManualControl()
                        engine.jumpToHistory(index)
                        tab.openApp(DesktopAppKind.forSurface(action.surface), userInitiated: false)
                    } label: {
                        HStack(spacing: 7) {
                            icon(action)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(action.surface.title)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(action.surface.activityColor)
                                Text(action.title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(Theme.text)
                            }
                            .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? action.surface.activityColor.opacity(0.13) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay(alignment: .bottomLeading) {
                            if selected {
                                Capsule().fill(action.surface.activityColor).frame(width: 22, height: 2)
                                    .padding(.leading, 9)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Inspect \(action.surface.title), \(action.title)")
                    .accessibilityIdentifier("follow.event.\(action.id)")
                    .transition(reduceMotion ? .identity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                }
            }
            .padding(4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).stroke(Theme.line, lineWidth: 0.75) }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: actions.last?.id)
        }
    }

    @ViewBuilder private func icon(_ action: LiveAction) -> some View {
        if action.surface == .imageViewer,
           let request = thumbnail(for: action) {
            RemoteImageContent(request: request, showsRetry: false) { image in
                Image(uiImage: image).resizable().scaledToFill()
            }.frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            Image(systemName: action.surface.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(action.surface.activityColor)
                .frame(width: 28, height: 30)
        }
    }

    private func thumbnail(for action: LiveAction) -> ImageRequest? {
        guard var request = tab.engine.sessionImages.last(where: { $0.id == action.id })?.request else { return nil }
        request.query["w"] = "160"
        return request
    }
}
