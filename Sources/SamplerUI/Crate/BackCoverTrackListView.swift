import AppKit
import SamplerCore
import SwiftUI

/// Back-cover track list beside the pulled record: A1/A2...B1 rows with mini waveforms,
/// slice markers, inline double-click rename, tags, favourite star, hover use count,
/// AppKit drag-out, and primary sample actions.
struct BackCoverTrackListView: View {
    let session: SamplerSession
    let sleeve: RecordSleeve
    let state: CrateState
    let audition: CrateAuditionController
    let onReturn: () -> Void
    let onRequestDelete: ([SampleAsset]) -> Void

    @State private var renamingAssetID: UUID?
    @State private var renameDraft = ""
    @State private var tagEditorAssetID: UUID?
    @FocusState private var renameFocused: Bool

    private var liveAssets: [SampleAsset] {
        sleeve.assets.map { session.library.asset($0.id) ?? $0 }
    }

    private var selectedAsset: SampleAsset? {
        if let id = state.selectedAssetID, let match = liveAssets.first(where: { $0.id == id }) {
            return match
        }
        return liveAssets.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            backCoverHeader
            Rectangle().fill(SK.hairline).frame(height: 1)
            trackList
            Rectangle().fill(SK.hairline).frame(height: 1)
            actionBar
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous)
            shape
                .fill(Color(hex: 0x1A1816))
                .overlay { shape.strokeBorder(SK.hairline, lineWidth: 1) }
        }
    }

    // MARK: Back-Cover Header

    private var backCoverHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(sleeve.source.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                    Text(CrateHash.catalogCode(for: sleeve.source))
                        .font(SK.readout)
                        .foregroundStyle(SK.inkTertiary)
                }
                HStack(spacing: 6) {
                    Text(CrateFormatters.sleeveSubtitle(sleeve.source))
                        .font(SK.body)
                        .foregroundStyle(SK.inkSecondary)
                        .lineLimit(1)
                    if let current = selectedAsset, sleeve.source.kind == .song {
                        Text("·")
                            .foregroundStyle(SK.inkTertiary)
                        Text("原曲 \(CrateFormatters.sourceOffset(current.sourceOffset))")
                            .font(SK.readout)
                            .foregroundStyle(SK.amber.opacity(0.9))
                    }
                    if let current = selectedAsset, !current.slices.isEmpty {
                        Text("·")
                            .foregroundStyle(SK.inkTertiary)
                        Text("\(current.sliceRanges.count) 切片")
                            .font(SK.label)
                            .foregroundStyle(SK.inkTertiary)
                    }
                }
            }
            Spacer(minLength: 8)
            SKIconKey(systemName: "arrow.down.to.line", help: "放回唱片箱 (Esc)") {
                onReturn()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: Track Rows (A1, A2 ... B1)

    private var trackList: some View {
        let items = liveAssets
        let coverThumb = SleeveArtworkStore.shared.cachedArt(for: sleeve, pixelSize: 384)?.image
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, asset in
                        let isSelected = (selectedAsset?.id == asset.id)
                        let isPlaying = (state.auditioningAssetID == asset.id && state.isAuditionPlaying)
                        BackCoverTrackRow(
                            session: session,
                            asset: asset,
                            trackCode: CrateFormatters.trackNumber(index: index, total: items.count),
                            isSelected: isSelected,
                            isPlaying: isPlaying,
                            isRenaming: renamingAssetID == asset.id,
                            renameDraft: $renameDraft,
                            renameFocused: $renameFocused,
                            thumbnail: coverThumb,
                            audition: audition,
                            onSelectAndAudition: {
                                state.selectedAssetID = asset.id
                                audition.audition(asset, in: session)
                            },
                            onToggleAudition: {
                                state.selectedAssetID = asset.id
                                audition.toggle(asset, in: session)
                            },
                            onBeginRename: {
                                state.selectedAssetID = asset.id
                                renameDraft = asset.name
                                renamingAssetID = asset.id
                                renameFocused = true
                            },
                            onCommitRename: { commitRename(for: asset.id) },
                            onCancelRename: { renamingAssetID = nil },
                            onToggleFavorite: {
                                session.library.update(asset.id) { $0.isFavorite.toggle() }
                            },
                            onOpenTagEditor: {
                                state.selectedAssetID = asset.id
                                tagEditorAssetID = asset.id
                            },
                            onAssignToPad: { whole in assignAsset(asset, whole: whole) },
                            onEditInDeck: { openInDeck(asset) },
                            onRevealInFinder: { revealInFinder(asset) },
                            onDelete: { onRequestDelete([asset]) }
                        )
                        .id(asset.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: state.selectedAssetID) { _, newID in
                if let newID {
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Bottom Action Bar

    private var actionBar: some View {
        HStack(spacing: 8) {
            if let asset = selectedAsset {
                Button {
                    assignAsset(asset, whole: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11, weight: .semibold))
                        Text(asset.slices.isEmpty ? "铺到打击垫" : "切片铺到打击垫")
                    }
                }
                .buttonStyle(.skKey(isOn: false, light: SK.amber, padding: 10))
                .help(asset.slices.isEmpty
                      ? "将选中的采样放入当前打击垫"
                      : "从当前打击垫起顺次放入全部分片")

                Button {
                    openInDeck(asset)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                        Text("在波形台中编辑")
                    }
                }
                .buttonStyle(.skKey(padding: 10))
                .help("在工作台波形界面微调边界与切片")

                Spacer(minLength: 4)

                SKIconKey(systemName: "tag", help: "编辑采样标签", isOn: tagEditorAssetID == asset.id) {
                    tagEditorAssetID = (tagEditorAssetID == asset.id) ? nil : asset.id
                }
                .popover(isPresented: Binding(
                    get: { tagEditorAssetID == asset.id },
                    set: { if !$0 { tagEditorAssetID = nil } }
                ), arrowEdge: .top) {
                    SampleTagEditorPopover(session: session, assetID: asset.id)
                }

                SKIconKey(systemName: "folder", help: "在访达中显示") {
                    revealInFinder(asset)
                }

                SKIconKey(systemName: "trash", help: "移到废纸篓", light: SK.accent) {
                    onRequestDelete([asset])
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: Actions

    private func commitRename(for id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingAssetID = nil
        guard !trimmed.isEmpty else { return }
        session.library.update(id) { $0.name = trimmed }
    }

    private func assignAsset(_ asset: SampleAsset, whole: Bool) {
        if !whole && !asset.slices.isEmpty {
            let placed = session.assignSlices(of: asset, startingAt: session.selectedPad)
            session.post(.success, String(localized: "已将 \(placed) 个切片铺到打击垫"))
        } else {
            session.assign(asset, to: session.selectedPad)
            let bank = SamplerConstants.bankNames[session.selectedPad / SamplerConstants.padsPerBank]
            let padNum = session.selectedPad % SamplerConstants.padsPerBank + 1
            session.post(.success, String(localized: "已放入打击垫 \(bank)\(padNum)"))
        }
    }

    private func openInDeck(_ asset: SampleAsset) {
        audition.stopAndRestore(in: session)
        session.openInDeck(asset)
        session.page = .workbench
    }

    private func revealInFinder(_ asset: SampleAsset) {
        let url = session.library.audioURL(for: asset.id)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            session.post(.info, String(localized: "预览采样仅存在于内存中，无本地文件"))
        }
    }
}

// MARK: - Single Track Row

private struct BackCoverTrackRow: View {
    let session: SamplerSession
    let asset: SampleAsset
    let trackCode: String
    let isSelected: Bool
    let isPlaying: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    var renameFocused: FocusState<Bool>.Binding
    let thumbnail: CGImage?
    let audition: CrateAuditionController
    let onSelectAndAudition: () -> Void
    let onToggleAudition: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onToggleFavorite: () -> Void
    let onOpenTagEditor: () -> Void
    let onAssignToPad: (Bool) -> Void
    let onEditInDeck: () -> Void
    let onRevealInFinder: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            // Side + track number (A1, A2 ... B1) with active play indicator.
            ZStack {
                if isPlaying {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(SK.accent)
                } else {
                    Text(trackCode)
                        .font(SK.readout)
                        .foregroundStyle(isSelected ? SK.amber : SK.inkTertiary)
                }
            }
            .frame(width: 24, alignment: .leading)

            // Mini waveform with slice markers (plus live red playhead only on the active row).
            MiniSampleWaveformView(
                asset: asset,
                session: session,
                audition: audition,
                isPlaying: isPlaying,
                isSelected: isSelected
            )
            .frame(width: 68, height: 22)

            // Sample name (double-click to rename inline) + compact tags.
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("", text: $renameDraft)
                        .textFieldStyle(.plain)
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ivory)
                        .focused(renameFocused)
                        .onSubmit(onCommitRename)
                        .onExitCommand(perform: onCancelRename)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(SK.screen, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    HStack(spacing: 5) {
                        Text(asset.name)
                            .font(isSelected ? SK.bodyStrong : SK.body)
                            .foregroundStyle(isPlaying ? SK.ivory : SK.ink)
                            .lineLimit(1)
                        if isHovered && asset.useCount > 0 {
                            Text("已用 \(asset.useCount) 次")
                                .font(SK.caption)
                                .foregroundStyle(SK.inkTertiary)
                                .lineLimit(1)
                        }
                    }
                }
                let uniqueTags = CrateFormatters.uniqueTags(asset.tags)
                if !uniqueTags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(uniqueTags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(SK.caption)
                                .foregroundStyle(SK.inkSecondary)
                                .lineLimit(1)
                        }
                        if uniqueTags.count > 3 {
                            Text("+\(uniqueTags.count - 3)")
                                .font(SK.caption)
                                .foregroundStyle(SK.inkTertiary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Duration, BPM, Key (Camelot + Name) in fixed-width monospaced columns.
            Text(CrateFormatters.duration(asset.duration))
                .font(SK.readout)
                .foregroundStyle(SK.inkSecondary)
                .frame(width: 42, alignment: .trailing)

            Text(CrateFormatters.bpm(asset.bpm))
                .font(SK.readout)
                .foregroundStyle(asset.bpm == nil ? SK.inkDisabled : SK.inkSecondary)
                .frame(width: 36, alignment: .trailing)

            Text(CrateFormatters.keyPair(asset.key))
                .font(SK.readout)
                .foregroundStyle(asset.key == nil ? SK.inkDisabled : SK.amber.opacity(0.9))
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.leading, 8)
        .padding(.trailing, 32)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            if isSelected {
                shape.fill(Color(hex: 0x292522))
                    .overlay { shape.strokeBorder(isPlaying ? SK.accent.opacity(0.55) : SK.highlight, lineWidth: 1) }
            } else if isHovered {
                shape.fill(Color.white.opacity(0.04))
            }
        }
        // AppKit drag & click overlay sits beneath the trailing interactive favorite star button.
        .overlay {
            if !isRenaming {
                CrateRowDragOverlay(
                    session: session,
                    asset: asset,
                    thumbnail: thumbnail,
                    onClick: onSelectAndAudition,
                    onDoubleClick: onBeginRename
                )
                .padding(.trailing, 30)
            }
        }
        .overlay(alignment: .trailing) {
            Button(action: onToggleFavorite) {
                Image(systemName: asset.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(asset.isFavorite ? SK.amber : (isHovered ? SK.inkSecondary : SK.inkDisabled))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(asset.isFavorite ? "取消收藏" : "收藏采样")
            .padding(.trailing, 4)
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(isPlaying ? "停止试听" : "试听") { onToggleAudition() }
            Divider()
            if !asset.slices.isEmpty {
                Button("切片铺到打击垫") { onAssignToPad(false) }
                Button("整段放入当前打击垫") { onAssignToPad(true) }
            } else {
                Button("铺到打击垫") { onAssignToPad(true) }
            }
            Button("在波形台中编辑") { onEditInDeck() }
            Divider()
            Button("重命名") { onBeginRename() }
            Button("编辑标签") { onOpenTagEditor() }
            Button(asset.isFavorite ? "取消收藏" : "收藏") { onToggleFavorite() }
            Button("在访达中显示") { onRevealInFinder() }
            Divider()
            Button("移到废纸篓", role: .destructive) { onDelete() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(trackCode)，\(asset.name)，\(CrateFormatters.duration(asset.duration))"))
        .accessibilityValue(Text([asset.bpm.map { "\(CrateFormatters.bpm($0)) BPM" }, asset.key.map { CrateFormatters.keyPair($0) }].compactMap { $0 }.joined(separator: "，")))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "试听") { onSelectAndAudition() }
        .accessibilityAction(named: "铺到打击垫") { onAssignToPad(false) }
        .accessibilityAction(named: "在波形台中编辑") { onEditInDeck() }
    }
}

// MARK: - Mini Waveform with Slice Markers & Active Playhead

struct MiniSampleWaveformView: View {
    let asset: SampleAsset
    let session: SamplerSession
    let audition: CrateAuditionController
    let isPlaying: Bool
    let isSelected: Bool

    var body: some View {
        if isPlaying {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
                drawCanvas(progress: audition.pollProgress(in: session))
            }
        } else {
            drawCanvas(progress: nil)
        }
    }

    private func drawCanvas(progress: Double?) -> some View {
        Canvas { context, size in
            let bg = RoundedRectangle(cornerRadius: 3, style: .continuous)
            context.fill(bg.path(in: CGRect(origin: .zero, size: size)), with: .color(SK.screen))

            let bins = asset.overview
            if !bins.isEmpty {
                let count = min(bins.count, max(Int(size.width / 2), 16))
                let step = size.width / CGFloat(count)
                let midY = size.height * 0.5
                let maxHalfH = size.height * 0.44
                let baseColor = isSelected ? SK.ivory.opacity(0.85) : SK.inkSecondary.opacity(0.75)

                for i in 0..<count {
                    let srcIdx = i * bins.count / count
                    let peak = CGFloat(min(max(bins[srcIdx], 0.06), 1.0))
                    let h = max(peak * maxHalfH * 2, 2)
                    let x = floor(CGFloat(i) * step) + 0.5
                    let rect = CGRect(x: x, y: midY - h * 0.5, width: max(step - 0.8, 1), height: h)
                    let played = progress.map { Double(i) / Double(count) <= $0 } ?? false
                    context.fill(Path(rect), with: .color(played ? SK.amber : baseColor))
                }
            }

            // Draw slice markers as crisp 1 pt amber vertical hairlines.
            let span = asset.endFrame - asset.startFrame
            if span > 0 && !asset.slices.isEmpty {
                for marker in asset.slices {
                    let frac = CGFloat(marker.frame - asset.startFrame) / CGFloat(span)
                    guard frac > 0 && frac < 1 else { continue }
                    let x = floor(frac * size.width)
                    context.fill(Path(CGRect(x: x, y: 1, width: 1, height: size.height - 2)),
                                 with: .color(SK.amber.opacity(0.85)))
                }
            }

            // Active audition playhead in SK.accent red.
            if let progress {
                let x = floor(CGFloat(progress) * (size.width - 1))
                context.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: size.height)),
                             with: .color(SK.accent))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(SK.hairline, lineWidth: 1)
        }
    }
}

// MARK: - Inline Sample Tag Editor Popover (with Completion)

struct SampleTagEditorPopover: View {
    let session: SamplerSession
    let assetID: UUID

    @State private var input = ""
    @FocusState private var isFocused: Bool

    private var asset: SampleAsset? { session.library.asset(assetID) }

    private var suggestions: [TagCount] {
        let existing = Set(asset?.tags ?? [])
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return session.library.tags.filter { item in
            guard !existing.contains(item.name) else { return false }
            if q.isEmpty { return true }
            return item.name.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("编辑标签")
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)

            if let tags = asset?.tags, !tags.isEmpty {
                FlowTagsLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text("#\(tag)")
                                .font(SK.label)
                                .foregroundStyle(SK.ink)
                            Button {
                                removeTag(tag)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(SK.inkSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("移除标签 \(tag)")
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(SK.well, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(SK.hairline, lineWidth: 1)
                        }
                    }
                }
            } else {
                Text("暂无标签")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
            }

            HStack(spacing: 6) {
                TextField("添加新标签...", text: $input)
                    .textFieldStyle(.plain)
                    .font(SK.body)
                    .foregroundStyle(SK.ink)
                    .focused($isFocused)
                    .onSubmit { addTag(input) }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .skWell(radius: 6)
                Button("添加") { addTag(input) }
                    .buttonStyle(.skKey(padding: 8))
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已有标签")
                        .font(SK.caption)
                        .foregroundStyle(SK.inkTertiary)
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(suggestions.prefix(12)) { item in
                                Button {
                                    addTag(item.name)
                                } label: {
                                    HStack {
                                        Text("#\(item.name)")
                                            .font(SK.body)
                                            .foregroundStyle(SK.ink)
                                        Spacer()
                                        Text("\(item.count)")
                                            .font(SK.readout)
                                            .foregroundStyle(SK.inkTertiary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                    .skWell(radius: 6)
                }
            }
        }
        .padding(12)
        .frame(width: 260)
        .background(SK.panelBottom)
        .environment(\.colorScheme, .dark)
        .onAppear { isFocused = true }
    }

    private func addTag(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        session.library.update(assetID) { asset in
            if !asset.tags.contains(trimmed) {
                asset.tags.append(trimmed)
            }
        }
        input = ""
    }

    private func removeTag(_ tag: String) {
        session.library.update(assetID) { asset in
            asset.tags.removeAll { $0 == tag }
        }
    }
}

/// Simple wrapping layout for tag chips without capsules.
struct FlowTagsLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 240
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxW {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
