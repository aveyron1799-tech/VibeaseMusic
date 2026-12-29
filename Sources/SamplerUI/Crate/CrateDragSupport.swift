import AppKit
import SamplerCore
import SwiftUI
import UniformTypeIdentifiers

/// Tracks active drags that started inside the crate so our own import drop zone ignores them.
@MainActor
enum CrateDragCoordinator {
    static var isInternalDragActive = false
}

/// Builds the AppKit pasteboard item & drag image for dragging a sample out of the crate
/// onto pads inside this window OR into Finder / Ableton / Logic.
@MainActor
enum CrateDragFactory {
    static func makeDraggingItem(
        asset: SampleAsset,
        session: SamplerSession,
        originInView: CGPoint,
        thumbnail: CGImage? = nil
    ) -> NSDraggingItem {
        let item = NSPasteboardItem()
        item.setString(asset.id.uuidString, forType: SamplerPasteboard.sample)
        if let exportedURL = try? session.library.exportedFile(for: asset.id) {
            item.setString(exportedURL.absoluteString, forType: .fileURL)
        }
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        let image = dragPreviewImage(asset: asset, thumbnail: thumbnail)
        let size = image.size
        let frame = NSRect(x: originInView.x - size.width * 0.5, y: originInView.y - size.height * 0.5,
                           width: size.width, height: size.height)
        dragItem.setDraggingFrame(frame, contents: image)
        return dragItem
    }

    static func dragPreviewImage(asset: SampleAsset, thumbnail: CGImage?) -> NSImage {
        let size = NSSize(width: 214, height: 46)
        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            NSColor(hex: 0x262321).withAlphaComponent(0.96).setFill()
            path.fill()
            NSColor(hex: 0xF2A65A).withAlphaComponent(0.75).setStroke()
            path.lineWidth = 1
            path.stroke()

            let thumbRect = NSRect(x: 6, y: 6, width: 34, height: 34)
            let thumbClip = NSBezierPath(roundedRect: thumbRect, xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            thumbClip.addClip()
            if let thumbnail {
                NSImage(cgImage: thumbnail, size: thumbRect.size).draw(in: thumbRect)
            } else {
                NSColor(hex: 0x141211).setFill()
                thumbRect.fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            let nameStyle = NSMutableParagraphStyle()
            nameStyle.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: asset.name, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xEFEAE1),
                .paragraphStyle: nameStyle,
            ]).draw(in: NSRect(x: 48, y: 22, width: 158, height: 18))

            let meta = [CrateFormatters.duration(asset.duration),
                        asset.bpm.map { "\(CrateFormatters.bpm($0)) BPM" },
                        asset.key?.camelot].compactMap { $0 }.joined(separator: " · ")
            NSAttributedString(string: meta, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.65),
                .paragraphStyle: nameStyle,
            ]).draw(in: NSRect(x: 48, y: 6, width: 158, height: 15))
            return true
        }
    }
}

/// Transparent AppKit mouse/drag layer placed over a track row or list row so clicks,
/// double-clicks (rename), and real AppKit `NSDraggingSession` drags work cleanly.
struct CrateRowDragOverlay: NSViewRepresentable {
    let session: SamplerSession
    let asset: SampleAsset
    var thumbnail: CGImage?
    let onClick: () -> Void
    let onDoubleClick: () -> Void

    final class OverlayView: NSView, NSDraggingSource {
        var config: CrateRowDragOverlay
        private var downPoint: NSPoint?
        private var didDrag = false

        init(_ config: CrateRowDragOverlay) {
            self.config = config
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if let window, window.firstResponder is NSText {
                window.makeFirstResponder(nil)
            }
            didDrag = false
            downPoint = convert(event.locationInWindow, from: nil)
            if event.clickCount == 2 {
                config.onDoubleClick()
            } else {
                config.onClick()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didDrag, let start = downPoint else { return }
            let now = convert(event.locationInWindow, from: nil)
            guard hypot(now.x - start.x, now.y - start.y) >= 4 else { return }
            didDrag = true
            CrateDragCoordinator.isInternalDragActive = true
            let dragItem = CrateDragFactory.makeDraggingItem(
                asset: config.asset,
                session: config.session,
                originInView: now,
                thumbnail: config.thumbnail
            )
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            downPoint = nil
            didDrag = false
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            CrateDragCoordinator.isInternalDragActive = false
        }
    }

    func makeNSView(context: Context) -> OverlayView { OverlayView(self) }
    func updateNSView(_ view: OverlayView, context: Context) { view.config = self }
}

/// SwiftUI DropDelegate for dropping external audio files or folders anywhere onto the crate.
@MainActor
struct CrateImportDropDelegate: DropDelegate {
    let isTargeted: (Bool) -> Void
    let onImport: ([URL]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard !CrateDragCoordinator.isInternalDragActive else { return false }
        return info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard !CrateDragCoordinator.isInternalDragActive else { return }
        isTargeted(true)
    }

    func dropExited(info: DropInfo) {
        isTargeted(false)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted(false)
        guard !CrateDragCoordinator.isInternalDragActive else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        Task {
            var roots: [URL] = []
            for provider in providers {
                if let url = await Self.loadURL(from: provider) {
                    roots.append(url)
                }
            }
            let expanded = await Task.detached(priority: .userInitiated) {
                Self.expandFolders(roots)
            }.value
            await MainActor.run {
                onImport(expanded)
            }
        }
        return true
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    private nonisolated static func expandFolders(_ urls: [URL]) -> [URL] {
        var collected: [URL] = []
        var seen = Set<String>()
        let fm = FileManager.default

        func appendIfValid(_ candidate: URL) {
            let standardized = candidate.standardizedFileURL
            guard (try? standardized.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  AudioFiles.canImport(standardized),
                  seen.insert(standardized.path).inserted else { return }
            collected.append(standardized)
        }

        for url in urls {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir {
                appendIfValid(url)
                continue
            }
            if let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                for case let fileURL as URL in enumerator {
                    appendIfValid(fileURL)
                }
            }
        }
        collected.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return collected
    }
}
