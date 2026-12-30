import AppKit
import SamplerCore
import SwiftUI

/// Hardware step sequencer & melodic piano-roll module: pattern tabs, mode toggle,
/// bar/grid controls, 60 fps step grid or 4-octave piano roll, and toggleable velocity lane.
struct StepSequencerView: View {
    private enum ScaleGuideChoice: Equatable {
        case off
        case followDeck
        case custom(MusicalKey)
    }

    let session: SamplerSession

    @State private var showVelocityLane = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var scaleGuide: ScaleGuideChoice = .off
    @State private var renamingPatternID: UUID?
    @State private var renameDraft = ""
    @FocusState private var isRenameFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            patternStrip
            controlsBar
            if session.sequencerMode == .pianoRoll {
                pianoRollBar
                PianoRollCanvas(session: session, model: pianoRollModel, onZoomChange: { next in
                    zoomScale = min(max(next, 0.5), 2.5)
                })
                .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
                .skWell()
            } else {
                StepGridCanvas(session: session, model: gridModel, onZoomChange: { next in
                    zoomScale = min(max(next, 0.5), 2.5)
                })
                .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
                .skWell()
            }
        }
        .padding(SK.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skModule(isFocused: session.playbackFocus == .sequencer)
        .background {
            ModuleFocusCatcher {
                if session.playbackFocus != .sequencer {
                    session.playbackFocus = .sequencer
                }
            }
        }
    }

    // MARK: - Pattern Tabs

    private var patternStrip: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                if session.playbackFocus == .sequencer {
                    SKLamp(isOn: true, color: SK.amber)
                }
                Text("音序器")
                    .font(SK.moduleTitle)
                    .foregroundStyle(session.playbackFocus == .sequencer ? SK.ivory : SK.inkSecondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(session.project.patterns) { pattern in
                        PatternTabButton(
                            pattern: pattern,
                            isSelected: session.selectedPatternID == pattern.id,
                            isPlaying: session.isPlaying && session.selectedPatternID == pattern.id && !session.isSongMode,
                            isQueued: session.queuedPatternID == pattern.id,
                            isRenaming: renamingPatternID == pattern.id,
                            renameDraft: $renameDraft,
                            isRenameFocused: $isRenameFocused,
                            canDelete: session.project.patterns.count > 1,
                            onSelect: { session.selectPattern(pattern.id) },
                            onBeginRename: { beginRename(pattern) },
                            onCommitRename: { commitRename(pattern.id) },
                            onCancelRename: { renamingPatternID = nil },
                            onDuplicate: { session.addPattern(duplicating: pattern.id) },
                            onChangeColor: { colorIndex in
                                session.edit { project in
                                    if let idx = project.patternIndex(pattern.id) {
                                        project.patterns[idx].colorIndex = colorIndex
                                    }
                                }
                            },
                            onDelete: { session.removePattern(pattern.id) }
                        )
                    }
                }
                .padding(2)
            }
            .frame(height: SK.keyHeight + 2)
            .skWell(radius: SK.keyRadius + 1)

            SKIconKey(systemName: "plus", help: "新建节奏型", size: 11) {
                session.addPattern()
            }
            .disabled(session.project.patterns.count >= SamplerConstants.maxPatterns)

            SKSegmented(
                options: SequencerViewMode.allCases,
                selection: Binding(
                    get: { session.sequencerMode },
                    set: { mode in
                        session.playbackFocus = .sequencer
                        session.sequencerMode = mode
                    }
                ),
                light: SK.amber,
                horizontalPadding: 7
            ) { mode in
                switch mode {
                case .steps: return String(localized: "步进")
                case .pianoRoll: return String(localized: "钢琴卷帘")
                }
            }
            .fixedSize()
            .accessibilityLabel("音序器视图模式")
        }
    }

    // MARK: - Piano Roll Context Bar

    private var activeScaleHighlight: MusicalKey? {
        switch scaleGuide {
        case .off:
            return nil
        case .followDeck:
            guard let detected = session.deck.key?.key else { return nil }
            let shift = Int(session.deck.pitchSemitones.rounded())
            return shift == 0 ? detected : detected.transposed(by: shift)
        case .custom(let key):
            return key
        }
    }

    private var pianoRollBar: some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let padColor = SK.padColor(settings.colorIndex)
        let isPoly = !settings.mono
        let hasPadNotes = session.selectedPattern.events.contains { $0.pad == pad }
        let scale = activeScaleHighlight

        return HStack(spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(padColor)
                    .frame(width: 7, height: 7)
                Text(session.padName(pad))
                    .font(SK.label)
                    .foregroundStyle(settings.isEmpty ? SK.inkTertiary : SK.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if settings.playMode == .oneShot {
                    Text("单次")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(SK.inkTertiary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(Color.white.opacity(0.05))
                        }
                        .fixedSize()
                        .help("单次（One-Shot）模式会自然播完采样尾音；在右侧切换到「按住」模式可用音符长度精确控制释音")
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                session.setPadMono(!settings.mono, for: pad)
            } label: {
                Text(isPoly ? "复音" : "单音")
                    .fixedSize()
            }
            .buttonStyle(.skKey(isOn: isPoly, light: SK.amber, padding: 7))
            .fixedSize()
            .help(isPoly
                  ? "当前为复音模式：支持同一打击垫同时发声多个音高组成和弦"
                  : "当前为单音模式：新音符会截断前一个音符；点击切换为复音以支持和弦")
            .accessibilityAddTraits(isPoly ? .isSelected : [])

            Button {
                session.playbackFocus = .sequencer
                session.isPianoKeyboardInputOn.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "pianokeys")
                        .font(.system(size: 10, weight: .semibold))
                    Text(session.isPianoKeyboardInputOn ? "C\(3 + session.pianoOctaveOffset)" : "琴键")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(isOn: session.isPianoKeyboardInputOn, light: SK.amber, padding: 7))
            .fixedSize()
            .help("电脑键盘钢琴弹奏：A–L 为白键，W–O 为黑键，Z/X 切换八度；开启录制后可直接弹奏录入旋律与和弦")
            .accessibilityAddTraits(session.isPianoKeyboardInputOn ? .isSelected : [])

            SKMenuKey(
                isOn: scale != nil,
                light: SK.amber,
                horizontalPadding: 7,
                helpText: "高亮指定调式的音阶行，方便快速写出不跑调的旋律与和弦",
                makeMenu: buildScaleMenu
            ) {
                HStack(spacing: 3) {
                    Text(scale?.name ?? String(localized: "调式"))
                        .font(scale != nil ? SK.readout : SK.label)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel("调式参考")

            SKMenuKey(
                horizontalPadding: 7,
                isEnabled: hasPadNotes,
                helpText: "将当前打击垫在钢琴卷帘中的全部音符整体移调",
                makeMenu: buildTransposeMenu
            ) {
                HStack(spacing: 3) {
                    Text("移调")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel("整体移调")
        }
        .frame(height: SK.keyHeight)
    }

    private func buildScaleMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addActionItem(title: String(localized: "关闭调式高亮"), checked: scaleGuide == .off) {
            scaleGuide = .off
        }
        if let deckKey = session.deck.key?.key {
            let shift = Int(session.deck.pitchSemitones.rounded())
            let shown = shift == 0 ? deckKey : deckKey.transposed(by: shift)
            menu.addActionItem(
                title: String(localized: "跟随波形台调性（\(shown.name)）"),
                checked: scaleGuide == .followDeck
            ) {
                scaleGuide = .followDeck
            }
        }
        menu.addItem(.separator())

        let majorItem = NSMenuItem(title: String(localized: "大调（Major）"), action: nil, keyEquivalent: "")
        let majorMenu = NSMenu()
        for tonic in 0..<12 {
            let key = MusicalKey(tonic: tonic, isMinor: false)
            majorMenu.addActionItem(title: key.name, checked: scaleGuide == .custom(key)) {
                scaleGuide = .custom(key)
            }
        }
        majorItem.submenu = majorMenu
        menu.addItem(majorItem)

        let minorItem = NSMenuItem(title: String(localized: "小调（Minor）"), action: nil, keyEquivalent: "")
        let minorMenu = NSMenu()
        for tonic in 0..<12 {
            let key = MusicalKey(tonic: tonic, isMinor: true)
            minorMenu.addActionItem(title: key.name, checked: scaleGuide == .custom(key)) {
                scaleGuide = .custom(key)
            }
        }
        minorItem.submenu = minorMenu
        menu.addItem(minorItem)
        return menu
    }

    private func buildTransposeMenu() -> NSMenu {
        let menu = NSMenu()
        let pad = session.selectedPad
        menu.addActionItem(title: String(localized: "升一个八度 (+12 st)")) {
            session.transposePadNotes(pad: pad, delta: 12)
        }
        menu.addActionItem(title: String(localized: "降一个八度 (-12 st)")) {
            session.transposePadNotes(pad: pad, delta: -12)
        }
        menu.addItem(.separator())
        menu.addActionItem(title: String(localized: "升半音 (+1 st)")) {
            session.transposePadNotes(pad: pad, delta: 1)
        }
        menu.addActionItem(title: String(localized: "降半音 (-1 st)")) {
            session.transposePadNotes(pad: pad, delta: -1)
        }
        return menu
    }

    // MARK: - Bars, Grid, Quantize, Clear, Velocity Lane

    private var controlsBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                Text("小节")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                SKSegmented(
                    options: [1, 2, 4, 8],
                    selection: Binding(
                        get: { session.selectedPattern.bars },
                        set: {
                            session.playbackFocus = .sequencer
                            session.setPatternBars($0)
                        }
                    ),
                    light: SK.ivory,
                    horizontalPadding: 7
                ) { bars in
                    "\(bars)"
                }
                .accessibilityLabel("节奏型小节数")
            }

            SKMenuKey(horizontalPadding: 7, helpText: "步进网格精度", makeMenu: buildGridMenu) {
                HStack(spacing: 3) {
                    Text(session.grid.label)
                        .font(SK.readout)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel(Text("步进网格：\(session.grid.label)"))

            HStack(spacing: 2) {
                SKIconKey(systemName: "minus", help: "缩小步进网格（也可双指捏合或 ⌘+滚轮）", size: 10) {
                    zoomScale = max(0.5, (zoomScale - 0.25).roundedToQuarter)
                }
                .disabled(zoomScale <= 0.51)

                SKIconKey(systemName: "plus", help: "放大步进网格（也可双指捏合或 ⌘+滚轮）", size: 10) {
                    zoomScale = min(2.5, (zoomScale + 0.25).roundedToQuarter)
                }
                .disabled(zoomScale >= 2.49)
            }

            if session.sequencerStartTick > 0 {
                Button {
                    session.setSequencerStart(tick: 0)
                } label: {
                    Text(SequencerFormat.barBeatSixteenth(tick: Double(session.sequencerStartTick)))
                        .font(SK.readout)
                        .fixedSize()
                }
                .buttonStyle(.skKey(isOn: true, light: SK.amber, padding: 6))
                .fixedSize()
                .help("当前初始播放位置，点击复位到 01.1.1（点击或拖动节拍标尺可自由调整初始位置）")
                .accessibilityLabel("复位音序器初始位置")
            }

            Spacer(minLength: 2)

            SKMenuKey(
                horizontalPadding: 7,
                isEnabled: !session.selectedPattern.events.isEmpty,
                helpText: "将当前节奏型音符对齐至当前网格",
                makeMenu: buildQuantizeMenu
            ) {
                HStack(spacing: 3) {
                    Text("量化")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel("量化节奏型")

            SKMenuKey(
                horizontalPadding: 7,
                isEnabled: !session.selectedPattern.events.isEmpty,
                helpText: "清空当前打击垫或整个节奏型的音符",
                makeMenu: buildClearMenu
            ) {
                Text("清空")
            }
            .accessibilityLabel("清空音符")

            Button("力度") { showVelocityLane.toggle() }
                .buttonStyle(.skKey(isOn: showVelocityLane, light: SK.amber, padding: 7))
                .fixedSize()
                .help("展开或收起选中打击垫的力度编辑轨道（也可按住 Option 上下拖动已点亮的步进格）")
                .accessibilityAddTraits(showVelocityLane ? .isSelected : [])
        }
    }

    private func buildGridMenu() -> NSMenu {
        let menu = NSMenu()
        for grid in StepGrid.allCases {
            menu.addActionItem(title: grid.label, checked: session.grid == grid) {
                session.grid = grid
            }
        }
        return menu
    }

    private func buildQuantizeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addActionItem(title: String(localized: "完全量化 (100%)")) {
            session.quantizePattern(to: session.grid, strength: 1.0)
        }
        menu.addActionItem(title: String(localized: "柔化量化 (75%)")) {
            session.quantizePattern(to: session.grid, strength: 0.75)
        }
        menu.addActionItem(title: String(localized: "轻度量化 (50%)")) {
            session.quantizePattern(to: session.grid, strength: 0.5)
        }
        return menu
    }

    private func buildClearMenu() -> NSMenu {
        let menu = NSMenu()
        let padName = session.padName(session.selectedPad)
        menu.addActionItem(title: String(localized: "清空当前打击垫（\(padName)）")) {
            session.clearPattern(pad: session.selectedPad)
        }
        menu.addItem(.separator())
        menu.addActionItem(title: String(localized: "清空整个节奏型")) {
            session.clearPattern()
        }
        return menu
    }

    // MARK: - Model Construction

    private var gridModel: StepGridModel {
        let pattern = session.selectedPattern
        let bank = session.bank
        let hasSolo = session.hasSolo
        let notedPads = Set(pattern.events.map(\.pad))
        let rows: [StepGridModel.RowInfo] = (0..<SamplerConstants.padsPerBank).map { local in
            let pad = bank * SamplerConstants.padsPerBank + local
            let settings = session.project.pads[pad]
            let isSilenced = settings.mute || (hasSolo && !settings.solo)
            return StepGridModel.RowInfo(
                pad: pad,
                name: session.padName(pad),
                colorIndex: settings.colorIndex,
                isEmpty: settings.isEmpty,
                isMuted: settings.mute,
                isSolo: settings.solo,
                isSilenced: isSilenced,
                isSelected: session.selectedPad == pad,
                hasNotes: notedPads.contains(pad)
            )
        }
        return StepGridModel(
            pattern: pattern,
            grid: session.grid,
            bank: bank,
            selectedPad: session.selectedPad,
            startTick: session.sequencerStartTick,
            zoomScale: zoomScale,
            isPlaying: session.isPlaying,
            isSongMode: session.isSongMode,
            showVelocityLane: showVelocityLane,
            rows: rows
        )
    }

    private var pianoRollModel: PianoRollModel {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let isSilenced = settings.mute || (session.hasSolo && !settings.solo)
        return PianoRollModel(
            pattern: session.selectedPattern,
            grid: session.grid,
            pad: pad,
            padName: session.padName(pad),
            padColorIndex: settings.colorIndex,
            isPadEmpty: settings.isEmpty,
            isSilenced: isSilenced,
            isMono: settings.mono,
            chokeGroup: settings.chokeGroup,
            startTick: session.sequencerStartTick,
            zoomScale: zoomScale,
            isPlaying: session.isPlaying,
            isSongMode: session.isSongMode,
            showVelocityLane: showVelocityLane,
            scaleHighlight: activeScaleHighlight,
            isKeyboardInputOn: session.isPianoKeyboardInputOn,
            pianoOctaveOffset: session.pianoOctaveOffset
        )
    }

    // MARK: - Rename Helpers

    private func beginRename(_ pattern: SamplerCore.Pattern) {
        renameDraft = pattern.name
        renamingPatternID = pattern.id
        isRenameFocused = true
    }

    private func commitRename(_ id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingPatternID = nil
        guard !trimmed.isEmpty else { return }
        session.edit { project in
            if let index = project.patternIndex(id) {
                project.patterns[index].name = trimmed
            }
        }
    }
}

// MARK: - Pattern Tab

private struct PatternTabButton: View {
    let pattern: SamplerCore.Pattern
    let isSelected: Bool
    let isPlaying: Bool
    let isQueued: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    var isRenameFocused: FocusState<Bool>.Binding
    let canDelete: Bool

    let onSelect: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onDuplicate: () -> Void
    let onChangeColor: (Int) -> Void
    let onDelete: () -> Void

    @State private var blinkPhase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = SK.padColor(pattern.colorIndex)
        Group {
            if isRenaming {
                TextField("", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(SK.label)
                    .foregroundStyle(SK.ivory)
                    .focused(isRenameFocused)
                    .frame(width: 56)
                    .padding(.horizontal, 6)
                    .frame(height: SK.keyHeight - 4)
                    .skScreen(radius: SK.keyRadius - 1)
                    .onSubmit(onCommitRename)
                    .onExitCommand(perform: onCancelRename)
                    .onChange(of: isRenameFocused.wrappedValue) { _, focused in
                        if !focused, isRenaming { onCommitRename() }
                    }
            } else {
                Button(action: onSelect) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 6, height: 6)
                            .shadow(color: isPlaying ? color.opacity(0.85) : .clear, radius: 3)
                        Text(pattern.name)
                            .font(SK.label)
                            .foregroundStyle(isSelected ? SK.ivory : SK.inkSecondary)
                            .lineLimit(1)
                        if isPlaying {
                            Image(systemName: "play.fill")
                                .font(.system(size: 7.5))
                                .foregroundStyle(SK.accent)
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(height: SK.keyHeight - 4)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: SK.keyRadius - 1, style: .continuous)
                        if isSelected {
                            ZStack {
                                shape.fill(LinearGradient(colors: [SK.keyTop, SK.keyBottom], startPoint: .top, endPoint: .bottom))
                                shape.fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                            }
                            .overlay {
                                shape.strokeBorder(
                                    isQueued ? SK.amber.opacity(reduceMotion || blinkPhase ? 0.95 : 0.25) : color.opacity(0.85),
                                    lineWidth: 1.1
                                )
                            }
                            .shadow(color: color.opacity(0.24), radius: 3.5, y: 0)
                            .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                        } else if isQueued {
                            shape
                                .fill(SK.amber.opacity(reduceMotion || blinkPhase ? 0.22 : 0.06))
                                .overlay {
                                    shape.strokeBorder(SK.amber.opacity(reduceMotion || blinkPhase ? 0.9 : 0.3), lineWidth: 1)
                                }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("重命名") { onBeginRename() }
                    Button("创建副本") { onDuplicate() }
                    Menu("颜色") {
                        ForEach(0..<8, id: \.self) { index in
                            Button {
                                onChangeColor(index)
                            } label: {
                                Label {
                                    Text("颜色 \(index + 1)")
                                } icon: {
                                    Image(nsImage: SequencerFormat.colorSwatch(index))
                                }
                            }
                        }
                    }
                    Divider()
                    Button("删除", role: .destructive) { onDelete() }
                        .disabled(!canDelete)
                }
                .accessibilityLabel(Text("节奏型 \(pattern.name)\(isQueued ? String(localized: "，排队等待切换") : "")\(isPlaying ? String(localized: "，正在播放") : "")"))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .task(id: isQueued) {
            guard isQueued, !reduceMotion else {
                blinkPhase = true
                return
            }
            while !Task.isCancelled {
                blinkPhase.toggle()
                try? await Task.sleep(for: .milliseconds(260))
            }
        }
    }
}

private extension CGFloat {
    var roundedToQuarter: CGFloat {
        (self * 4).rounded() / 4
    }
}
