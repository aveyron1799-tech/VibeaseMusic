import AppKit
import SamplerCore
import SwiftUI

/// Hardware step sequencer module: pattern tabs, bar/grid controls, fixed 16-pad column,
/// layer-backed 60 fps step grid, and toggleable velocity lane.
struct StepSequencerView: View {
    let session: SamplerSession

    @State private var showVelocityLane = false
    @State private var renamingPatternID: UUID?
    @State private var renameDraft = ""
    @FocusState private var isRenameFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            patternStrip
            controlsBar
            StepGridCanvas(session: session, model: gridModel)
                .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
                .skWell()
        }
        .padding(SK.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skModule()
    }

    // MARK: - Pattern Tabs

    private var patternStrip: some View {
        HStack(spacing: 6) {
            Text("音序器")
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)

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
        }
    }

    // MARK: - Bars, Grid, Quantize, Clear, Velocity Lane

    private var controlsBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text("小节")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                SKSegmented(
                    options: [1, 2, 4, 8],
                    selection: Binding(
                        get: { session.selectedPattern.bars },
                        set: { session.setPatternBars($0) }
                    ),
                    light: SK.ivory
                ) { bars in
                    "\(bars)"
                }
                .accessibilityLabel("节奏型小节数")
            }

            SKMenuKey(horizontalPadding: 8, helpText: "步进网格精度", makeMenu: buildGridMenu) {
                HStack(spacing: 4) {
                    Text(session.grid.label)
                        .font(SK.readout)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel(Text("步进网格：\(session.grid.label)"))

            Spacer(minLength: 2)

            SKMenuKey(
                horizontalPadding: 8,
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
                horizontalPadding: 8,
                isEnabled: !session.selectedPattern.events.isEmpty,
                helpText: "清空当前打击垫或整个节奏型的音符",
                makeMenu: buildClearMenu
            ) {
                Text("清空")
            }
            .accessibilityLabel("清空音符")

            Button("力度") { showVelocityLane.toggle() }
                .buttonStyle(.skKey(isOn: showVelocityLane, light: SK.amber, padding: 8))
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
            isPlaying: session.isPlaying,
            isSongMode: session.isSongMode,
            showVelocityLane: showVelocityLane,
            rows: rows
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
                            shape
                                .fill(LinearGradient(colors: [SK.keyTop, SK.keyBottom], startPoint: .top, endPoint: .bottom))
                                .overlay {
                                    shape.strokeBorder(
                                        isQueued ? SK.amber.opacity(reduceMotion || blinkPhase ? 0.95 : 0.25) : color.opacity(0.65),
                                        lineWidth: 1
                                    )
                                }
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
