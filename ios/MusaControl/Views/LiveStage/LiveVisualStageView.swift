import SwiftUI
import UIKit
import Photos

/// Live Images & Visual Work Stage: automatically displays screenshots, renders,
/// generated images and Visualiser artifacts with pinch-to-zoom, swipe navigation,
/// before-and-after comparison slider, fullscreen inspection, save and share.
struct LiveVisualStageView: View {
    @Environment(AppModel.self) private var app
    let engine: LiveActivityEngine
    let action: LiveAction?

    @State private var loadedImages: [String: UIImage] = [:]
    @State private var failures: [String: String] = [:]
    @State private var retries: [String: Int] = [:]
    @State private var compareMode = false
    @State private var compareSplit: CGFloat = 0.5
    @State private var savedToast = false
    @State private var exporting = false
    @State private var exportError: String?
    @State private var fullScreenImage: UIImage? = nil
    @State private var shareImageItem: ShareableImage? = nil

    private var images: [LiveImageItem] { engine.sessionImages }

    private var activeImageItem: LiveImageItem? {
        if let id = engine.activeImageId, let found = images.first(where: { $0.id == id }) { return found }
        return images.last
    }

    private var previousImageItem: LiveImageItem? {
        if let prevId = engine.previousImageId, let found = images.first(where: { $0.id == prevId }), found.id != activeImageItem?.id {
            return found
        }
        guard let cur = activeImageItem, let idx = images.firstIndex(where: { $0.id == cur.id }), idx > 0 else { return nil }
        return images[idx - 1]
    }

    var body: some View {
        VStack(spacing: 0) {
            if engine.isFollowing, case .showVisual(let project, let path, let kind) = action?.payload, kind != "image" {
                visualArtifactHeader(title: (path as NSString).lastPathComponent, kind: kind)
                VisualItemView(
                    project: project,
                    item: VisualItem(
                        path: path,
                        name: (path as NSString).lastPathComponent,
                        kind: kind,
                        size: nil,
                        mtime: action?.ts ?? 0
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                imageHeader
                imageMainArea
                if images.count > 1 {
                    thumbnailStrip
                }
            }
        }
        .background(Theme.bg)
        .fullScreenCover(item: Binding(
            get: { fullScreenImage.map { FullImageBox(image: $0, title: activeImageItem?.title ?? "Image") } },
            set: { if $0 == nil { fullScreenImage = nil } }
        )) { box in
            FullScreenLiveImageModal(image: box.image, title: box.title)
        }
        .sheet(item: $shareImageItem) { item in
            ActivityShareSheet(items: [item.file])
        }
        .alert("Image export", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    // MARK: - Header

    private var imageHeader: some View {
        HStack(spacing: 8) {
            if let cur = activeImageItem {
                Image(systemName: "photo")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.accent)
                Text(cur.title)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let path = cur.path,
                   let latest = images.last(where: { $0.path == path }), latest.id != cur.id {
                    Button("Latest version") { engine.activeImageId = latest.id }.font(Theme.caption)
                }
                if let via = cur.via {
                    Text(via == "read" || via == "view" ? "Inspected" : "Generated")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                }
            } else {
                Text("Live Visuals")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
            }

            Spacer(minLength: 6)

            if previousImageItem != nil {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { compareMode.toggle() }
                } label: {
                    Label(compareMode ? "Single" : "Compare", systemImage: "rectangle.split.2x1")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(compareMode ? Theme.onAccent : Theme.textDim)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(compareMode ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            if let cur = activeImageItem, let uiImg = loadedImages[cur.id] {
                IconButton(systemName: savedToast ? "checkmark.circle.fill" : "square.and.arrow.down", help: "Save to Photos", tint: savedToast ? Theme.green : Theme.textDim) {
                    Task { await export(cur, share: false) }
                }.disabled(exporting)
                IconButton(systemName: "square.and.arrow.up", help: "Share image", tint: Theme.textDim) {
                    Task { await export(cur, share: true) }
                }.disabled(exporting)
                IconButton(systemName: "arrow.up.left.and.arrow.down.right", help: "Full screen", tint: Theme.textDim) {
                    fullScreenImage = uiImg
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func visualArtifactHeader(title: String, kind: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles.rectangle.stack").foregroundStyle(Theme.accent)
            Text(title).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).lineLimit(1)
            Text(kind.uppercased())
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.accent.opacity(0.12), in: Capsule())
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: - Main Image / Compare / Swipe Area

    private var imageMainArea: some View {
        Group {
            if images.isEmpty {
                EmptyNote(
                    icon: "photo.on.rectangle.angled",
                    text: "Live Images & Renders",
                    detail: "Screenshots, renders and visual artifacts generated or inspected by the agent will appear here automatically."
                )
            } else if compareMode, let cur = activeImageItem, let prev = previousImageItem,
                      let afterImg = loadedImages[cur.id], let beforeImg = loadedImages[prev.id] {
                BeforeAfterSlider(before: beforeImg, after: afterImg, beforeLabel: prev.title, afterLabel: cur.title, split: $compareSplit)
                    .padding(12)
            } else {
                TabView(selection: Binding(
                    get: { engine.activeImageId ?? images.last?.id ?? "" },
                    set: { engine.activeImageId = $0 }
                )) {
                    ForEach(images) { item in
                        ZStack {
                            if let img = loadedImages[item.id] {
                                ZoomableImage(image: img)
                            } else if let failure = failures[item.id] {
                                ImageFailureView(message: failure) {
                                    failures[item.id] = nil
                                    retries[item.id, default: 0] += 1
                                }
                            } else if activeImageItem?.id == item.id, let preview = previewRequest(item) {
                                RemoteImageContent(request: preview, showsRetry: false) { image in
                                    Image(uiImage: image).resizable().scaledToFit()
                                }.overlay(alignment: .bottomTrailing) { ProgressView().padding() }
                            } else { ProgressView() }
                        }
                        .tag(item.id)
                        .task(id: "\(item.id)-\(activeImageItem?.id == item.id)-\(retries[item.id, default: 0])") {
                            if activeImageItem?.id == item.id { await ensureLoaded(item) }
                        }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: previousImageItem?.id) {
            if let prev = previousImageItem { await ensureLoaded(prev) }
        }
    }

    // MARK: - Thumbnail Strip

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { item in
                    let selected = item.id == activeImageItem?.id
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            engine.activeImageId = item.id
                            compareMode = false
                        }
                    } label: {
                        ZStack {
                            if let request = previewRequest(item) {
                                RemoteImageContent(request: request, showsRetry: false) { image in
                                    Image(uiImage: image).resizable().scaledToFill()
                                }
                            } else if let img = loadedImages[item.id] {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.gray.opacity(0.2)
                                Image(systemName: "photo").foregroundStyle(Theme.textFaint)
                            }
                        }
                        .frame(width: 68, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(selected ? Theme.accent : Theme.line, lineWidth: selected ? 2 : 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: - Image Loading

    private func export(_ item: LiveImageItem, share: Bool) async {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        do {
            let request: ImageRequest
            if let original = item.request { request = original }
            else if let project = item.projectId, let path = item.path {
                request = ImageRequest(path: "/api/visuals/\(project.pathSegment)/file", query: ["path": path, "v": String(item.ts)])
            } else { throw ImageLoadError.unreadable }
            let download = try await app.client.downloadImage(request, reload: false)
            defer { try? FileManager.default.removeItem(at: download) }
            let name = ((item.path ?? item.title) as NSString).lastPathComponent
            guard !["", "/", ".", ".."].contains(name) else { throw ImageLoadError.unreadable }
            if share {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = folder.appendingPathComponent(name)
                do { try FileManager.default.moveItem(at: download, to: file) }
                catch { try? FileManager.default.removeItem(at: folder); throw error }
                shareImageItem = ShareableImage(file: file)
            } else {
                try await PHPhotoLibrary.shared().performChanges {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = name
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: download, options: options)
                }
                savedToast = true
                try? await Task.sleep(for: .seconds(1))
                savedToast = false
            }
        } catch { exportError = error.localizedDescription }
    }

    private func previewRequest(_ item: LiveImageItem) -> ImageRequest? {
        guard var request = item.request else { return nil }
        request.query["w"] = "160"
        return request
    }

    private func ensureLoaded(_ item: LiveImageItem) async {
        if loadedImages[item.id] != nil || failures[item.id] != nil { return }
        let request: ImageRequest
        if let source = item.request {
            request = source
        } else if item.via == "visual", let pid = item.projectId, let path = item.path {
            request = ImageRequest(path: "/api/visuals/\(pid.pathSegment)/file", query: ["path": path, "v": String(item.ts)])
        } else {
            failures[item.id] = "This event has no recorded image."
            return
        }

        do {
            let image = try await ImageCache.shared.load(client: app.client, request: request, retry: retries[item.id, default: 0] > 0)
            guard !Task.isCancelled else { return }
            // Only keep full-size images needed for the current comparison.
            let keep = Set([activeImageItem?.id, previousImageItem?.id, item.id].compactMap { $0 })
            loadedImages = loadedImages.filter { keep.contains($0.key) }
            loadedImages[item.id] = image
            failures[item.id] = nil
        } catch {
            guard !Task.isCancelled else { return }
            failures[item.id] = ImageLoadError.message(error)
        }
    }
}

// MARK: - Before / After Interactive Comparison Slider

private struct BeforeAfterSlider: View {
    let before: UIImage
    let after: UIImage
    let beforeLabel: String
    let afterLabel: String
    @Binding var split: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            let dividerX = w * min(max(split, 0.05), 0.95)

            ZStack {
                Image(uiImage: after)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: w, height: h)

                Image(uiImage: before)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: w, height: h)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: dividerX)
                    }

                // Divider handle
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: h)
                    .shadow(radius: 3)
                    .position(x: dividerX, y: h / 2)

                Circle()
                    .fill(Color.white)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.black)
                    }
                    .shadow(radius: 4)
                    .position(x: dividerX, y: h / 2)

                // Labels
                VStack {
                    HStack {
                        Text("Before · \(beforeLabel)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())
                        Spacer()
                        Text("After · \(afterLabel)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())
                    }
                    .padding(10)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        split = min(max(v.location.x / w, 0.05), 0.95)
                    }
            )
        }
    }
}

private struct FullImageBox: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
}

private final class ShareableImage: Identifiable {
    let id = UUID()
    let file: URL
    init(file: URL) { self.file = file }
    deinit { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}

private struct FullScreenLiveImageModal: View {
    let image: UIImage
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(Theme.title).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }
                    .font(Theme.label)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            ZoomableImage(image: image)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        }
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
