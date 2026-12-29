import AppKit
import Foundation
import Observation
import QuartzCore
import SamplerCore
import SwiftUI

enum CrateViewMode: String, CaseIterable, Hashable {
    case crate
    case list
}

enum CrateListColumn: String, CaseIterable, Hashable {
    case name
    case source
    case artist
    case duration
    case bpm
    case key
    case uses
}

/// Flattened snapshot of `SampleLibrary.crate` for O(1) sleeve lookup and divider placement.
struct CrateSnapshot: Equatable {
    struct Divider: Equatable, Identifiable {
        let id: String
        let title: String
        let sleeveIndex: Int
        let order: Int
    }

    let sleeves: [RecordSleeve]
    let dividers: [Divider]
    let indexByID: [String: Int]
    let totalSampleCount: Int

    init(sections: [CrateSection]) {
        var flatSleeves: [RecordSleeve] = []
        var flatDividers: [Divider] = []
        var indexMap: [String: Int] = [:]
        var sampleCount = 0
        for (order, section) in sections.enumerated() where !section.sleeves.isEmpty {
            flatDividers.append(Divider(id: section.id, title: section.title, sleeveIndex: flatSleeves.count, order: order))
            for sleeve in section.sleeves {
                indexMap[sleeve.id] = flatSleeves.count
                flatSleeves.append(sleeve)
                sampleCount += sleeve.assets.count
            }
        }
        self.sleeves = flatSleeves
        self.dividers = flatDividers
        self.indexByID = indexMap
        self.totalSampleCount = sampleCount
    }

    func index(of sleeveID: String) -> Int? {
        indexByID[sleeveID]
    }

    func sleeve(at index: Int) -> RecordSleeve? {
        sleeves.indices.contains(index) ? sleeves[index] : nil
    }

    func sleeve(id: String) -> RecordSleeve? {
        guard let idx = indexByID[id] else { return nil }
        return sleeves[idx]
    }
}

/// One row in the compact crate list table, shared between `CrateListView` and keyboard navigation.
struct CrateListRowEntry: Identifiable {
    let id: UUID
    let asset: SampleAsset
    let sleeve: RecordSleeve
}

/// Strict-weak-ordering comparator shared by `CrateListView` and `CrateView.moveTrackSelection`.
enum CrateListSorting {
    @MainActor
    static func sortedRows(
        from snapshot: CrateSnapshot,
        library: SampleLibrary,
        column: CrateListColumn,
        ascending: Bool
    ) -> [CrateListRowEntry] {
        var rows: [CrateListRowEntry] = []
        rows.reserveCapacity(snapshot.totalSampleCount)
        for sleeve in snapshot.sleeves {
            for asset in sleeve.assets {
                let live = library.asset(asset.id) ?? asset
                rows.append(CrateListRowEntry(id: live.id, asset: live, sleeve: sleeve))
            }
        }
        rows.sort { compare($0.asset, $1.asset, column: column, ascending: ascending) }
        return rows
    }

    static func compare(
        _ a: SampleAsset,
        _ b: SampleAsset,
        column: CrateListColumn,
        ascending: Bool
    ) -> Bool {
        let primary: ComparisonResult
        switch column {
        case .name:
            primary = a.name.localizedStandardCompare(b.name)
        case .source:
            primary = a.source.title.localizedStandardCompare(b.source.title)
        case .artist:
            let artistA = a.source.artist.isEmpty ? CrateFormatters.kindTitle(a.source.kind) : a.source.artist
            let artistB = b.source.artist.isEmpty ? CrateFormatters.kindTitle(b.source.kind) : b.source.artist
            primary = artistA.localizedStandardCompare(artistB)
        case .duration:
            if a.duration != b.duration {
                primary = a.duration < b.duration ? .orderedAscending : .orderedDescending
            } else {
                primary = .orderedSame
            }
        case .bpm:
            let bpmA = a.bpm.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let bpmB = b.bpm.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            switch (bpmA, bpmB) {
            case (nil, nil):
                primary = .orderedSame
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case let (va?, vb?):
                if va != vb {
                    primary = va < vb ? .orderedAscending : .orderedDescending
                } else {
                    primary = .orderedSame
                }
            }
        case .key:
            switch (a.key, b.key) {
            case (nil, nil):
                primary = .orderedSame
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case let (ka?, kb?):
                let ta = (ka.camelotNumber, ka.isMinor ? 0 : 1)
                let tb = (kb.camelotNumber, kb.isMinor ? 0 : 1)
                if ta != tb {
                    primary = ta < tb ? .orderedAscending : .orderedDescending
                } else {
                    primary = .orderedSame
                }
            }
        case .uses:
            if a.useCount != b.useCount {
                primary = a.useCount < b.useCount ? .orderedAscending : .orderedDescending
            } else {
                primary = .orderedSame
            }
        }

        if primary != .orderedSame {
            return ascending ? (primary == .orderedAscending) : (primary == .orderedDescending)
        }
        if a.createdAt != b.createdAt {
            return a.createdAt > b.createdAt
        }
        return a.id.uuidString < b.id.uuidString
    }
}

/// Shared sample actions between `BackCoverTrackListView` and `CrateListView`.
@MainActor
enum CrateSampleActions {
    static func hasMultipleSlices(_ asset: SampleAsset) -> Bool {
        asset.sliceRanges.count > 1
    }

    static func assign(_ asset: SampleAsset, whole: Bool, in session: SamplerSession) {
        let totalSlices = asset.sliceRanges.count
        if !whole && totalSlices > 1 {
            let placed = session.assignSlices(of: asset, startingAt: session.selectedPad)
            if totalSlices > placed {
                session.post(.info, String(localized: "打击垫只放得下前 \(placed) 个切片（共 \(totalSlices) 个）"))
            } else {
                session.post(.success, String(localized: "已将 \(placed) 个切片铺到打击垫"))
            }
        } else {
            session.assign(asset, to: session.selectedPad)
            let bank = SamplerConstants.bankNames[session.selectedPad / SamplerConstants.padsPerBank]
            let padNum = session.selectedPad % SamplerConstants.padsPerBank + 1
            session.post(.success, String(localized: "已放入打击垫 \(bank)\(padNum)"))
        }
    }

    static func openInDeck(_ asset: SampleAsset, audition: CrateAuditionController, in session: SamplerSession) {
        audition.stopAndRestore(in: session)
        session.openInDeck(asset)
        session.page = .workbench
    }

    static func revealInFinder(_ asset: SampleAsset, in session: SamplerSession) {
        let url = session.library.audioURL(for: asset.id)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            session.post(.info, String(localized: "预览采样仅存在于内存中，无本地文件"))
        }
    }
}

/// Weak proxy breaking the `NSView -> CADisplayLink -> target(NSView)` retain cycle
/// while forwarding the `CADisplayLink` instance for accurate frame timestamps.
final class CrateDisplayLinkTarget: NSObject {
    private let onTick: @MainActor (CADisplayLink) -> Void

    init(onTick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.onTick = onTick
        super.init()
    }

    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            onTick(link)
        }
    }
}

/// Coarse UI state for the crate page. Per-frame animation values live inside AppKit views
/// rather than here, so scrolling and vinyl rotation never trigger SwiftUI diffs.
@MainActor
@Observable
final class CrateState {
    var snapshot: CrateSnapshot
    var viewMode: CrateViewMode = .crate
    var focusedSleeveID: String?
    var pulledSleeveID: String?
    var selectedAssetID: UUID?
    var auditioningAssetID: UUID?
    var isAuditionPlaying = false

    /// Keeps `query.compatibleKey` tracking the selected pad while the toggle is active.
    var matchSelectedPadKey = false
    var isImportDropTargeted = false

    var listSortColumn: CrateListColumn = .source
    var listSortAscending = true

    /// Pending deletion confirmation when samples are referenced by saved or active projects.
    var pendingDeleteAssets: [SampleAsset] = []
    var pendingDeleteProjects: [ProjectSummary] = []

    /// Programmatic navigation request consumed by `CrateBinNSView`.
    var scrollRequestToken = 0
    var scrollRequestIndex: Int?
    var scrollRequestAnimated = true

    /// Cumulative delta navigation request (e.g. MPK knob 1 or keyboard arrows) so rapid
    /// unconsumed steps within a single frame are never lost.
    var stepRequestToken = 0
    var stepCumulativeDelta: Double = 0

    @ObservationIgnored var mpkKnobAccumulator: Double = 0
    @ObservationIgnored var didClaimInitialFocus = false
    @ObservationIgnored weak var hostWindow: NSWindow?
    @ObservationIgnored var crateControlToken: UUID?
    @ObservationIgnored var keyMonitor: Any?
    @ObservationIgnored var windowCloseObserver: NSObjectProtocol?

    init(initialSnapshot: CrateSnapshot = CrateSnapshot(sections: [])) {
        self.snapshot = initialSnapshot
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
        }
    }

    func requestJump(to index: Int, animated: Bool = true) {
        scrollRequestIndex = index
        scrollRequestAnimated = animated
        scrollRequestToken &+= 1
    }

    func requestStep(delta: Double) {
        stepCumulativeDelta += delta
        stepRequestToken &+= 1
    }
}

/// Stable 64-bit FNV-1a hash so procedural artless sleeves and catalog codes never shift across launches.
enum CrateHash {
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x00000100000001b3
        }
        return hash
    }

    static func unit(_ seed: UInt64, salt: UInt64 = 0) -> Double {
        var x = seed ^ (salt &* 0x9E37_79B9_7F4A_7C15)
        x ^= x >> 30
        x &*= 0xbf58476d1ce4e5b9
        x ^= x >> 27
        x &*= 0x94d049bb133111eb
        x ^= x >> 31
        return Double(x & 0x001F_FFFF_FFFF_FFFF) / Double(0x0020_0000_0000_0000)
    }

    static func catalogCode(for source: SourceInfo) -> String {
        let h = fnv1a(source.sleeveKey)
        let num = Int(h % 899) + 101
        switch source.kind {
        case .song: return String(format: "VB-%03d", num)
        case .imported: return String(format: "WL-%03d", num)
        case .recorded: return String(format: "AC-%03d", num)
        case .factory: return String(format: "VS-%02d", (num % 16) + 1)
        }
    }
}

enum CrateFormatters {
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        if seconds < 10 {
            return String(format: "%.1f s", seconds)
        }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func sourceOffset(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func bpm(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", rounded)
    }

    static func keyPair(_ key: MusicalKey?) -> String {
        guard let key else { return "—" }
        return "\(key.camelot) \(key.name)"
    }

    /// Numbers tracks like sides of a vinyl LP: A1..An, B1..Bn.
    static func trackNumber(index: Int, total: Int) -> String {
        if total <= 4 {
            return "A\(index + 1)"
        }
        let sideASize = min(max((total + 1) / 2, 4), 8)
        if index < sideASize {
            return "A\(index + 1)"
        }
        let bIndex = index - sideASize
        if bIndex < 8 {
            return "B\(bIndex + 1)"
        }
        let cIndex = bIndex - 8
        return "C\(cIndex + 1)"
    }

    static func sortTitle(_ sort: CrateSort) -> String {
        switch sort {
        case .recent: return String(localized: "最近")
        case .artist: return String(localized: "歌手")
        case .bpm: return String(localized: "BPM")
        case .key: return String(localized: "调性")
        case .title: return String(localized: "歌名")
        }
    }

    static func kindTitle(_ kind: SourceInfo.Kind) -> String {
        switch kind {
        case .song: return String(localized: "歌曲")
        case .imported: return String(localized: "导入文件")
        case .recorded: return String(localized: "麦克风录音")
        case .factory: return String(localized: "出厂鼓组")
        }
    }

    /// Matches `SamplerCore.TagMath.key` folding so UI duplicate checks stay consistent with the library.
    static func tagKey(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    static func uniqueTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = tagKey(trimmed)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    static func sleeveSubtitle(_ source: SourceInfo) -> String {
        switch source.kind {
        case .song:
            if !source.artist.isEmpty && !source.album.isEmpty && source.album != source.title {
                return "\(source.artist) · \(source.album)"
            }
            return source.artist.isEmpty ? source.album : source.artist
        case .imported:
            return source.originalFileName ?? String(localized: "白标唱片 · 导入文件")
        case .recorded:
            return String(localized: "醋酸样盘 · 麦克风录音")
        case .factory:
            return String(localized: "VS-16 出厂鼓组")
        }
    }
}
