import Foundation

struct CrateCache {
    struct AssetInfo {
        var artistRaw: String
        var titleRaw: String
    }

    private var assets: [UUID: AssetInfo] = [:]
    private var searchTexts: [UUID: String] = [:]
    private var tagKeys: [UUID: Set<String>] = [:]
    private var pinyin: [String: Pinyin.Info] = [:]
    private var charCache: [Character: String] = [:]

    mutating func invalidate(_ id: UUID) {
        assets.removeValue(forKey: id)
        searchTexts.removeValue(forKey: id)
        tagKeys.removeValue(forKey: id)
    }

    mutating func invalidateAll() {
        assets.removeAll(keepingCapacity: true)
        searchTexts.removeAll(keepingCapacity: true)
        tagKeys.removeAll(keepingCapacity: true)
    }

    mutating func info(for asset: SampleAsset) -> AssetInfo {
        if let cached = assets[asset.id] {
            return cached
        }
        let artistRaw = asset.source.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceTitle = asset.source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleRaw = sourceTitle.isEmpty ? asset.name : sourceTitle
        let info = AssetInfo(artistRaw: artistRaw, titleRaw: titleRaw)
        assets[asset.id] = info
        return info
    }

    mutating func searchText(for asset: SampleAsset) -> String {
        if let cached = searchTexts[asset.id] { return cached }
        let fields = [asset.name, asset.source.title, asset.source.artist, asset.source.album, asset.note]
            + asset.tags
        let folded = fields.joined(separator: "\n")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        searchTexts[asset.id] = folded
        return folded
    }

    mutating func tagKeys(for asset: SampleAsset) -> Set<String> {
        if let cached = tagKeys[asset.id] { return cached }
        let keys = Set(asset.tags.map(TagMath.key).filter { !$0.isEmpty })
        tagKeys[asset.id] = keys
        return keys
    }

    mutating func pinyinInfo(_ raw: String) -> Pinyin.Info {
        if let cached = pinyin[raw] { return cached }
        let info = Pinyin.info(for: raw, charCache: &charCache)
        pinyin[raw] = info
        return info
    }
}

enum CrateBuilder {
    private struct SleeveGroup {
        var key: String
        var source: SourceInfo
        var assets: [SampleAsset]
        var latestDate: Date
        var bpm: Double?
        var keySignature: MusicalKey?
    }

    private struct Bucket {
        var id: String
        var title: String
        var rankA: Int
        var rankB: Int
    }

    private struct SortableGroup {
        var bucket: Bucket
        var index: Int
        var primary: String
        var number: Double
        var date: Date
    }

    static func build(assets: [SampleAsset], query: LibraryQuery, cache: inout CrateCache,
                      now: Date = Date(), calendar: Calendar = .current,
                      coverURL: (SourceInfo) -> URL?) -> [CrateSection] {
        guard !assets.isEmpty else { return [] }

        let foldedQuery = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let queryTags = Set(query.tags.map(TagMath.key).filter { !$0.isEmpty })

        var groups: [SleeveGroup] = []
        var groupIndex: [String: Int] = [:]
        groups.reserveCapacity(min(assets.count, 2048))
        groupIndex.reserveCapacity(min(assets.count, 2048))

        for asset in assets {
            if !foldedQuery.isEmpty, !cache.searchText(for: asset).contains(foldedQuery) { continue }
            if !queryTags.isEmpty, !queryTags.isSubset(of: cache.tagKeys(for: asset)) { continue }
            if query.favoritesOnly, !asset.isFavorite { continue }
            if !query.kinds.isEmpty, !query.kinds.contains(asset.source.kind) { continue }
            if let range = query.bpm {
                guard let bpm = asset.bpm, bpm.isFinite, range.contains(bpm) else { continue }
            }
            if let compatible = query.compatibleKey {
                guard let key = asset.key, compatible.isCompatible(with: key) else { continue }
            }
            let sleeveKey = asset.source.sleeveKey
            if let index = groupIndex[sleeveKey] {
                groups[index].assets.append(asset)
            } else {
                groupIndex[sleeveKey] = groups.count
                groups.append(SleeveGroup(
                    key: sleeveKey, source: asset.source, assets: [asset],
                    latestDate: asset.createdAt,
                    bpm: asset.bpm, keySignature: asset.key
                ))
            }
        }
        guard !groups.isEmpty else { return [] }

        for index in groups.indices {
            groups[index].assets.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            if let latest = groups[index].assets.first {
                groups[index].source = latest.source
                groups[index].latestDate = latest.createdAt
            }
            groups[index].bpm = groups[index].assets.compactMap(\.bpm).first
            groups[index].keySignature = groups[index].assets.compactMap(\.key).first
        }

        let nowWeek = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        var items: [SortableGroup] = []
        items.reserveCapacity(groups.count)
        var recentBuckets: [String: Bucket] = [:]
        var letterBuckets: [String: Bucket] = [:]
        var bpmBuckets: [Int: Bucket] = [:]
        var keyBuckets: [String: Bucket] = [:]
        var missingBPMBucket: Bucket?
        var missingKeyBucket: Bucket?
        for index in groups.indices {
            let group = groups[index]
            let item: SortableGroup
            switch query.sort {
            case .recent:
                let bucket = recentBucket(for: group.latestDate, now: now, calendar: calendar,
                                          nowWeek: nowWeek, cache: &recentBuckets)
                item = SortableGroup(bucket: bucket, index: index, primary: "",
                                     number: 0, date: group.latestDate)
            case .artist:
                let raw = group.assets.first.map { cache.info(for: $0).artistRaw } ?? ""
                let artist = cache.pinyinInfo(raw)
                let initial = artist.initial
                let bucket: Bucket
                if let cached = letterBuckets["artist-\(initial)"] {
                    bucket = cached
                } else {
                    bucket = Bucket(id: "artist-\(initial)", title: initial,
                                    rankA: letterRank(initial), rankB: 0)
                    letterBuckets["artist-\(initial)"] = bucket
                }
                item = SortableGroup(bucket: bucket, index: index,
                                     primary: artist.sortKey,
                                     number: 0, date: group.latestDate)
            case .title:
                let raw = group.assets.first.map { cache.info(for: $0).titleRaw } ?? ""
                let title = cache.pinyinInfo(raw)
                let initial = title.initial
                let bucket: Bucket
                if let cached = letterBuckets["title-\(initial)"] {
                    bucket = cached
                } else {
                    bucket = Bucket(id: "title-\(initial)", title: initial,
                                    rankA: letterRank(initial), rankB: 0)
                    letterBuckets["title-\(initial)"] = bucket
                }
                item = SortableGroup(bucket: bucket, index: index,
                                     primary: title.sortKey,
                                     number: 0, date: group.latestDate)
            case .bpm:
                if let bpm = group.bpm, bpm.isFinite {
                    let low = Int((bpm / 10).rounded(.down)) * 10
                    let bucket: Bucket
                    if let cached = bpmBuckets[low] {
                        bucket = cached
                    } else {
                        bucket = Bucket(id: "bpm-\(low)",
                                        title: String(localized: "\(low)–\(low + 9) BPM"),
                                        rankA: 0, rankB: low)
                        bpmBuckets[low] = bucket
                    }
                    item = SortableGroup(bucket: bucket, index: index, primary: "",
                                         number: bpm, date: group.latestDate)
                } else {
                    let bucket: Bucket
                    if let cached = missingBPMBucket {
                        bucket = cached
                    } else {
                        bucket = Bucket(id: "bpm-none", title: String(localized: "未标注"),
                                        rankA: 1, rankB: Int.max)
                        missingBPMBucket = bucket
                    }
                    item = SortableGroup(bucket: bucket, index: index, primary: "",
                                         number: .infinity, date: group.latestDate)
                }
            case .key:
                if let key = group.keySignature {
                    let camelot = key.camelot
                    let bucket: Bucket
                    if let cached = keyBuckets[camelot] {
                        bucket = cached
                    } else {
                        bucket = Bucket(id: "key-\(camelot)", title: camelot,
                                        rankA: key.camelotNumber, rankB: key.isMinor ? 0 : 1)
                        keyBuckets[camelot] = bucket
                    }
                    item = SortableGroup(bucket: bucket, index: index,
                                         primary: camelot,
                                         number: 0, date: group.latestDate)
                } else {
                    let bucket: Bucket
                    if let cached = missingKeyBucket {
                        bucket = cached
                    } else {
                        bucket = Bucket(id: "key-none", title: String(localized: "未标注"),
                                        rankA: 100, rankB: 0)
                        missingKeyBucket = bucket
                    }
                    item = SortableGroup(bucket: bucket, index: index, primary: "",
                                         number: 0, date: group.latestDate)
                }
            }
            items.append(item)
        }

        let sorted = items.sorted { lhs, rhs in
            if lhs.bucket.rankA != rhs.bucket.rankA { return lhs.bucket.rankA < rhs.bucket.rankA }
            if lhs.bucket.rankB != rhs.bucket.rankB { return lhs.bucket.rankB < rhs.bucket.rankB }
            switch query.sort {
            case .recent, .key:
                if lhs.date != rhs.date { return lhs.date > rhs.date }
            case .artist, .title:
                if lhs.primary != rhs.primary { return lhs.primary < rhs.primary }
                if lhs.date != rhs.date { return lhs.date > rhs.date }
            case .bpm:
                if lhs.number != rhs.number { return lhs.number < rhs.number }
                if lhs.date != rhs.date { return lhs.date > rhs.date }
            }
            return groups[lhs.index].key < groups[rhs.index].key
        }

        var sections: [CrateSection] = []
        sections.reserveCapacity(min(sorted.count, 64))
        for item in sorted {
            let group = groups[item.index]
            let sleeve = RecordSleeve(
                id: group.key,
                source: group.source,
                assets: group.assets,
                coverURL: coverURL(group.source)
            )
            if sections.last?.id == item.bucket.id {
                sections[sections.count - 1].sleeves.append(sleeve)
            } else {
                sections.append(CrateSection(id: item.bucket.id, title: item.bucket.title, sleeves: [sleeve]))
            }
        }
        return sections
    }

    private static func recentBucket(for date: Date, now: Date, calendar: Calendar,
                                     nowWeek: DateComponents,
                                     cache: inout [String: Bucket]) -> Bucket {
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        let cacheKey = "\(year)-\(month)-\(day)"
        if let cached = cache[cacheKey] { return cached }
        let bucket: Bucket
        if calendar.isDate(date, inSameDayAs: now) {
            bucket = Bucket(id: "recent-today", title: String(localized: "今天"), rankA: 0, rankB: 0)
        } else {
            let week = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            let nowYear = calendar.component(.year, from: now)
            let nowMonth = calendar.component(.month, from: now)
            if week.yearForWeekOfYear == nowWeek.yearForWeekOfYear,
               week.weekOfYear == nowWeek.weekOfYear {
                bucket = Bucket(id: "recent-week", title: String(localized: "本周"), rankA: 1, rankB: 0)
            } else if year == nowYear, month == nowMonth {
                bucket = Bucket(id: "recent-month", title: String(localized: "本月"), rankA: 2, rankB: 0)
            } else {
                let title = String(localized: "\(String(year)) 年 \(String(month)) 月")
                bucket = Bucket(id: "recent-\(year)-\(String(format: "%02d", month))",
                                title: title, rankA: 3, rankB: -(year * 12 + month))
            }
        }
        cache[cacheKey] = bucket
        return bucket
    }

    private static func letterRank(_ initial: String) -> Int {
        guard let scalar = initial.unicodeScalars.first, (65...90).contains(scalar.value) else {
            return 27
        }
        return Int(scalar.value - 65)
    }
}
