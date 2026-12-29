import CoreFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SampleMeta {
    static let currentVersion = 1

    struct Document {
        var asset: SampleAsset
        var version: Int
    }

    enum MetaError: Error {
        case invalidObject
    }

    static func decode(_ data: Data) throws -> Document {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MetaError.invalidObject
        }
        let version = max((object["version"] as? NSNumber)?.intValue ?? currentVersion, 1)
        let assetData: Data
        if object["name"] == nil, let nested = object["asset"] as? [String: Any] {
            assetData = try JSONSerialization.data(withJSONObject: nested)
        } else {
            assetData = data
        }
        let asset = try JSONDecoder().decode(SampleAsset.self, from: assetData)
        return Document(asset: asset, version: version)
    }

    static func encode(_ asset: SampleAsset, preserving existing: Data?) throws -> Data {
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(asset)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw MetaError.invalidObject
        }
        var version = currentVersion
        if let existing,
           let previous = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
            if let previousVersion = (previous["version"] as? NSNumber)?.intValue {
                version = max(version, previousVersion)
            }
            for (key, value) in previous where key != "version" && key != "asset" && object[key] == nil {
                object[key] = value
            }
            if let nested = previous["asset"] as? [String: Any] {
                for (key, value) in nested where object[key] == nil {
                    object[key] = value
                }
            }
        }
        object["version"] = version
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }
}

enum CoverImage {
    static let maxPixelSize = 1000

    static func encodeJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let image: CGImage?
        if max(width, height) > maxPixelSize {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.86,
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

enum LibraryHash {
    static func hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

final class CoverAvailability: @unchecked Sendable {
    private let lock = NSLock()
    private var hashes: Set<String> = []

    func replace(_ newHashes: Set<String>) {
        lock.lock()
        hashes = newHashes
        lock.unlock()
    }

    func insert(_ hash: String) {
        lock.lock()
        hashes.insert(hash)
        lock.unlock()
    }

    func contains(_ hash: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hashes.contains(hash)
    }
}

enum Pinyin {
    struct Info: Sendable, Hashable {
        var initial: String
        var sortKey: String
    }

    static func info(for raw: String, charCache: inout [Character: String]) -> Info {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Info(initial: "#", sortKey: "") }
        var latin = ""
        latin.reserveCapacity(trimmed.count * 2)
        for character in trimmed {
            if character.isASCII {
                latin.append(character)
                continue
            }
            if let cached = charCache[character] {
                latin.append(cached)
                continue
            }
            let mutable = NSMutableString(string: String(character))
            CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            let transformed = (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
            charCache[character] = transformed
            latin.append(transformed)
        }
        let folded = latin.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let first = folded.first.map(String.init)?.uppercased() ?? "#"
        let isASCIILetter = first.unicodeScalars.count == 1
            && first.unicodeScalars.first.map { (65...90).contains($0.value) } == true
        return Info(initial: isASCIILetter ? first : "#", sortKey: folded)
    }

    static func warmUp() {
        var cache: [Character: String] = [:]
        _ = info(for: "中", charCache: &cache)
    }
}

enum TagMath {
    static func key(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    static func normalized(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(key(trimmed)).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func counts(in assets: [SampleAsset]) -> [TagCount] {
        var displays: [String: String] = [:]
        var counts: [String: Int] = [:]
        for asset in assets {
            for tag in normalized(asset.tags) {
                let tagKey = key(tag)
                if let existing = displays[tagKey] {
                    if tag < existing { displays[tagKey] = tag }
                } else {
                    displays[tagKey] = tag
                }
                counts[tagKey, default: 0] += 1
            }
        }
        return counts.map { tagKey, count in
            TagCount(name: displays[tagKey] ?? tagKey, count: count)
        }.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let lhsKey = key(lhs.name)
            let rhsKey = key(rhs.name)
            if lhsKey != rhsKey { return lhsKey < rhsKey }
            return lhs.name < rhs.name
        }
    }
}

enum StorageReason {
    static func readable(_ error: Error) -> String {
        if let error = error as? LibraryError, case .storageFailed(let reason) = error {
            return reason
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError:
                return String(localized: "磁盘空间不足")
            case NSFileWriteVolumeReadOnlyError:
                return String(localized: "磁盘为只读，无法写入")
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError:
                return String(localized: "没有写入权限")
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return String(localized: "文件不存在")
            case NSFileWriteFileExistsError:
                return String(localized: "文件已存在")
            default:
                break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ENOSPC:
                return String(localized: "磁盘空间不足")
            case EACCES, EPERM:
                return String(localized: "没有写入权限")
            case EROFS:
                return String(localized: "磁盘为只读，无法写入")
            case ENOENT:
                return String(localized: "文件不存在")
            case EEXIST:
                return String(localized: "文件已存在")
            default:
                break
            }
        }
        return String(localized: "磁盘写入失败")
    }
}

enum ExportNaming {
    static func filename(for asset: SampleAsset) -> String {
        var parts: [String] = [asset.name]
        let artist = asset.source.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty { parts.append(artist) }
        var details: [String] = []
        if let bpm = asset.bpm, bpm.isFinite, bpm > 0 {
            let rounded = (bpm * 10).rounded() / 10
            let value = rounded == rounded.rounded()
                ? String(Int(rounded))
                : String(format: "%.1f", rounded)
            details.append("\(value) BPM")
        }
        if let key = asset.key {
            details.append(key.name)
        }
        if !details.isEmpty { parts.append(details.joined(separator: " ")) }
        let joined = parts.joined(separator: " - ")
        return sanitize(joined)
    }

    static func sanitize(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if forbidden.contains(scalar) {
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var result = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix(".") { result.removeFirst() }
        while result.hasSuffix(".") { result.removeLast() }
        if result.isEmpty { result = String(localized: "采样") }
        let maxBytes = 180
        if result.utf8.count > maxBytes {
            var truncated = ""
            var used = 0
            for character in result {
                let count = String(character).utf8.count
                if used + count > maxBytes { break }
                truncated.append(character)
                used += count
            }
            result = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isEmpty { result = String(localized: "采样") }
        }
        return result
    }
}

extension Range where Bound == Int {
    func clampedRange(to limits: Range<Int>) -> Range<Int> {
        let lower = Swift.min(Swift.max(self.lowerBound, limits.lowerBound), limits.upperBound)
        let upper = Swift.min(Swift.max(self.upperBound, lower), limits.upperBound)
        return lower..<upper
    }
}

func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
    Swift.min(Swift.max(value, lower), upper)
}
