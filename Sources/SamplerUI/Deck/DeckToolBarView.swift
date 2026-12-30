import AppKit
import SamplerCore
import SwiftUI

/// Bottom toolbar of the waveform deck: audition, slicing, beat selection, snapping,
/// zoom, undo/redo, and the two primary actions on the right.
struct DeckToolBarView: View {
    let session: SamplerSession
    let viewport: DeckViewportCoordinator
    @Binding var transientSensitivity: Double
    let isDisabled: Bool

    @State private var showSavePopover = false
    @State private var draftName = ""
    @State private var draftTags: [String] = []
    @State private var newTagInput = ""

    private var deck: SourceDeck { session.deck }
    private var controlsDisabled: Bool { isDisabled || !deck.isReady }

    var body: some View {
        HStack(spacing: 4) {
            auditionGroup
            hairlineDivider
            slicingGroup
            hairlineDivider
            regionGroup
            hairlineDivider
            snapSelector
            hairlineDivider
            zoomAndHistoryGroup
            Spacer(minLength: 4)
            primaryActions
        }
        .frame(height: SK.keyHeight)
    }

    // MARK: - Audition & Live Chop

    private var auditionGroup: some View {
        HStack(spacing: 4) {
            Button { session.toggleDeck() } label: {
                HStack(spacing: 5) {
                    Image(systemName: session.isDeckPlaying ? "stop.fill" : "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(session.isDeckPlaying ? "停止" : "试听")
                }
                .frame(width: 42)
            }
            .buttonStyle(.skKey(isOn: session.isDeckPlaying, light: SK.accent, padding: 7))
            .disabled(controlsDisabled)
            .help("试听选区或从光标处播放（编辑采样时按空格，或随时按 Tab）")
            .accessibilityLabel(session.isDeckPlaying ? "停止试听" : "试听波形")

            SKIconKey(systemName: "repeat", help: "循环试听选区",
                      isOn: deck.isLooping, light: SK.ivory, size: 11.5) {
                session.playbackFocus = .deck
                deck.isLooping.toggle()
                session.deckSelectionChanged()
            }
            .disabled(controlsDisabled)

            Button {
                session.playbackFocus = .deck
                deck.isLiveChop.toggle()
            } label: {
                HStack(spacing: 4) {
                    SKLamp(isOn: deck.isLiveChop, color: SK.accent)
                    Text("边听边切")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(isOn: deck.isLiveChop, light: SK.accent, padding: 7))
            .fixedSize()
            .disabled(controlsDisabled)
            .help("开启后，试听过程中敲击打击垫会在播放头处落下切片标记")
            .accessibilityLabel("边听边切")
            .accessibilityAddTraits(deck.isLiveChop ? .isSelected : [])

            Button {
                session.playbackFocus = .deck
                deck.isSlicePreviewMode.toggle()
            } label: {
                HStack(spacing: 4) {
                    SKLamp(isOn: deck.isSlicePreviewMode, color: SK.amber)
                    Text("试切")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(isOn: deck.isSlicePreviewMode, light: SK.amber, padding: 7))
            .fixedSize()
            .disabled(controlsDisabled)
            .help("键盘试切模式 (P)：未铺到打击垫前，直接按 Z–4 预览切片 1–16（随时也可用 ←/→ 或 ⌥+Z–4 预览）")
            .accessibilityLabel("键盘试切预览")
            .accessibilityAddTraits(deck.isSlicePreviewMode ? .isSelected : [])
        }
    }

    // MARK: - Slicing

    private var slicingGroup: some View {
        HStack(spacing: 4) {
            Button("瞬态") {
                session.playbackFocus = .deck
                deck.sliceByTransients(sensitivity: transientSensitivity)
            }
            .buttonStyle(.skKey(padding: 7))
            .fixedSize()
            .disabled(controlsDisabled)
            .help("按检测到的瞬态强弱自动切片，配合右侧滑条实时调整密度")
            .accessibilityLabel("瞬态切片")

            DeckSensitivitySlider(
                value: $transientSensitivity,
                isEnabled: !controlsDisabled,
                onChange: { next in
                    session.playbackFocus = .deck
                    deck.sliceByTransients(sensitivity: next)
                }
            )

            DeckPopupMenuKey(
                items: {
                    [4, 8, 16, 32].map { count in
                        DeckMenuItem(title: String(localized: "等分 \(count) 份")) {
                            session.playbackFocus = .deck
                            deck.sliceEqually(count)
                        }
                    }
                },
                isEnabled: !controlsDisabled,
                padding: 7,
                help: "把当前选区（或全曲）等分为指定数量的切片",
                accessibilityLabel: "等分切片"
            ) {
                Text("等分")
            }

            SKIconKey(systemName: "trash", help: "清除所有切片标记", size: 11.5) {
                session.playbackFocus = .deck
                deck.clearMarkers()
            }
            .disabled(controlsDisabled || deck.markers.isEmpty)
        }
    }

    // MARK: - Beat Selection & Crop

    private var regionGroup: some View {
        let canSelectBeats = !controlsDisabled && (deck.tempo?.bpm ?? 0) > 0
        return HStack(spacing: 4) {
            DeckPopupMenuKey(
                items: {
                    [1, 2, 4, 8].map { beats in
                        DeckMenuItem(title: String(localized: "选取 \(beats) 拍")) {
                            session.playbackFocus = .deck
                            deck.clearAuditionFocus()
                            deck.selectBeats(beats, from: deck.cursor)
                            session.deckSelectionChanged()
                        }
                    }
                },
                isEnabled: canSelectBeats,
                padding: 7,
                help: canSelectBeats ? "从当前光标处按 BPM 选取整拍长度" : "需要已知 BPM 才能按拍选取",
                accessibilityLabel: "按拍选取"
            ) {
                Text("选拍")
            }

            Button {
                Task { _ = await session.cropDeckToSelection() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "scissors")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("裁剪")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(light: SK.amber, padding: 7))
            .fixedSize()
            .disabled(controlsDisabled || !deck.canCrop)
            .help("保留当前选区并裁去多余部分，将长采样裁剪为短采样（支持 ⌘Z 撤销）")
            .accessibilityLabel("裁剪为短采样")
        }
    }

    // MARK: - Snap Mode

    private var snapSelector: some View {
        SKSegmented(
            options: SnapMode.allCases,
            selection: Binding(get: { deck.snap }, set: { deck.snap = $0 }),
            light: SK.ivory,
            horizontalPadding: 6
        ) { DeckFormatting.snapShortTitle($0) }
        .fixedSize()
        .disabled(controlsDisabled)
        .opacity(controlsDisabled ? 0.45 : 1)
        .help("拖动选区与切片时的吸附方式（按住 ⌘ 临时关闭吸附）")
        .accessibilityLabel("吸附模式")
        .accessibilityValue(DeckFormatting.snapFullTitle(deck.snap))
    }

    // MARK: - Zoom & Deck Undo/Redo

    private var zoomAndHistoryGroup: some View {
        HStack(spacing: 4) {
            SKIconKey(systemName: "viewfinder", help: "缩放至当前选区", size: 11.5) {
                viewport.zoomToSelection(in: deck)
            }
            .disabled(controlsDisabled || deck.selection == nil)

            SKIconKey(systemName: "arrow.up.left.and.arrow.down.right", help: "缩放显示全曲", size: 11) {
                viewport.zoomToWholeSong(in: deck)
            }
            .disabled(controlsDisabled)

            SKIconKey(systemName: "arrow.uturn.backward", help: "撤销波形台选区或切片编辑", size: 11.5) {
                deck.undo()
                session.deckSelectionChanged()
            }
            .disabled(controlsDisabled || !deck.canUndo)

            SKIconKey(systemName: "arrow.uturn.forward", help: "重做波形台选区或切片编辑", size: 11.5) {
                deck.redo()
                session.deckSelectionChanged()
            }
            .disabled(controlsDisabled || !deck.canRedo)
        }
    }

    // MARK: - Primary Actions (Right Side)

    private var primaryActions: some View {
        let isEditing = deck.editingAssetID != nil
        return HStack(spacing: 4) {
            HStack(spacing: 2) {
                Button {
                    if NSEvent.modifierFlags.contains(.option) {
                        openSavePopover()
                    } else {
                        Task { await session.saveSample() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isEditing ? "square.and.arrow.down.on.square" : "tray.and.arrow.down")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(isEditing ? "更新" : "存库")
                    }
                    .fixedSize()
                }
                .buttonStyle(.skKey(light: SK.ivory, padding: 7))
                .fixedSize()
                .disabled(controlsDisabled)
                .help(isEditing
                      ? "更新唱片箱中当前采样的边界与切片（按住 ⌥ 可修改名称与标签）"
                      : "将当前选区与切片存入唱片箱（按住 ⌥ 可设置名称与标签）")

                Button(action: openSavePopover) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 9)
                }
                .buttonStyle(.skKey(light: SK.ivory, padding: 4))
                .fixedSize()
                .disabled(controlsDisabled)
                .help("设置采样名称与标签后再存入唱片箱")
                .accessibilityLabel("自定义采样名称与标签")
            }
            .popover(isPresented: $showSavePopover, arrowEdge: .bottom) {
                savePopoverContent
            }

            HStack(spacing: 2) {
                Button {
                    let group = session.nextUnusedChokeGroup()
                    Task { await session.sendSlicesToPads(chokeGroup: group) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(controlsDisabled ? SK.inkDisabled : SK.amber)
                        Text("分组到Pad")
                    }
                    .fixedSize()
                }
                .buttonStyle(.skKey(light: SK.amber, padding: 7))
                .fixedSize()
                .disabled(controlsDisabled)
                .help("保存并把切片铺到当前库，自动归入同一分组（同组发声互斥且参数同步）")
                .accessibilityLabel("分组到打击垫")

                SKMenuKey(
                    light: SK.amber,
                    horizontalPadding: 4,
                    isEnabled: !controlsDisabled,
                    helpText: "选择具体分组编号（组 1–8）并铺到打击垫",
                    makeMenu: buildSendToPadsMenu
                ) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 9)
                }
                .accessibilityLabel("选择分组并铺到打击垫")
            }

            Button {
                Task { await session.sendSlicesToPads(chokeGroup: 0) }
            } label: {
                Text("不分组到Pad")
                    .fixedSize()
            }
            .buttonStyle(.skKey(light: SK.ivory, padding: 7))
            .fixedSize()
            .disabled(controlsDisabled)
            .help("保存并把切片铺到当前库，不归入分组（各打击垫独立发声且独立调参）")
            .accessibilityLabel("不分组到打击垫")
        }
        .fixedSize()
    }

    private func buildSendToPadsMenu() -> NSMenu {
        let menu = NSMenu()
        let nextGroup = session.nextUnusedChokeGroup()
        menu.addActionItem(
            title: String(localized: "自动归入空闲分组（组 \(nextGroup)）"),
            image: SequencerFormat.colorSwatch(nextGroup - 1)
        ) {
            Task { await session.sendSlicesToPads(chokeGroup: nextGroup) }
        }
        menu.addItem(.separator())
        for group in 1...SamplerConstants.chokeGroupCount {
            let count = session.chokeGroupMembers(group).count
            let title = count > 0
                ? String(localized: "归入组 \(group)（已有 \(count) 个）")
                : String(localized: "归入组 \(group)")
            menu.addActionItem(title: title, image: SequencerFormat.colorSwatch(group - 1)) {
                Task { await session.sendSlicesToPads(chokeGroup: group) }
            }
        }
        return menu
    }

    private func openSavePopover() {
        if let id = deck.editingAssetID, let asset = session.library.asset(id) {
            draftName = asset.name
            draftTags = asset.tags
        } else {
            draftName = session.suggestedSampleName
            draftTags = []
        }
        newTagInput = ""
        showSavePopover = true
    }

    private var savePopoverContent: some View {
        let isEditing = deck.editingAssetID != nil
        return VStack(alignment: .leading, spacing: 10) {
            Text(isEditing ? "更新采样信息" : "存入唱片箱")
                .font(SK.bodyStrong)
                .foregroundStyle(SK.ink)

            VStack(alignment: .leading, spacing: 4) {
                Text("名称")
                    .font(SK.label)
                    .foregroundStyle(SK.inkSecondary)
                TextField("输入采样名称", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(SK.body)
                    .foregroundStyle(SK.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .skWell(radius: SK.keyRadius)
                    .onSubmit { commitSavePopover() }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("标签")
                    .font(SK.label)
                    .foregroundStyle(SK.inkSecondary)

                HStack(spacing: 6) {
                    TextField("输入标签后回车添加", text: $newTagInput)
                        .textFieldStyle(.plain)
                        .font(SK.body)
                        .foregroundStyle(SK.ink)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .skWell(radius: SK.keyRadius)
                        .onSubmit { appendDraftTag() }
                    Button("添加") { appendDraftTag() }
                        .buttonStyle(.skKey(padding: 8))
                        .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !draftTags.isEmpty {
                    FlowTagsRow(tags: draftTags, isRemovable: true) { tag in
                        draftTags.removeAll { $0 == tag }
                    }
                }

                let suggestions = session.library.tags
                    .map(\.name)
                    .filter { !draftTags.contains($0) }
                    .prefix(8)
                if !suggestions.isEmpty {
                    Text("常用标签")
                        .font(SK.caption)
                        .foregroundStyle(SK.inkTertiary)
                    FlowTagsRow(tags: Array(suggestions), isRemovable: false) { tag in
                        if !draftTags.contains(tag) { draftTags.append(tag) }
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消") { showSavePopover = false }
                    .buttonStyle(.skKey())
                Button(isEditing ? "更新采样" : "保存") { commitSavePopover() }
                    .buttonStyle(.skKey(isOn: true, light: SK.amber))
            }
        }
        .padding(14)
        .frame(width: 288)
        .background(SK.panelBottom)
    }

    private func appendDraftTag() {
        let parts = newTagInput
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for tag in parts where !draftTags.contains(tag) {
            draftTags.append(tag)
        }
        newTagInput = ""
    }

    private func commitSavePopover() {
        appendDraftTag()
        let cleaned = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleaned.isEmpty ? nil : cleaned
        let tags = draftTags
        showSavePopover = false
        Task { await session.saveSample(name: finalName, tags: tags) }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(SK.hairline)
            .frame(width: 1, height: 16)
            .accessibilityHidden(true)
    }
}

// MARK: - Transient Sensitivity Slider

/// Recessed hardware fader for live transient slicing sensitivity (0...1).
private struct DeckSensitivitySlider: View {
    @Binding var value: Double
    var isEnabled: Bool
    let onChange: (Double) -> Void

    @State private var isDragging = false
    @State private var startValue = 0.5
    @State private var draggedPoints: CGFloat = 0

    private let trackWidth: CGFloat = 46

    var body: some View {
        GeometryReader { proxy in
            let w = max(proxy.size.width, 1)
            let clamped = min(max(value, 0), 1)
            let fillW = max(CGFloat(clamped) * (w - 8), 0)
            let thumbX = 4 + fillW

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(SK.screen)
                    .frame(height: 6)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(SK.hairline, lineWidth: 1)
                    }

                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(isEnabled ? SK.amber.opacity(isDragging ? 1 : 0.85) : SK.inkDisabled)
                    .frame(width: max(fillW, 2), height: 4)
                    .padding(.leading, 1)

                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(LinearGradient(colors: [SK.ivory, Color(hex: 0xC8C0B4)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 7, height: 14)
                    .overlay {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .stroke(SK.seam, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
                    .offset(x: thumbX - 3.5)
                    .opacity(isEnabled ? 1 : 0.35)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                SKDragSurface(
                    capturesPointer: false,
                    cursor: .resizeLeftRight,
                    onBegin: {
                        startValue = value
                        draggedPoints = 0
                        isDragging = true
                    },
                    onDrag: { delta in
                        draggedPoints += delta.x * (delta.isFine ? 0.2 : 1)
                        let next = min(max(startValue + Double(draggedPoints / max(w - 8, 1)), 0), 1)
                        value = next
                        onChange(next)
                    },
                    onEnd: { isDragging = false },
                    onDoubleClick: {
                        value = 0.55
                        onChange(0.55)
                    },
                    onScroll: { step, fine in
                        let next = min(max(value + Double(step) / (fine ? 800 : 120), 0), 1)
                        value = next
                        onChange(next)
                    }
                )
            }
        }
        .frame(width: trackWidth, height: SK.keyHeight)
        .padding(.horizontal, 4)
        .skWell(radius: SK.keyRadius)
        .allowsHitTesting(isEnabled)
        .help("拖动或滚轮实时调节瞬态切片灵敏度（双击复位，Shift 精调）")
        .accessibilityElement()
        .accessibilityLabel("瞬态切片灵敏度")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            let next = min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1)
            value = next
            onChange(next)
        }
    }
}

// MARK: - Tag Chips inside Save Popover

private struct FlowTagsRow: View {
    let tags: [String]
    let isRemovable: Bool
    let action: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(tags, id: \.self) { tag in
                    Button { action(tag) } label: {
                        HStack(spacing: 4) {
                            Text(tag)
                            if isRemovable {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(SK.inkSecondary)
                            }
                        }
                        .font(SK.caption)
                        .foregroundStyle(isRemovable ? SK.ivory : SK.inkSecondary)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isRemovable ? SK.keyTop : SK.well)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(SK.hairline, lineWidth: 1)
                                }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
