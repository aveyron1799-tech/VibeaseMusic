import AppKit
import CryptoKit
import ImageIO
import SwiftUI

private final class MemoryImageStore: @unchecked Sendable {
    let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 128 * 1024 * 1024
    }
}

/// Two-tier (memory + disk) image cache with lock-free RAM hits,
/// in-flight request coalescing, and off-main-thread image pre-decoding.
actor ImageCache {
    static let shared = ImageCache()

    nonisolated private static let memoryStore = MemoryImageStore()
    private static let hexLower = Array("0123456789abcdef".utf8)
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    private let diskURL: URL
    private var inflight: [String: (epoch: UInt64, task: Task<NSImage?, Never>)] = [:]
    private var epoch: UInt64 = 0

    private static let diskLimitBytes = 300 * 1024 * 1024

    private static var diskDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.vibease.music/images", isDirectory: true)
    }

    private init() {
        diskURL = Self.diskDirectory
        try? FileManager.default.createDirectory(at: diskURL, withIntermediateDirectories: true)
    }

    /// Lock-free synchronous lookup for already-decoded in-memory images.
    nonisolated func memoryImage(for url: URL, maxPixel: Int? = nil) -> NSImage? {
        Self.memoryStore.cache.object(forKey: Self.memoryKey(for: url, maxPixel: maxPixel))
    }

    nonisolated private static func memoryKey(for url: URL, maxPixel: Int?) -> NSString {
        guard let maxPixel else { return url.absoluteString as NSString }
        return "\(url.absoluteString)#\(maxPixel)" as NSString
    }

    /// Trims the disk tier to `diskLimitBytes`, evicting least recently used files
    /// first (disk hits refresh the modification date periodically).
    nonisolated static func pruneDiskCacheInBackground() {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey, .isRegularFileKey]
            guard let files = try? fm.contentsOfDirectory(
                at: diskDirectory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { return }
            var entries: [(url: URL, date: Date, size: Int)] = []
            var total = 0
            for file in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                let size = values.totalFileAllocatedSize ?? 0
                total += size
                entries.append((file, values.contentModificationDate ?? .distantPast, size))
            }
            guard total > diskLimitBytes else { return }
            for entry in entries.sorted(by: { $0.date < $1.date }) {
                guard total > diskLimitBytes else { break }
                if (try? fm.removeItem(at: entry.url)) != nil { total -= entry.size }
            }
        }
    }

    /// - Parameter maxPixel: Decodes a large original at this pixel size so it maps
    ///   1:1 onto the display. `nil` keeps the source resolution.
    func image(for url: URL, maxPixel: Int? = nil) async -> NSImage? {
        let memKey = Self.memoryKey(for: url, maxPixel: maxPixel)
        if let cached = Self.memoryStore.cache.object(forKey: memKey) {
            return cached
        }
        let key = Self.cacheKey(for: url)
        let flightKey = memKey as String
        if let existing = inflight[flightKey] {
            return await existing.task.value
        }

        let startEpoch = epoch
        let diskBase = diskURL
        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            let fileURL = diskBase.appendingPathComponent(key)
            if let data = try? Data(contentsOf: fileURL),
               let image = Self.decodedImage(from: data, maxPixel: maxPixel) {
                // Only touch mtime when older than 6h so scrolling never spams SSD writes.
                if let attrs = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
                   let mtime = attrs.contentModificationDate,
                   Date().timeIntervalSince(mtime) > 21_600 {
                    Task.detached(priority: .background) {
                        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
                    }
                }
                return image
            }
            guard let (data, response) = try? await Self.session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let image = Self.decodedImage(from: data, maxPixel: maxPixel) else { return nil }
            try? data.write(to: fileURL, options: .atomic)
            return image
        }
        inflight[flightKey] = (startEpoch, task)
        let result = await task.value
        if inflight[flightKey]?.task == task {
            inflight[flightKey] = nil
        }
        if let result, epoch == startEpoch {
            Self.memoryStore.cache.setObject(
                result,
                forKey: memKey,
                cost: Int(result.size.width * result.size.height * 4)
            )
        }
        return result
    }

    func clearAll() {
        epoch &+= 1
        Self.memoryStore.cache.removeAllObjects()
        for entry in inflight.values {
            entry.task.cancel()
        }
        inflight.removeAll()
        let dir = diskURL
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    nonisolated private static func decodedImage(from data: Data, maxPixel: Int? = nil) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return NSImage(data: data) }
        let cgImage: CGImage?
        if let maxPixel {
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as [CFString: Any] as CFDictionary)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: true,
            ] as [CFString: Any] as CFDictionary)
        }
        guard let cgImage else { return NSImage(data: data) }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    nonisolated private static func cacheKey(for url: URL) -> String {
        let digest = Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
        var utf8: [UInt8] = []
        utf8.reserveCapacity(32)
        for byte in digest {
            utf8.append(hexLower[Int(byte >> 4)])
            utf8.append(hexLower[Int(byte & 0x0F)])
        }
        return String(decoding: utf8, as: UTF8.self)
    }
}

extension NSImage {
    /// Renders the image into a circle of the given point diameter.
    /// Useful where SwiftUI clipping is unreliable (menu labels, NSMenu items).
    func circularCropped(diameter: CGFloat) -> NSImage {
        let target = NSImage(size: NSSize(width: diameter, height: diameter))
        target.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: diameter, height: diameter)
        NSBezierPath(ovalIn: rect).addClip()
        // Aspect-fill the source into the circle.
        let sourceAspect = size.width / max(size.height, 1)
        var drawRect = rect
        if sourceAspect > 1 {
            drawRect.size.width = diameter * sourceAspect
            drawRect.origin.x = -(drawRect.width - diameter) / 2
        } else if sourceAspect < 1 {
            drawRect.size.height = diameter / sourceAspect
            drawRect.origin.y = -(drawRect.height - diameter) / 2
        }
        draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        target.unlockFocus()
        return target
    }
}

struct DefaultImagePlaceholder: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(0.5))
            Image(systemName: "music.note")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.quaternary)
        }
    }
}

/// AsyncImage replacement backed by `ImageCache`, with zero-frame RAM cache hits
/// and a smooth crossfade reveal only for asynchronous loads.
struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL?
    var animated: Bool = true
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: NSImage?
    @State private var loadedURL: URL?
    @State private var wasMemoryHit = false

    var body: some View {
        let memoryHit = url.flatMap { ImageCache.shared.memoryImage(for: $0) }
        let displayed = (loadedURL == url ? image : nil) ?? memoryHit

        ZStack {
            if displayed == nil {
                placeholder()
            }
            if let displayed {
                Image(nsImage: displayed)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition((animated && !wasMemoryHit && memoryHit == nil)
                                ? .opacity.animation(.easeIn(duration: 0.22))
                                : .identity)
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                loadedURL = nil
                wasMemoryHit = false
                return
            }
            if loadedURL == url, image != nil { return }
            if let hit = ImageCache.shared.memoryImage(for: url) {
                wasMemoryHit = true
                image = hit
                loadedURL = url
                return
            }
            wasMemoryHit = false
            let loaded = await ImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            // A failed load must clear the previous URL's image rather than keep showing it.
            image = loaded
            loadedURL = loaded == nil ? nil : url
        }
    }
}

extension CachedAsyncImage where Placeholder == DefaultImagePlaceholder {
    /// Default placeholder: a quiet neutral fill with a music note.
    init(url: URL?, animated: Bool = true) {
        self.init(url: url, animated: animated) {
            DefaultImagePlaceholder()
        }
    }
}
