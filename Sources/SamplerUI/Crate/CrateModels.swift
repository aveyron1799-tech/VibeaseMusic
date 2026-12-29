import AppKit
import Foundation
import Observation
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

    init(sections: [CrateSection]) {
        var flatSleeves: [RecordSleeve] = []
        var flatDividers: [Divider] = []
        for (order, section) in sections.enumerated() where !section.sleeves.isEmpty {
            flatDividers.append(Divider(id: section.id, title: section.title, sleeveIndex: flatSleeves.count, order: order))
            flatSleeves.append(contentsOf: section.sleeves)
        }
        self.sleeves = flatSleeves
        self.dividers = flatDividers
    }

    func index(of sleeveID: String) -> Int? {
        sleeves.firstIndex { $0.id == sleeveID }
    }

    func sleeve(at index: Int) -> RecordSleeve? {
        sleeves.indices.contains(index) ? sleeves[index] : nil
    }
}

/// Coarse UI state for the crate page. Per-frame animation values live inside AppKit views
/// rather than here, so scrolling and vinyl rotation never trigger SwiftUI diffs.
@MainActor
@Observable
final class CrateState {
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

    /// Pending deletion confirmation when samples are referenced by saved projects.
    var pendingDeleteAssets: [SampleAsset] = []
    var pendingDeleteProjects: [ProjectSummary] = []

    /// Programmatic navigation request consumed by `CrateBinNSView`.
    var scrollRequestToken = 0
    var scrollRequestIndex: Int?
    var scrollRequestAnimated = true

    /// Delta navigation request (e.g. MPK knob 1 or keyboard arrows).
    var stepRequestToken = 0
    var stepRequestDelta: Double = 0

    func requestJump(to index: Int, animated: Bool = true) {
        scrollRequestIndex = index
        scrollRequestAnimated = animated
        scrollRequestToken &+= 1
    }

    func requestStep(delta: Double) {
        stepRequestDelta = delta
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
        guard let value, value > 0 else { return "—" }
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

    static func uniqueTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.filter { seen.insert($0).inserted }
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
