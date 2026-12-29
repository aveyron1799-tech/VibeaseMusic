import SamplerCore
import SwiftUI

/// Slim hardware search, sort and filter bar sitting above the crate well.
struct CrateFilterBar: View {
    let session: SamplerSession
    let state: CrateState
    let sleeveCount: Int
    let sampleCount: Int
    let onRestoreLastDeletion: () -> Void

    @State private var showKindsPopover = false
    @State private var showBPMPopover = false
    @State private var showTagsPopover = false
    @FocusState private var searchFocused: Bool

    private var query: LibraryQuery { session.library.query }

    private var selectedPadKey: MusicalKey? {
        guard session.project.pads.indices.contains(session.selectedPad),
              let assetID = session.project.pads[session.selectedPad].assetID else { return nil }
        return session.library.asset(assetID)?.key
    }

    var body: some View {
        VStack(spacing: 6) {
            primaryRow
            if query.isFiltering || session.library.canRestoreDeletion {
                activeFiltersRow
            }
        }
    }

    // MARK: Primary Control Row

    private var primaryRow: some View {
        HStack(spacing: 8) {
            // Search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SK.inkTertiary)
                TextField("搜索歌曲、歌手、采样或标签", text: Binding(
                    get: { session.library.query.text },
                    set: { session.library.query.text = $0 }
                ))
                .textFieldStyle(.plain)
                .font(SK.body)
                .foregroundStyle(SK.ink)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .onExitCommand { searchFocused = false }
                if !query.text.isEmpty {
                    Button {
                        session.library.query.text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(SK.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 9)
            .frame(minWidth: 165, maxWidth: 250, minHeight: SK.keyHeight, maxHeight: SK.keyHeight)
            .skWell(radius: SK.keyRadius)

            // Sort selector applies only to 3D crate grouping; list mode is sorted exclusively by table headers.
            if state.viewMode == .crate {
                SKSegmented(
                    options: CrateSort.allCases,
                    selection: Binding(
                        get: { session.library.query.sort },
                        set: { session.library.query.sort = $0 }
                    ),
                    light: SK.ivory
                ) { CrateFormatters.sortTitle($0) }
                .accessibilityLabel("排序方式")
            }

            // Favourites filter
            SKIconKey(
                systemName: query.favoritesOnly ? "star.fill" : "star",
                help: "只看收藏",
                isOn: query.favoritesOnly,
                light: SK.amber
            ) {
                session.library.query.favoritesOnly.toggle()
            }

            // Source kinds filter
            Button {
                showKindsPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 11, weight: .semibold))
                    Text("来源")
                    if !query.kinds.isEmpty {
                        Text("\(query.kinds.count)")
                            .font(SK.readout)
                            .foregroundStyle(SK.amber)
                    }
                }
            }
            .buttonStyle(.skKey(isOn: !query.kinds.isEmpty, light: SK.ivory, padding: 8))
            .help("按采样来源筛选")
            .popover(isPresented: $showKindsPopover, arrowEdge: .bottom) {
                SourceKindFilterPopover(session: session)
            }

            // BPM range filter
            Button {
                showBPMPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "metronome")
                        .font(.system(size: 11, weight: .semibold))
                    if let range = query.bpm {
                        Text("\(Int(range.lowerBound))–\(Int(range.upperBound))")
                            .font(SK.readout)
                    } else {
                        Text("BPM")
                    }
                }
            }
            .buttonStyle(.skKey(isOn: query.bpm != nil, light: SK.ivory, padding: 8))
            .help("按速度范围筛选")
            .popover(isPresented: $showBPMPopover, arrowEdge: .bottom) {
                BPMFilterPopover(session: session)
            }

            // Compatible key toggle (uses selected pad's sample key)
            Button {
                if session.library.query.compatibleKey != nil {
                    state.matchSelectedPadKey = false
                    session.library.query.compatibleKey = nil
                } else if let padKey = selectedPadKey {
                    state.matchSelectedPadKey = true
                    session.library.query.compatibleKey = padKey
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tuningfork")
                        .font(.system(size: 11, weight: .semibold))
                    if let activeKey = query.compatibleKey {
                        Text("调性 \(activeKey.camelot)")
                            .font(SK.readout)
                    } else {
                        Text("与工程调性相配")
                    }
                }
            }
            .buttonStyle(.skKey(isOn: query.compatibleKey != nil, light: SK.ivory, padding: 8))
            .disabled(selectedPadKey == nil && query.compatibleKey == nil)
            .help(selectedPadKey.map { "只显示与当前打击垫调性（\($0.camelot) \($0.name)）相配的采样" }
                  ?? "当前选中的打击垫没有调性信息")

            // Tag filter & manager unified into a single popover with two switchable pages.
            Button {
                showTagsPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tag")
                        .font(.system(size: 11, weight: .semibold))
                    Text("标签")
                    if !query.tags.isEmpty {
                        Text("\(query.tags.count)")
                            .font(SK.readout)
                            .foregroundStyle(SK.amber)
                    }
                }
            }
            .buttonStyle(.skKey(isOn: !query.tags.isEmpty, light: SK.ivory, padding: 8))
            .help("按标签筛选或管理全局标签")
            .popover(isPresented: $showTagsPopover, arrowEdge: .bottom) {
                TagFilterAndManagerPopover(session: session)
            }

            Spacer(minLength: 4)

            // View mode switch: Crate vs Compact List
            SKSegmented(
                options: CrateViewMode.allCases,
                selection: Binding(
                    get: { state.viewMode },
                    set: { state.viewMode = $0 }
                ),
                light: SK.amber
            ) { mode in
                switch mode {
                case .crate: return String(localized: "唱片箱")
                case .list: return String(localized: "列表")
                }
            }
            .accessibilityLabel("浏览视图")
        }
    }

    // MARK: Active Filters & Undo Strip

    private var activeFiltersRow: some View {
        HStack(spacing: 6) {
            if query.isFiltering {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !query.text.isEmpty {
                            ActiveFilterChip(label: "搜索「\(query.text)」") {
                                session.library.query.text = ""
                            }
                        }
                        if query.favoritesOnly {
                            ActiveFilterChip(label: "仅收藏", accent: SK.amber) {
                                session.library.query.favoritesOnly = false
                            }
                        }
                        ForEach(SourceInfo.Kind.allCases.filter { query.kinds.contains($0) }, id: \.self) { kind in
                            ActiveFilterChip(label: "来源：\(CrateFormatters.kindTitle(kind))") {
                                session.library.query.kinds.remove(kind)
                            }
                        }
                        if let bpm = query.bpm {
                            ActiveFilterChip(label: "BPM \(Int(bpm.lowerBound))–\(Int(bpm.upperBound))") {
                                session.library.query.bpm = nil
                            }
                        }
                        if let key = query.compatibleKey {
                            ActiveFilterChip(label: "调性相配 \(key.camelot) \(key.name)", accent: SK.ivory) {
                                state.matchSelectedPadKey = false
                                session.library.query.compatibleKey = nil
                            }
                        }
                        ForEach(query.tags.sorted(), id: \.self) { tag in
                            ActiveFilterChip(label: "#\(tag)") {
                                session.library.query.tags.remove(tag)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("\(sleeveCount) 唱片 · \(sampleCount) 采样")
                    .font(SK.readout)
                    .foregroundStyle(SK.inkTertiary)

                Button("清除全部") {
                    state.matchSelectedPadKey = false
                    let sort = session.library.query.sort
                    var reset = LibraryQuery()
                    reset.sort = sort
                    session.library.query = reset
                }
                .buttonStyle(.plain)
                .font(SK.label)
                .foregroundStyle(SK.amber)
            } else {
                Spacer()
            }

            if session.library.canRestoreDeletion {
                Button {
                    onRestoreLastDeletion()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("撤销删除")
                    }
                }
                .buttonStyle(.skKey(isOn: false, light: SK.amber, height: 22, padding: 8))
                .help("恢复刚刚移到废纸篓的采样")
            }
        }
        .frame(height: 24)
    }
}

// MARK: - Active Filter Chip (Crisp Rectangular Hardware Style)

private struct ActiveFilterChip: View {
    let label: String
    var accent: Color = SK.ink
    let onRemove: () -> Void

    var body: some View {
        Button(action: onRemove) {
            HStack(spacing: 5) {
                Text(label)
                    .font(SK.label)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(SK.inkTertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(SK.well, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(SK.hairline, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .help("点击移除筛选：\(label)")
    }
}

// MARK: - Filter Popovers

private struct SourceKindFilterPopover: View {
    let session: SamplerSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("采样来源")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Spacer()
                if !session.library.query.kinds.isEmpty {
                    Button("全部") { session.library.query.kinds.removeAll() }
                        .buttonStyle(.plain)
                        .font(SK.label)
                        .foregroundStyle(SK.amber)
                }
            }
            VStack(spacing: 4) {
                ForEach(SourceInfo.Kind.allCases, id: \.self) { kind in
                    let active = session.library.query.kinds.contains(kind)
                    Button {
                        if active { session.library.query.kinds.remove(kind) }
                        else { session.library.query.kinds.insert(kind) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: active ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12))
                                .foregroundStyle(active ? SK.amber : SK.inkTertiary)
                            Text(CrateFormatters.kindTitle(kind))
                                .font(SK.body)
                                .foregroundStyle(SK.ink)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .skWell(radius: 6)
        }
        .padding(12)
        .frame(width: 210)
        .background(SK.panelBottom)
        .environment(\.colorScheme, .dark)
    }
}

private struct BPMFilterPopover: View {
    let session: SamplerSession

    @State private var minText = ""
    @State private var maxText = ""

    private static let presets: [(String, ClosedRange<Double>)] = [
        ("慢板 60–88", 60...88),
        ("Boom Bap 85–102", 85...102),
        ("House 115–132", 115...132),
        ("快节奏 132–175", 132...175),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("速度范围 (BPM)")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Spacer()
                if session.library.query.bpm != nil {
                    Button("清除") {
                        session.library.query.bpm = nil
                        minText = ""
                        maxText = ""
                    }
                    .buttonStyle(.plain)
                    .font(SK.label)
                    .foregroundStyle(SK.amber)
                }
            }

            HStack(spacing: 6) {
                TextField("最低", text: $minText)
                    .textFieldStyle(.plain)
                    .font(SK.readout)
                    .foregroundStyle(SK.ink)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 5)
                    .skWell(radius: 5)
                    .onSubmit(applyCustom)
                Text("—")
                    .foregroundStyle(SK.inkTertiary)
                TextField("最高", text: $maxText)
                    .textFieldStyle(.plain)
                    .font(SK.readout)
                    .foregroundStyle(SK.ink)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 5)
                    .skWell(radius: 5)
                    .onSubmit(applyCustom)
                Button("应用") { applyCustom() }
                    .buttonStyle(.skKey(padding: 8))
            }

            VStack(spacing: 4) {
                ForEach(Self.presets, id: \.0) { label, range in
                    let isSelected = session.library.query.bpm == range
                    Button {
                        session.library.query.bpm = range
                        syncInputs(from: range)
                    } label: {
                        HStack {
                            Text(label)
                                .font(SK.body)
                                .foregroundStyle(isSelected ? SK.amber : SK.ink)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(SK.amber)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .skWell(radius: 6)
        }
        .padding(12)
        .frame(width: 240)
        .background(SK.panelBottom)
        .environment(\.colorScheme, .dark)
        .onAppear {
            syncInputs(from: session.library.query.bpm)
        }
        .onChange(of: session.library.query.bpm) { _, next in
            syncInputs(from: next)
        }
    }

    private func syncInputs(from range: ClosedRange<Double>?) {
        if let range {
            minText = formatFieldValue(range.lowerBound)
            maxText = formatFieldValue(range.upperBound)
        } else {
            minText = ""
            maxText = ""
        }
    }

    private func formatFieldValue(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", rounded)
    }

    private func applyCustom() {
        let cleanMin = minText.filter { $0.isNumber || $0 == "." }
        let cleanMax = maxText.filter { $0.isNumber || $0 == "." }
        if cleanMin.isEmpty && cleanMax.isEmpty {
            session.library.query.bpm = nil
            minText = ""
            maxText = ""
            return
        }
        let parsedLow = Double(cleanMin).flatMap { $0.isFinite ? $0 : nil } ?? 40
        let parsedHigh = Double(cleanMax).flatMap { $0.isFinite ? $0 : nil } ?? 240
        let lo = min(max(min(parsedLow, parsedHigh), 40), 240)
        let hi = min(max(max(parsedLow, parsedHigh), 40), 240)
        session.library.query.bpm = lo...hi
        minText = formatFieldValue(lo)
        maxText = formatFieldValue(hi)
    }
}

/// Single popover hosting both tag filtering and global tag management as two switchable pages.
private struct TagFilterAndManagerPopover: View {
    let session: SamplerSession

    @State private var showingManager = false

    var body: some View {
        Group {
            if showingManager {
                TagManagerPopover(session: session, onBack: { showingManager = false })
            } else {
                TagFilterPage(session: session, onOpenManager: { showingManager = true })
            }
        }
        .onDisappear { showingManager = false }
    }
}

private struct TagFilterPage: View {
    let session: SamplerSession
    let onOpenManager: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("标签筛选")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Spacer()
                if !session.library.query.tags.isEmpty {
                    Button("清空") { session.library.query.tags.removeAll() }
                        .buttonStyle(.plain)
                        .font(SK.label)
                        .foregroundStyle(SK.amber)
                }
            }

            if session.library.tags.isEmpty {
                Text("暂无标签")
                    .font(SK.body)
                    .foregroundStyle(SK.inkTertiary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(session.library.tags) { item in
                            let itemKey = CrateFormatters.tagKey(item.name)
                            let active = session.library.query.tags.contains { CrateFormatters.tagKey($0) == itemKey }
                            Button {
                                var updated = session.library.query
                                if active {
                                    updated.tags = Set(updated.tags.filter { CrateFormatters.tagKey($0) != itemKey })
                                } else {
                                    updated.tags.insert(item.name)
                                }
                                session.library.query = updated
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: active ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(active ? SK.amber : SK.inkTertiary)
                                    Text("#\(item.name)")
                                        .font(SK.body)
                                        .foregroundStyle(active ? SK.ivory : SK.ink)
                                    Spacer()
                                    Text("\(item.count)")
                                        .font(SK.readout)
                                        .foregroundStyle(SK.inkTertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 210)
                .skWell(radius: 6)
            }

            Button {
                onOpenManager()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                    Text("管理全部标签...")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.skKey(padding: 8))
        }
        .padding(12)
        .frame(width: 240)
        .background(SK.panelBottom)
        .environment(\.colorScheme, .dark)
    }
}

/// Global tag manager: rename or delete tags across every sample in the library.
struct TagManagerPopover: View {
    let session: SamplerSession
    var onBack: (() -> Void)? = nil

    @State private var editingTag: String?
    @State private var draftName = ""
    @State private var confirmingDeleteTag: String?
    @FocusState private var renameFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let onBack {
                    Button {
                        editingTag = nil
                        confirmingDeleteTag = nil
                        onBack()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                            Text("返回")
                        }
                        .font(SK.label)
                        .foregroundStyle(SK.amber)
                    }
                    .buttonStyle(.plain)
                }
                Text("管理全局标签")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Spacer()
            }

            if session.library.tags.isEmpty {
                Text("还没有任何标签")
                    .font(SK.body)
                    .foregroundStyle(SK.inkTertiary)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(session.library.tags) { item in
                            HStack(spacing: 8) {
                                if editingTag == item.name {
                                    TextField("标签名", text: $draftName)
                                        .textFieldStyle(.plain)
                                        .font(SK.body)
                                        .foregroundStyle(SK.ivory)
                                        .focused($renameFieldFocused)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(SK.screen, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .onSubmit { commitRename(from: item.name) }
                                        .onExitCommand { cancelRename() }
                                    Button("确定") { commitRename(from: item.name) }
                                        .buttonStyle(.skKey(height: 22, padding: 6))
                                    Button("取消") { cancelRename() }
                                        .buttonStyle(.plain)
                                        .font(SK.label)
                                        .foregroundStyle(SK.inkSecondary)
                                } else if confirmingDeleteTag == item.name {
                                    Text("从全部采样中删除「\(item.name)」？")
                                        .font(SK.label)
                                        .foregroundStyle(SK.accent)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("删除") {
                                        deleteTag(item.name)
                                    }
                                    .buttonStyle(.skKey(isOn: true, light: SK.accent, height: 22, padding: 6))
                                    Button("取消") { confirmingDeleteTag = nil }
                                        .buttonStyle(.plain)
                                        .font(SK.label)
                                        .foregroundStyle(SK.inkSecondary)
                                } else {
                                    Text("#\(item.name)")
                                        .font(SK.body)
                                        .foregroundStyle(SK.ink)
                                        .lineLimit(1)
                                    Text("\(item.count)")
                                        .font(SK.readout)
                                        .foregroundStyle(SK.inkTertiary)
                                    Spacer()
                                    Button {
                                        confirmingDeleteTag = nil
                                        editingTag = item.name
                                        draftName = item.name
                                        renameFieldFocused = true
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 11))
                                            .foregroundStyle(SK.inkSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("重命名标签")
                                    Button {
                                        cancelRename()
                                        confirmingDeleteTag = item.name
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(SK.inkSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从全部采样中删除该标签")
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 240)
                .skWell(radius: 6)
            }
        }
        .padding(12)
        .frame(width: 320)
        .background(SK.panelBottom)
        .environment(\.colorScheme, .dark)
    }

    private func cancelRename() {
        editingTag = nil
        renameFieldFocused = false
    }

    private func commitRename(from oldName: String) {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        editingTag = nil
        renameFieldFocused = false
        guard !trimmed.isEmpty, trimmed != oldName else { return }
        session.library.renameTag(oldName, to: trimmed)
        let oldKey = CrateFormatters.tagKey(oldName)
        var updatedQuery = session.library.query
        if updatedQuery.tags.contains(where: { CrateFormatters.tagKey($0) == oldKey }) {
            updatedQuery.tags = Set(updatedQuery.tags.filter { CrateFormatters.tagKey($0) != oldKey })
            updatedQuery.tags.insert(trimmed)
            session.library.query = updatedQuery
        }
    }

    private func deleteTag(_ tagName: String) {
        confirmingDeleteTag = nil
        session.library.removeTag(tagName)
        let key = CrateFormatters.tagKey(tagName)
        var updatedQuery = session.library.query
        if updatedQuery.tags.contains(where: { CrateFormatters.tagKey($0) == key }) {
            updatedQuery.tags = Set(updatedQuery.tags.filter { CrateFormatters.tagKey($0) != key })
            session.library.query = updatedQuery
        }
    }
}
