import SwiftUI
import UIKit
import CryptoKit
import ImageIO

struct ImageRequest: Hashable {
    let path: String
    var query: [String: String?] = [:]
}

extension TimelineEvent {
    var imageCommand: String? {
        guard let session, let ref = detail?["commandRef"]?.string else { return nil }
        return "\(session):\(ref)"
    }

    func imageRequest(width: Int? = nil) -> ImageRequest? {
        var query: [String: String?] = [:]
        if let width { query["w"] = String(width) }
        if let version = detail?["version"]?.string { query["v"] = version }
        if let screenshot = detail?["id"]?.int {
            return ImageRequest(path: "/api/screenshots/\(screenshot)/image", query: query)
        }
        guard kind == "agent.image", let id else { return nil }
        return ImageRequest(path: "/api/images/events/\(id)", query: query)
    }
}

enum ImageLoadError: LocalizedError {
    case unreadable, timeout

    var errorDescription: String? {
        switch self {
        case .unreadable: "This image is incomplete or could not be decoded."
        case .timeout: "The image download timed out."
        }
    }

    static func message(_ error: Error) -> String {
        if let urlError = error as? URLError {
            if urlError.code == .timedOut { return ImageLoadError.timeout.localizedDescription }
            return "The image server could not be reached."
        }
        return error.localizedDescription
    }
}

@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<UIImage, Error>] = [:]
    private var generation = 0
    private var bytesSinceTrim = 0
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AgentImages", isDirectory: true)

    init() {
        memory.countLimit = 100
        memory.totalCostLimit = 128 * 1024 * 1024
    }

    func load(client: GatewayClient, request: ImageRequest, retry: Bool = false) async throws -> UIImage {
        let url = client.url(request.path, request.query)
        let identity = "\(client.token ?? "")\n\(url.absoluteString)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        if let image = memory.object(forKey: key as NSString) { return image }
        if let task = inflight[key] { return try await task.value }
        let currentGeneration = generation
        let file = directory.appendingPathComponent(key)
        let task = Task<UIImage, Error> {
            // Validate cached bytes too. A corrupt entry is removed before fetching again.
            if FileManager.default.fileExists(atPath: file.path) {
                if let image = await Self.decode(file) {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                    return image
                }
                try? FileManager.default.removeItem(at: file)
            }
            var last: Error = ImageLoadError.unreadable
            for delay in [0, 500, 1400] {
                try Task.checkCancellation()
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                do {
                    let downloaded = try await client.downloadImage(request, reload: retry || delay > 0)
                    defer { try? FileManager.default.removeItem(at: downloaded) }
                    guard let image = await Self.decode(downloaded) else { throw ImageLoadError.unreadable }
                    try Task.checkCancellation()
                    if generation == currentGeneration {
                        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        var folder = directory
                        var values = URLResourceValues()
                        values.isExcludedFromBackup = true
                        try? folder.setResourceValues(values)
                        try? FileManager.default.moveItem(at: downloaded, to: file)
                        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                               ofItemAtPath: file.path)
                        bytesSinceTrim += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        if bytesSinceTrim >= 32 * 1024 * 1024 {
                            bytesSinceTrim = 0
                            trimDiskCache()
                        }
                    }
                    return image
                } catch {
                    last = error
                    if let gateway = error as? GatewayError,
                       ![404, 408, 422, 425, 429, 500, 502, 503, 504].contains(gateway.status) { break }
                }
            }
            throw last
        }
        inflight[key] = task
        defer { if generation == currentGeneration { inflight[key] = nil } }
        let image = try await task.value
        if generation == currentGeneration {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    // Decode away from the UI thread, retain aspect ratio, and keep enough
    // resolution to zoom into long contact sheets. The file stays full size.
    private nonisolated static func decode(_ file: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  CGImageSourceGetStatus(source) == .statusComplete,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Double,
                  let height = properties[kCGImagePropertyPixelHeight] as? Double,
                  width > 0, height > 0 else { return nil }
            let scale = min(1, sqrt(20_000_000 / (width * height)), 8192 / max(width, height))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(max(width, height) * scale))
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
        }.value
    }

    private func trimDiskCache() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = files.compactMap { file -> (file: URL, modified: Date, size: Int)? in
            guard let values = try? file.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, size)
        }.sorted { $0.modified < $1.modified }
        var size = entries.reduce(0) { $0 + $1.size }
        for entry in entries where size > 768 * 1024 * 1024 {
            if (try? FileManager.default.removeItem(at: entry.file)) != nil { size -= entry.size }
        }
    }

    func clear() {
        generation += 1
        inflight.values.forEach { $0.cancel() }
        inflight.removeAll()
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("images"))
        }
    }
}

struct ImageFailureView: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 5) {
            Label(message, systemImage: "photo.badge.exclamationmark")
                .font(Theme.caption)
                .foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            if let retry {
                Button("Retry", action: retry)
                    .font(Theme.caption)
                    .buttonStyle(.bordered)
            }
        }
        .padding(8)
    }
}

struct RemoteImageContent<Content: View>: View {
    @Environment(AppModel.self) private var app
    let request: ImageRequest
    var showsRetry = true
    @ViewBuilder let content: (UIImage) -> Content
    private struct LoadID: Hashable {
        let request: ImageRequest
        let server: URL
        let retry: Int
    }

    @State private var displayed: ImageRequest?
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if displayed == request, let image { content(image) }
            else if displayed == request, let failure {
                if showsRetry { ImageFailureView(message: failure) { retry += 1 } }
                else { Image(systemName: "photo.badge.exclamationmark").accessibilityLabel(Text(failure)) }
            }
            else { ProgressView().controlSize(.small) }
        }
        .task(id: LoadID(request: request, server: app.client.base, retry: retry)) {
            displayed = request
            image = nil
            failure = nil
            do {
                let loaded = try await ImageCache.shared.load(client: app.client, request: request, retry: retry > 0)
                guard !Task.isCancelled else { return }
                image = loaded
            } catch {
                guard !Task.isCancelled else { return }
                failure = ImageLoadError.message(error)
            }
        }
    }
}

struct AuthImage: View {
    let path: String
    var query: [String: String?] = [:]
    var contentMode: ContentMode = .fit
    var onOpen: (() -> Void)? = nil

    var body: some View {
        RemoteImageContent(request: ImageRequest(path: path, query: query)) { image in
            if let onOpen {
                Button(action: onOpen) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                }
                .buttonStyle(.plain)
            } else {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            }
        }
    }
}
