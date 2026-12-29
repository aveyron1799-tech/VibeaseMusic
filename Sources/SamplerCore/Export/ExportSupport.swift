import Foundation

struct ExportRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func unitDouble() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }
}

struct ExportOccurrence {
    var patternSlot: Int
    var startTick: Int
    var mutedPads: Set<Int>
}

struct ExportPlan {
    var patterns: [Pattern]
    var occurrences: [ExportOccurrence]
    var totalTicks: Int
}

enum ExportPlanBuilder {
    static let seed: UInt64 = 0x5653_3136_4558_5054

    static func build(_ project: SamplerProject, range: ExportRequest.Range) throws -> ExportPlan {
        guard project.bpm.isFinite, SamplerConstants.bpmRange.contains(project.bpm) else {
            throw ExportError.nothingToRender
        }
        let patterns = Array(resolvedPatterns(project).prefix(SamplerConstants.maxPatterns))
        switch range {
        case .pattern(let id, let loops):
            guard let slot = project.patternIndex(id), loops > 0, loops <= Int(UInt32.max),
                  let pattern = patterns.indices.contains(slot) ? patterns[slot] : nil,
                  pattern.lengthTicks > 0 else {
                throw ExportError.nothingToRender
            }
            let (total, overflow) = pattern.lengthTicks.multipliedReportingOverflow(by: loops)
            guard !overflow, total > 0 else { throw ExportError.nothingToRender }
            let occurrences = (0..<loops).map {
                ExportOccurrence(patternSlot: slot, startTick: $0 * pattern.lengthTicks, mutedPads: [])
            }
            return ExportPlan(patterns: patterns, occurrences: occurrences, totalTicks: total)
        case .song:
            var occurrences: [ExportOccurrence] = []
            var cursor = 0
            for section in project.arrangement {
                guard let slot = project.patternIndex(section.patternID),
                      patterns.indices.contains(slot),
                      patterns[slot].lengthTicks > 0 else { continue }
                let repeats = max(section.repeats, 1)
                let patternLength = patterns[slot].lengthTicks
                for repeatIndex in 0..<repeats {
                    let (offset, offsetOverflow) = repeatIndex.multipliedReportingOverflow(by: patternLength)
                    guard !offsetOverflow else { throw ExportError.nothingToRender }
                    let (start, overflow) = cursor.addingReportingOverflow(offset)
                    guard !overflow else { throw ExportError.nothingToRender }
                    occurrences.append(ExportOccurrence(
                        patternSlot: slot, startTick: start, mutedPads: section.mutedPads
                    ))
                }
                let (sectionLength, lengthOverflow) = repeats.multipliedReportingOverflow(by: patternLength)
                guard !lengthOverflow else { throw ExportError.nothingToRender }
                let (next, overflow) = cursor.addingReportingOverflow(sectionLength)
                guard !overflow else { throw ExportError.nothingToRender }
                cursor = next
            }
            guard cursor > 0, !occurrences.isEmpty else { throw ExportError.nothingToRender }
            return ExportPlan(patterns: patterns, occurrences: occurrences, totalTicks: cursor)
        }
    }

    static func resolvedPatterns(_ project: SamplerProject) -> [Pattern] {
        var result = project.patterns
        for slot in result.indices {
            var random = ExportRandom(seed: seed ^ (UInt64(slot + 1) &* 0x9E37_79B9_7F4A_7C15))
            for index in result[slot].events.indices {
                let probability = result[slot].events[index].probability
                if !probability.isFinite || probability <= 0 {
                    result[slot].events[index].probability = 0
                } else if probability >= 1 {
                    result[slot].events[index].probability = 1
                } else {
                    result[slot].events[index].probability = random.unitDouble() < probability ? 1 : 0
                }
            }
        }
        return result
    }

    static func swungTick(_ tick: Int, swing: Double) -> Int {
        guard tick >= 0 else { return tick }
        let clamped = min(max(swing.isFinite ? swing : 0.5, SamplerConstants.swingRange.lowerBound),
                          SamplerConstants.swingRange.upperBound)
        // Matches SamplerDSP piecewise-linear swing inside each 8th-note pair (480 ticks):
        // [0..240] stretches to [0..swing*480], [240..480] compresses to [swing*480..480].
        let pair = SamplerConstants.ppq / 2
        let half = pair / 2
        let base = (tick / pair) * pair
        let rem = Double(tick % pair)
        let mid = clamped * Double(pair)
        let mapped: Double
        if rem <= Double(half) {
            mapped = rem * (mid / Double(half))
        } else {
            mapped = mid + (rem - Double(half)) * ((Double(pair) - mid) / Double(half))
        }
        return base + Int(mapped.rounded())
    }
}

enum ExportFileNames {
    static func component(_ raw: String, fallback: String, maxCharacters: Int = 80) -> String {
        let normalized = raw.precomposedStringWithCanonicalMapping
        var cleaned = ""
        var previousWasSpace = false
        for scalar in normalized.unicodeScalars {
            if scalar.value < 32 || scalar.value == 127 { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                cleaned.append("-")
                previousWasSpace = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousWasSpace {
                    cleaned.append(" ")
                    previousWasSpace = true
                }
            } else {
                cleaned.append(Character(scalar))
                previousWasSpace = false
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ."))

        var truncated = ""
        var byteCount = 0
        for character in cleaned {
            let bytes = character.utf8.count
            if truncated.count >= maxCharacters || byteCount + bytes > 200 { break }
            truncated.append(character)
            byteCount += bytes
        }
        truncated = truncated.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let value = truncated.isEmpty ? fallback : truncated
        let fallbackTruncated = String(fallback.prefix(maxCharacters))
        return value.isEmpty ? fallbackTruncated : value
    }

    static func uniqueFolder(base: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    static func uniqueFileName(base: String, extension ext: String, used: inout Set<String>) -> String {
        var candidate = "\(base).\(ext)"
        var suffix = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(base) \(suffix).\(ext)"
            suffix += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}
