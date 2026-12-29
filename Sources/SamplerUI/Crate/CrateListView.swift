import AppKit
import SamplerCore
import SwiftUI

/// Compact sortable table mode for fast sample browsing, keeping the same selection,
/// audition, inline rename, tagging, actions and AppKit drag-out as the 3D crate.
struct CrateListView: View {
    let session: SamplerSession
    let snapshot: CrateSnapshot
    let state: CrateState
    let audition: CrateAuditionController
    let onRequestDelete: ([SampleAsset]) -> Void

    @State private var renamingAssetID: UUID?
    @State private var renameDraft = ""
    @State private var tagEditorAssetID: UUID?
    @FocusState private var renameFocused: Bool

    private func resolveSelectedEntry(in rows: [CrateListRowEntry]) -> CrateListRowEntry? {
        if let id = state.selectedAssetID, let match = rows.first(where: { $0.id == id }) {
            return match
        }
        return rows.first
    }

    var body: some View {
        let rows = CrateListSorting.sortedRows(
            from: snapshot,
            library: session.library,
            column: state.listSortColumn,
            ascending: state.listSortAscending
        )
        let selected = resolveSelectedEntry(in: rows)

        VStack(spacing: 0) {
            columnHeader
            Rectangle().fill(SK.hairline).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { entry in
                            let isSelected = (selected?.id == entry.id)
                            let isPlaying = (state.auditioningAssetID == entry.id && state.isAuditionPlaying)
                            CompactSampleRow(
                                session: session,
                                entry: entry,
                                isSelected: isSelected,
                                isPlaying: isPlaying,
                                isRenaming: renamingAssetID == entry.id,
                                renameDraft: $renameDraft,
                                renameFocused: $renameFocused,
                                audition: audition,
                                onSelectAndAudition: {
                                    closeActiveRenameIfNeeded(except: entry.id)
                                    state.selectedAssetID = entry.id
                                    state.focusedSleeveID = entry.sleeve.id
                                    audition.audition(entry.asset, in: session)
                                },
                                onToggleAudition: {
                                    closeActiveRenameIfNeeded(except: entry.id)
                                    state.selectedAssetID = entry.id
                                    state.focusedSleeveID = entry.sleeve.id
                                    audition.toggle(entry.asset, in: session)
                                },
                                onBeginRename: {
                                    closeActiveRenameIfNeeded(except: entry.id)
                                    state.selectedAssetID = entry.id
                                    state.focusedSleeveID = entry.sleeve.id
                                    renameDraft = entry.asset.name
                                    renamingAssetID = entry.id
                                    renameFocused = true
                                },
                                onCommitRename: { commitRename(for: entry.id) },
                                onCancelRename: { cancelRename() },
                                onToggleFavorite: {
                                    session.library.update(entry.id) { $0.isFavorite.toggle() }
                                },
                                onOpenTagEditor: {
                                    closeActiveRenameIfNeeded(except: nil)
                                    state.selectedAssetID = entry.id
                                    state.focusedSleeveID = entry.sleeve.id
                                    tagEditorAssetID = entry.id
                                },
                                onAssignToPad: { whole in
                                    CrateSampleActions.assign(entry.asset, whole: whole, in: session)
                                },
                                onEditInDeck: {
                                    CrateSampleActions.openInDeck(entry.asset, audition: audition, in: session)
                                },
                                onRevealInFinder: {
                                    CrateSampleActions.revealInFinder(entry.asset, in: session)
                                },
                                onDelete: { onRequestDelete([entry.asset]) }
                            )
                            .id(entry.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: state.selectedAssetID) { _, newID in
                    if let newID {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
            Rectangle().fill(SK.hairline).frame(height: 1)
            bottomBar(selectedEntry: selected)
        }
        .onChange(of: renameFocused) { oldFocused, newFocused in
            if oldFocused && !newFocused, let id = renamingAssetID {
                commitRename(for: id)
            }
        }
    }

    // MARK: Sortable Header

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 22, height: 1)
            headerButton("采样名称", column: .name, alignment: .leading)
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            Text("波形")
                .font(SK.label)
                .foregroundStyle(SK.inkTertiary)
                .frame(width: 78, alignment: .leading)
            headerButton("歌曲 / 来源", column: .source, alignment: .leading)
                .frame(width: 160, alignment: .leading)
            headerButton("歌手", column: .artist, alignment: .leading)
                .frame(width: 118, alignment: .leading)
            headerButton("时长", column: .duration, alignment: .trailing)
                .frame(width: 52, alignment: .trailing)
            headerButton("BPM", column: .bpm, alignment: .trailing)
                .frame(width: 48, alignment: .trailing)
            headerButton("调性", column: .key, alignment: .trailing)
                .frame(width: 62, alignment: .trailing)
            Text("标签")
                .font(SK.label)
                .foregroundStyle(SK.inkTertiary)
                .padding(.leading, 8)
                .frame(width: 128, alignment: .leading)
            headerButton("使用", column: .uses, alignment: .trailing)
                .frame(width: 44, alignment: .trailing)
            Color.clear.frame(width: 28, height: 1)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Color(hex: 0x1A1816))
    }

    private func headerButton(_ title: String, column: CrateListColumn, alignment: Alignment) -> some View {
        let isActive = (state.listSortColumn == column)
        return Button {
            closeActiveRenameIfNeeded(except: nil)
            if state.listSortColumn == column {
                state.listSortAscending.toggle()
            } else {
                state.listSortColumn = column
                state.listSortAscending = true
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(SK.label)
                    .foregroundStyle(isActive ? SK.ivory : SK.inkTertiary)
                if isActive {
                    Image(systemName: state.listSortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(SK.amber)
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Bottom Action Bar

    private func bottomBar(selectedEntry: CrateListRowEntry?) -> some View {
        HStack(spacing: 8) {
            if let entry = selectedEntry {
                let hasSlices = CrateSampleActions.hasMultipleSlices(entry.asset)
                Text("\(entry.asset.name)")
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                    .lineLimit(1)
                if entry.asset.source.kind == .song {
                    Text("原曲 \(CrateFormatters.sourceOffset(entry.asset.sourceOffset))")
                        .font(SK.readout)
                        .foregroundStyle(SK.inkTertiary)
                }
                Spacer(minLength: 8)

                Button(hasSlices ? "切片铺到打击垫" : "铺到打击垫") {
                    CrateSampleActions.assign(entry.asset, whole: false, in: session)
                }
                .buttonStyle(.skKey(light: SK.amber, padding: 10))

                Button("在波形台中编辑") {
                    CrateSampleActions.openInDeck(entry.asset, audition: audition, in: session)
                }
                .buttonStyle(.skKey(padding: 10))

                SKIconKey(systemName: "tag", help: "编辑标签", isOn: tagEditorAssetID == entry.id) {
                    tagEditorAssetID = (tagEditorAssetID == entry.id) ? nil : entry.id
                }
                .popover(isPresented: Binding(
                    get: { tagEditorAssetID == entry.id },
                    set: { if !$0 { tagEditorAssetID = nil } }
                ), arrowEdge: .top) {
                    SampleTagEditorPopover(session: session, assetID: entry.id)
                }

                SKIconKey(systemName: "folder", help: "在访达中显示") {
                    CrateSampleActions.revealInFinder(entry.asset, in: session)
                }
                SKIconKey(systemName: "trash", help: "移到废纸篓", light: SK.accent) {
                    onRequestDelete([entry.asset])
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color(hex: 0x1A1816))
    }

    // MARK: Helpers

    private func closeActiveRenameIfNeeded(except targetID: UUID?) {
        guard let active = renamingAssetID, active != targetID else { return }
        commitRename(for: active)
    }

    private func cancelRename() {
        renamingAssetID = nil
        renameFocused = false
    }

    private func commitRename(for id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingAssetID = nil
        renameFocused = false
        guard !trimmed.isEmpty else { return }
        session.library.update(id) { $0.name = trimmed }
    }
}

private struct CompactSampleRow: View {
    let session: SamplerSession
    let entry: CrateListRowEntry
    let isSelected: Bool
    let isPlaying: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    var renameFocused: FocusState<Bool>.Binding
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
    @State private var thumb: CGImage?

    private var thumbTaskID: String {
        let coverPart = entry.sleeve.coverURL?.lastPathComponent ?? "gen"
        let bpmPart = entry.sleeve.assets.first?.bpm.map { String(format: "%.1f", $0) } ?? "-"
        let keyPart = entry.sleeve.assets.first?.key?.camelot ?? "-"
        return "\(entry.sleeve.id)|\(coverPart)|\(entry.sleeve.assets.count)|\(bpmPart)|\(keyPart)"
    }

    var body: some View {
        let asset = entry.asset
        let hasSlices = CrateSampleActions.hasMultipleSlices(asset)
        HStack(spacing: 10) {
            // Cover miniature / active speaker icon
            ZStack {
                if let thumb {
                    Image(decorative: thumb, scale: 2.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(hex: 0x262321))
                        .frame(width: 22, height: 22)
                }
                if isPlaying {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.black.opacity(0.65))
                        .frame(width: 22, height: 22)
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(SK.accent)
                }
            }
            .frame(width: 22, height: 22)

            // Sample name
            Group {
                if isRenaming {
                    TextField("", text: $renameDraft)
                        .textFieldStyle(.plain)
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ivory)
                        .focused(renameFocused)
                        .onSubmit(onCommitRename)
                        .onExitCommand(perform: onCancelRename)
                        .padding(.horizontal, 4)
                        .background(SK.screen, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Text(asset.name)
                        .font(isSelected ? SK.bodyStrong : SK.body)
                        .foregroundStyle(isPlaying ? SK.ivory : SK.ink)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            MiniSampleWaveformView(
                asset: asset,
                session: session,
                audition: audition,
                isPlaying: isPlaying,
                isSelected: isSelected
            )
            .frame(width: 78, height: 20)

            Text(asset.source.title)
                .font(SK.body)
                .foregroundStyle(SK.inkSecondary)
                .lineLimit(1)
                .frame(width: 160, alignment: .leading)

            Text(asset.source.artist.isEmpty ? CrateFormatters.kindTitle(asset.source.kind) : asset.source.artist)
                .font(SK.body)
                .foregroundStyle(SK.inkSecondary)
                .lineLimit(1)
                .frame(width: 118, alignment: .leading)

            Text(CrateFormatters.duration(asset.duration))
                .font(SK.readout)
                .foregroundStyle(SK.inkSecondary)
                .frame(width: 52, alignment: .trailing)

            Text(CrateFormatters.bpm(asset.bpm))
                .font(SK.readout)
                .foregroundStyle(asset.bpm == nil ? SK.inkDisabled : SK.inkSecondary)
                .frame(width: 48, alignment: .trailing)

            Text(CrateFormatters.keyPair(asset.key))
                .font(SK.readout)
                .foregroundStyle(asset.key == nil ? SK.inkDisabled : SK.amber.opacity(0.9))
                .frame(width: 62, alignment: .trailing)

            Text(CrateFormatters.uniqueTags(asset.tags).prefix(2).map { "#\($0)" }.joined(separator: " "))
                .font(SK.caption)
                .foregroundStyle(SK.inkSecondary)
                .lineLimit(1)
                .padding(.leading, 8)
                .frame(width: 128, alignment: .leading)

            Text(asset.useCount > 0 ? "\(asset.useCount)" : "—")
                .font(SK.readout)
                .foregroundStyle(asset.useCount > 0 ? SK.inkSecondary : SK.inkDisabled)
                .frame(width: 44, alignment: .trailing)

            Color.clear.frame(width: 28, height: 1)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background {
            if isSelected {
                Color(hex: 0x292522)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(isPlaying ? SK.accent : SK.amber).frame(width: 2)
                    }
            } else if isHovered {
                Color.white.opacity(0.035)
            }
        }
        .overlay {
            if !isRenaming {
                CrateRowDragOverlay(
                    session: session,
                    asset: asset,
                    thumbnail: thumb ?? SleeveArtworkStore.shared.cachedArtAnySize(for: entry.sleeve)?.image,
                    onClick: onSelectAndAudition,
                    onDoubleClick: onBeginRename
                )
                .padding(.trailing, 34)
            }
        }
        .overlay(alignment: .trailing) {
            Button(action: onToggleFavorite) {
                Image(systemName: asset.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(asset.isFavorite ? SK.amber : (isHovered ? SK.inkSecondary : SK.inkDisabled))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(asset.isFavorite ? "取消收藏" : "收藏")
            .padding(.trailing, 10)
        }
        .onHover { isHovered = $0 }
        .task(id: thumbTaskID) {
            if let hit = SleeveArtworkStore.shared.cachedArtAnySize(for: entry.sleeve) {
                thumb = hit.image
                return
            }
            let resolved = await SleeveArtworkStore.shared.art(for: entry.sleeve, pixelSize: 384)
            guard !Task.isCancelled else { return }
            thumb = resolved?.image
        }
        .contextMenu {
            Button(isPlaying ? "停止试听" : "试听") { onToggleAudition() }
            Divider()
            if hasSlices {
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
        .accessibilityLabel(Text("\(asset.name)，\(asset.source.title)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "试听") { onSelectAndAudition() }
    }
}
