import SwiftUI
import PencilKit
import Photos
import AVFoundation

// MARK: - Screenshots

struct ScreenshotGallery: View {
    let project: String?
    @Environment(AppModel.self) private var app
    @State private var shots: [Screenshot] = []
    @State private var open: Screenshot?
    @State private var compareA: Screenshot?
    @State private var compare: (Screenshot, Screenshot)?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 12) {
                ForEach(shots) { s in
                    let thumb = s.imageRequest(width: 480)
                    VStack(alignment: .leading, spacing: 4) {
                        AuthImage(path: thumb.path, query: thumb.query, contentMode: .fill) { open = s }
                            .frame(height: 130).frame(maxWidth: .infinity).clipped().clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(compareA?.id == s.id ? Theme.accent : Theme.line, lineWidth: compareA?.id == s.id ? 2 : 1).allowsHitTesting(false))
                        Button { open = s } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s.name).font(Theme.caption).lineLimit(1)
                                HStack(spacing: 4) {
                                    Text(app.project(s.project)?.name ?? "—")
                                    Text("·"); Text(Fmt.ago(s.ts))
                                    if let agent = s.agentLabel { Label(agent, systemImage: "sparkles") }
                                    if let w = s.width, let h = s.height { Spacer(); Text("\(w)×\(h)") }
                                }
                                .font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .contextMenu {
                        Button { if let a = compareA, a.id != s.id { compare = (a, s); compareA = nil } else { compareA = s } } label: {
                            Label(compareA == nil ? "Compare: pick as before" : "Compare with selected", systemImage: "square.split.2x1")
                        }
                        Button { open = s } label: { Label("Open", systemImage: "arrow.up.left.and.arrow.down.right") }
                    }
                }
            }
            .padding(12)
        }
        .overlay { if shots.isEmpty { EmptyNote(icon: "photo.on.rectangle", text: "No screenshots yet", detail: "Images that agents capture or view, and new images in watched projects, appear here automatically.") } }
        .task(id: project) { await load() }
        .onChange(of: app.liveEvents.last(where: { $0.kind == "screenshot.new" && (project == nil || $0.project == project) })?.stableId) { _, _ in
            Task { await load() }
        }
        .refreshable { await load() }
        .sheet(item: $open) { s in ScreenshotViewer(initial: s, all: shots) }
        .sheet(isPresented: Binding(get: { compare != nil }, set: { if !$0 { compare = nil } })) { if let c = compare { CompareView(a: c.0, b: c.1) } }
    }

    func load() async {
        if let s = try? await app.client.get("/api/screenshots", ["project": project, "limit": "300"], as: [Screenshot].self) { shots = s }
    }
}

struct ScreenshotViewer: View {
    let initial: Screenshot
    let all: [Screenshot]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var current: Screenshot?
    @State private var annotate = false
    @State private var canvas = PKCanvasView()
    @State private var note = ""
    @State private var sendTo: String?
    @State private var status: String?
    @State private var image: UIImage?
    @State private var imageFailure: String?
    @State private var retry = 0

    var shot: Screenshot { current ?? initial }
    var index: Int { all.firstIndex(of: shot) ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(shot.name).font(Theme.title).lineLimit(1)
                    Text("\(app.project(shot.project)?.name ?? "—") · \(Fmt.time(shot.ts)) · \(shot.width ?? 0)×\(shot.height ?? 0) · \(shot.agentLabel ?? shot.source)").font(Theme.caption).foregroundStyle(Theme.textDim)
                }
                Spacer()
                IconButton(systemName: "chevron.left", help: "Newer") { if index > 0 { current = all[index - 1] } }.keyboardShortcut(.leftArrow, modifiers: [])
                IconButton(systemName: "chevron.right", help: "Older") { if index + 1 < all.count { current = all[index + 1] } }.keyboardShortcut(.rightArrow, modifiers: [])
                IconButton(systemName: annotate ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle", help: "Annotate", tint: annotate ? Theme.accent : Theme.textDim) { annotate.toggle() }
                IconButton(systemName: "square.and.arrow.down", help: "Save to Photos") { save() }
                IconButton(systemName: "xmark", help: "Close") { dismiss() }
            }
            .padding(10).background(Theme.raised)
            ZStack {
                Color(Theme.terminalBg)
                if let image {
                    if annotate {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                            .overlay(CanvasRepresentable(canvas: canvas))
                    } else { ZoomableImage(image: image) }
                } else if let imageFailure {
                    ImageFailureView(message: imageFailure) { retry += 1 }
                } else { ProgressView() }
            }
            HStack(spacing: 8) {
                TextField("Feedback for the agent (optional)…", text: $note, axis: .vertical).lineLimit(1...4)
                    .padding(8).background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                Menu {
                    ForEach(app.agents.filter { $0.controllable && $0.isLive }) { a in Button("\(a.agentName): \(a.title)") { sendTo = a.id; send() } }
                } label: {
                    Label("Send to agent", systemImage: "paperplane").font(Theme.label).padding(.horizontal, 12).frame(height: 34)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(Theme.onAccent)
                }
                .disabled(app.agents.filter { $0.controllable && $0.isLive }.isEmpty)
            }
            .padding(10).background(Theme.raised)
            if let status { Text(status).font(Theme.caption).foregroundStyle(Theme.textDim).padding(.bottom, 6) }
        }
        .background(Theme.bg)
        .task(id: "\(shot.id)-\(shot.version ?? "")-\(retry)") {
            image = nil
            imageFailure = nil
            canvas.drawing = PKDrawing()
            do {
                let loaded = try await ImageCache.shared.load(client: app.client, request: shot.imageRequest(), retry: retry > 0)
                guard !Task.isCancelled else { return }
                image = loaded
            } catch {
                guard !Task.isCancelled else { return }
                imageFailure = ImageLoadError.message(error)
            }
        }
    }

    func annotatedPNG() -> String? {
        guard annotate, !canvas.drawing.bounds.isEmpty, let image else { return nil }
        let size = canvas.bounds.size
        let r = UIGraphicsImageRenderer(size: size)
        let out = r.image { _ in
            image.draw(in: AVMakeRect(aspectRatio: image.size, insideRect: CGRect(origin: .zero, size: size)))
            canvas.drawing.image(from: CGRect(origin: .zero, size: size), scale: 1).draw(at: .zero)
        }
        return out.pngData()?.base64EncodedString()
    }

    func send() {
        guard let to = sendTo else { return }
        var body: [String: Any] = ["agent": to, "text": note.isEmpty ? "Here is a screenshot to look at." : note]
        if let png = annotatedPNG() { body["annotatedPng"] = png }
        status = "Sending…"
        Task {
            do { _ = try await app.client.send("POST", "/api/screenshots/\(shot.id)/send", body, as: OK.self); status = "Sent to \(app.agent(to)?.agentName ?? "agent")."; note = "" }
            catch { status = error.localizedDescription }
        }
    }

    func save() {
        guard let image else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { s in
            guard s == .authorized || s == .limited else { return }
            PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: image) }
        }
        status = "Saved to Photos"
    }
}

struct CanvasRepresentable: UIViewRepresentable {
    let canvas: PKCanvasView
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.backgroundColor = .clear; canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: UIColor(red: 0.98, green: 0.36, blue: 0.36, alpha: 1), width: 6)
        return canvas
    }
    func updateUIView(_ v: PKCanvasView, context: Context) {}
}

/// Before/after: side by side, or overlaid with a drag slider.
struct CompareView: View {
    let a: Screenshot
    let b: Screenshot
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "slider"
    @State private var split: CGFloat = 0.5
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Compare").font(Theme.title)
                Text("\(a.name) → \(b.name)").font(Theme.caption).foregroundStyle(Theme.textDim).lineLimit(1)
                Spacer()
                Picker("", selection: $mode) { Text("Slider").tag("slider"); Text("Side by side").tag("side") }.pickerStyle(.segmented).frame(width: Device.isPhone ? 170 : 220)
                IconButton(systemName: "xmark", help: "Close") { dismiss() }
            }
            .padding(10).background(Theme.raised)
            GeometryReader { g in
                if mode == "side" {
                    HStack(spacing: 2) {
                        AuthImage(path: a.imageRequest().path, query: a.imageRequest().query).frame(maxWidth: .infinity)
                        AuthImage(path: b.imageRequest().path, query: b.imageRequest().query).frame(maxWidth: .infinity)
                    }
                } else {
                    RemoteImageContent(request: b.imageRequest()) { after in
                        RemoteImageContent(request: a.imageRequest()) { before in
                            ZStack(alignment: .leading) {
                                Image(uiImage: after).resizable().scaledToFit()
                                Image(uiImage: before).resizable().scaledToFit()
                                    .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * split) }
                                Rectangle().fill(Theme.accent).frame(width: 2).offset(x: g.size.width * split - 1)
                            }
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { v in split = min(1, max(0, v.location.x / g.size.width)) })
                        }
                    }
                }
            }
            .background(Color(Theme.terminalBg))
        }
    }
}

// MARK: - Live preview

struct PreviewPanel: View {
    @Environment(\.compactLayout) private var compact
    let projectId: String
    @Environment(AppModel.self) private var app
    @State private var sources: PreviewsResponse?
    @State private var selected: String?
    @State private var controller = PreviewController()
    @State private var width: CGFloat? = nil
    @State private var showConsole = false
    @State private var status: String?

    struct Source: Identifiable, Hashable { let id: String; let label: String; let url: URL; let kind: String }
    var all: [Source] {
        guard let s = sources else { return [] }
        var out: [Source] = []
        for l in s.local { if let u = URL(string: "mcpreview://\(l.port)/") { out.append(Source(id: "local-\(l.port)", label: "\(l.process ?? "server") :\(l.port)", url: u, kind: "Dev server") ) } }
        for p in s.`public` { if let u = URL(string: p.url) { out.append(Source(id: p.url, label: p.label, url: u, kind: "Public")) } }
        for st in s.`static` { if let u = URL(string: st.url) { out.append(Source(id: st.url, label: st.label, url: u, kind: "Static build")) } }
        return out
    }
    var current: Source? { all.first { $0.id == selected } ?? all.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                IconButton(systemName: "chevron.left", help: "Back", tint: controller.canGoBack ? Theme.textDim : Theme.textFaint.opacity(0.4)) { controller.goBack() }
                    .disabled(!controller.canGoBack)
                IconButton(systemName: "chevron.right", help: "Forward", tint: controller.canGoForward ? Theme.textDim : Theme.textFaint.opacity(0.4)) { controller.goForward() }
                    .disabled(!controller.canGoForward)
                Menu {
                    ForEach(all) { s in Button { selected = s.id } label: { Label("\(s.label) — \(s.kind)", systemImage: s.id == current?.id ? "checkmark" : "globe") } }
                    Button { Task { await load() } } label: { Label("Refresh sources", systemImage: "arrow.clockwise") }
                } label: { Label(current?.label ?? "No preview", systemImage: "safari").font(Theme.label).lineLimit(1) }
                if let k = current?.kind { Pill(text: k) }
                Spacer()
                Picker("", selection: Binding(get: { width ?? 0 }, set: { width = $0 == 0 ? nil : $0 })) {
                    Text("Fill").tag(CGFloat(0)); Text("Phone").tag(CGFloat(390)); Text("Tablet").tag(CGFloat(820)); Text("Desktop").tag(CGFloat(1280))
                }.pickerStyle(.segmented).frame(width: 240)
                if let target = app.agent(app.focusedAgent), target.controllable {
                    IconButton(systemName: "paperplane", help: "Capture & send screenshot to \(target.agentName)", tint: Theme.accent) { capture(sendTo: target) }
                }
                IconButton(systemName: "camera", help: "Capture preview screenshot") { capture(sendTo: nil) }
                IconButton(systemName: showConsole ? "terminal.fill" : "terminal", help: "Console") { showConsole.toggle() }
                IconButton(systemName: "arrow.clockwise", help: "Reload (⌘R)") { controller.reload() }.keyboardShortcut("r", modifiers: .command)
            }
            .padding(.horizontal, 10).scrollsWhenCompact(compact).frame(height: 38).background(Theme.raised)
            if let src = current {
                GeometryReader { g in
                    ZStack {
                        Theme.bg
                        PreviewWebView(url: src.url, controller: controller, needsCookie: src.kind == "Static build").id(src.id)
                            .frame(width: width.map { min($0, g.size.width) } ?? g.size.width)
                            .overlay { if let w = width { RoundedRectangle(cornerRadius: 0).stroke(Theme.lineStrong).frame(width: min(w, g.size.width)) } }
                    }
                }
                if let e = controller.error { Text(e).font(Theme.caption).foregroundStyle(Theme.red).padding(6) }
                if showConsole {
                    ScrollView { VStack(alignment: .leading, spacing: 2) { ForEach(Array(controller.console.enumerated()), id: \.offset) { _, l in Text(l).font(Theme.monoSmall).foregroundStyle(l.hasPrefix("error") ? Theme.red : l.hasPrefix("warn") ? Theme.yellow : Theme.textDim) } }.frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                        .frame(height: 160).background(Theme.bg)
                }
            } else {
                EmptyNote(icon: "safari", text: "Nothing to preview", detail: "Start a dev server inside the project (it appears here automatically), or build a web export. Native iOS apps need a Mac simulator and are not shown as web previews.")
            }
            if let status { Text(status).font(Theme.caption).foregroundStyle(Theme.textDim).padding(4) }
        }
        .task(id: projectId) { await load() }
    }

    func load() async { sources = try? await app.client.get("/api/projects/\(projectId)/previews", as: PreviewsResponse.self) }

    func capture(sendTo agent: Agent?) {
        Task {
            guard let img = await controller.snapshot(), let png = img.pngData() else { status = "Couldn't capture"; return }
            let name = "preview-\(Int(Date().timeIntervalSince1970)).png"
            do {
                if let agent {
                    let up = try await app.client.upload("/api/attachments", query: ["project": projectId, "name": name], data: png, as: [String: String].self)
                    if let p = up["path"] {
                        _ = try await app.client.send("POST", "/api/agents/\(agent.id.pathSegment)/send", ["text": "Current Live Browser screenshot (\(current?.label ?? "preview")):", "attachments": [["name": name, "path": p]]], as: OK.self)
                        status = "Sent screenshot to \(agent.agentName)."
                    }
                } else {
                    _ = try await app.client.upload("/api/screenshots", query: ["project": projectId, "name": name], data: png, as: Screenshot.self)
                    status = "Captured \(name)."
                }
            } catch { status = error.localizedDescription }
        }
    }
}

/// Segmented on wide layouts; a menu where four labelled segments won't fit.
struct VisualsPickerStyle: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact { content.pickerStyle(.menu).font(Theme.label) } else { content.pickerStyle(.segmented).frame(maxWidth: 560) }
    }
}
