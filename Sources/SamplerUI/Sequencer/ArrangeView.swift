import SamplerCore
import SwiftUI

/// Song mode arranger: pattern palette on the left, bar timeline with ghost repeats and
/// drag-and-drop editing in the centre, and a per-pad mute grid for the selected section.
struct ArrangeView: View {
    let session: SamplerSession

    @State private var selectedSectionID: UUID?
    @State private var pixelsPerBar: CGFloat = 38
    @State private var muteGridBank = 0

    private var selectedSectionIndex: Int? {
        if let id = selectedSectionID, let idx = session.project.arrangement.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return session.project.arrangement.isEmpty ? nil : 0
    }

    private var selectedSection: SongSection? {
        guard let idx = selectedSectionIndex, session.project.arrangement.indices.contains(idx) else { return nil }
        return session.project.arrangement[idx]
    }

    var body: some View {
        HStack(spacing: SK.gap) {
            patternListPanel
            VStack(spacing: SK.gap) {
                timelineModule
                sectionDetailModule
            }
        }
        .onAppear {
            if selectedSectionID == nil {
                selectedSectionID = session.project.arrangement.first?.id
            }
            muteGridBank = session.bank
        }
        .onChange(of: session.project.arrangement) { _, sections in
            if let id = selectedSectionID, !sections.contains(where: { $0.id == id }) {
                selectedSectionID = sections.first?.id
            } else if selectedSectionID == nil {
                selectedSectionID = sections.first?.id
            }
        }
    }

    // MARK: - Left Pattern Palette

    private var patternListPanel: some View {
        let padColors = session.project.pads.map(\.colorIndex)
        return VStack(spacing: SK.gap) {
            SKModuleHeader(title: "节奏型") {
                SKIconKey(systemName: "plus", help: "新建节奏型", size: 11) {
                    session.addPattern()
                }
                .disabled(session.project.patterns.count >= SamplerConstants.maxPatterns)
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 8) {
                    ForEach(session.project.patterns) { pattern in
                        ArrangePatternCard(
                            pattern: pattern,
                            padColors: padColors,
                            isCurrentPattern: session.selectedPatternID == pattern.id,
                            onAppend: { appendPattern(pattern.id) },
                            onSelectPattern: { session.selectPattern(pattern.id) }
                        )
                        .frame(height: 68)
                        .contextMenu {
                            Button("添加到编排末尾") { appendPattern(pattern.id) }
                            Button("创建副本") { session.addPattern(duplicating: pattern.id) }
                            Divider()
                            Button("删除", role: .destructive) { session.removePattern(pattern.id) }
                                .disabled(session.project.patterns.count <= 1)
                        }
                    }
                }
                .padding(8)
            }
            .skWell()
        }
        .padding(SK.inset)
        .frame(width: 224)
        .skModule()
    }

    // MARK: - Timeline Module

    private var timelineModule: some View {
        let totalBars = session.project.arrangementBars
        let duration = SequencerFormat.durationString(bars: totalBars, bpm: session.project.bpm)
        return VStack(spacing: SK.gap) {
            SKModuleHeader(title: "编排时间轴") {
                HStack(spacing: 8) {
                    Text("\(totalBars) 小节 · \(duration)")
                        .font(SK.readout)
                        .foregroundStyle(SK.ivory)
                        .padding(.horizontal, 10)
                        .frame(height: SK.keyHeight)
                        .skScreen(radius: SK.keyRadius)
                        .accessibilityLabel(Text("总长度 \(totalBars) 小节，时长 \(duration)"))

                    HStack(spacing: 3) {
                        SKIconKey(systemName: "minus", help: "缩小时间轴", size: 10.5) {
                            pixelsPerBar = max(14, pixelsPerBar - 8)
                        }
                        .disabled(pixelsPerBar <= 14)

                        Button("适配") {
                            let target = totalBars > 0 ? max(16, min(72, 860 / CGFloat(totalBars))) : 38
                            pixelsPerBar = target
                        }
                        .buttonStyle(.skKey(padding: 8))
                        .help("缩放以适配整首编排")

                        SKIconKey(systemName: "plus", help: "放大时间轴", size: 10.5) {
                            pixelsPerBar = min(96, pixelsPerBar + 8)
                        }
                        .disabled(pixelsPerBar >= 96)
                    }
                }
            }

            if session.project.arrangement.isEmpty {
                emptyTimelineState
            } else {
                ArrangeTimelineCanvas(
                    session: session,
                    model: timelineModel,
                    onSelectSection: { id in selectedSectionID = id },
                    onZoomChange: { next in pixelsPerBar = next },
                    onDeleteSelected: { deleteSelectedSection() }
                )
                .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
                .skWell()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var emptyTimelineState: some View {
        ZStack {
            ArrangeEmptyDropTarget { patternID in
                appendPattern(patternID)
            }
            VStack(spacing: 14) {
                Text("拖入左侧节奏型排列段落，或一键生成基础编排。")
                    .font(SK.body)
                    .foregroundStyle(SK.inkSecondary)
                Button("生成基础编排") { generateStarterArrangement() }
                    .buttonStyle(.skKey(isOn: true, light: SK.amber, height: 30, padding: 16))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skWell()
    }

    // MARK: - Selected Section & Per-Pad Mute Grid

    private var sectionDetailModule: some View {
        VStack(spacing: SK.gap) {
            if let section = selectedSection,
               let sectionIndex = selectedSectionIndex,
               let pattern = session.project.patterns.first(where: { $0.id == section.patternID }) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(SK.padColor(pattern.colorIndex))
                        .frame(width: 8, height: 8)
                    Text("第 \(sectionIndex + 1) 段 · \(pattern.name)")
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ink)
                    Text("\(pattern.bars * section.repeats) 小节")
                        .font(SK.readout)
                        .foregroundStyle(SK.inkSecondary)

                    Spacer(minLength: 8)

                    HStack(spacing: 4) {
                        Text("重复")
                            .font(SK.label)
                            .foregroundStyle(SK.inkSecondary)
                        SKIconKey(systemName: "minus", help: "减少重复次数", size: 10) {
                            setRepeats(section.id, to: max(1, section.repeats - 1))
                        }
                        .disabled(section.repeats <= 1)
                        Text("×\(section.repeats)")
                            .font(SK.readout)
                            .foregroundStyle(SK.ivory)
                            .frame(width: 30)
                        SKIconKey(systemName: "plus", help: "增加重复次数", size: 10) {
                            setRepeats(section.id, to: min(16, section.repeats + 1))
                        }
                        .disabled(section.repeats >= 16)
                    }

                    SKSegmented(options: Array(0..<SamplerConstants.bankCount), selection: $muteGridBank, light: SK.ivory) { bank in
                        SamplerConstants.bankNames[bank]
                    }
                    .accessibilityLabel("段落静音打击垫库")

                    Button("定位") {
                        session.engine.locate(section: sectionIndex)
                    }
                    .buttonStyle(.skKey(padding: 9))
                    .help("将播放头定位至此段落开头")

                    if !section.mutedPads.isEmpty {
                        Button("取消静音") {
                            clearSectionMutes(section.id)
                        }
                        .buttonStyle(.skKey(light: SK.amber, padding: 9))
                        .help("取消此段落中所有打击垫静音")
                    }

                    SKIconKey(systemName: "trash", help: "删除选中段落 (Delete)", light: SK.accent, size: 11) {
                        deleteSelectedSection()
                    }
                }
                .frame(height: SK.keyHeight)

                padMuteGrid(section: section, pattern: pattern)
            } else {
                HStack {
                    Text("段落打击垫静音")
                        .font(SK.moduleTitle)
                        .foregroundStyle(SK.inkSecondary)
                    Spacer(minLength: 0)
                }
                .frame(height: SK.keyHeight)
                Text("选择时间轴上的任意段落后，可在此单独静音打击垫以制作前奏或间奏。")
                    .font(SK.label)
                    .foregroundStyle(SK.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .skWell()
            }
        }
        .padding(SK.inset)
        .frame(height: 178)
        .skModule()
    }

    private func padMuteGrid(section: SongSection, pattern: SamplerCore.Pattern) -> some View {
        let activePads = Set(pattern.events.map(\.pad))
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(0..<8, id: \.self) { col in
                        let localIndex = row * 8 + col
                        let pad = muteGridBank * SamplerConstants.padsPerBank + localIndex
                        let settings = session.project.pads[pad]
                        let isMuted = section.mutedPads.contains(pad)
                        let hasNotes = activePads.contains(pad)
                        padMuteKey(
                            pad: pad,
                            localIndex: localIndex,
                            name: session.padName(pad),
                            color: SK.padColor(settings.colorIndex),
                            isEmpty: settings.isEmpty,
                            hasNotes: hasNotes,
                            isMuted: isMuted,
                            sectionID: section.id
                        )
                    }
                }
            }
        }
        .padding(8)
        .skWell()
    }

    private func padMuteKey(pad: Int, localIndex: Int, name: String, color: Color,
                            isEmpty: Bool, hasNotes: Bool, isMuted: Bool, sectionID: UUID) -> some View {
        let dimmed = isEmpty && !hasNotes
        return Button { toggleSectionMute(sectionID: sectionID, pad: pad) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("\(localIndex + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(dimmed ? SK.inkDisabled : SK.inkTertiary)
                    if hasNotes && !isMuted {
                        Circle()
                            .fill(color)
                            .frame(width: 5, height: 5)
                    }
                    Spacer(minLength: 0)
                    if isMuted {
                        Text("M")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(SK.accent)
                    }
                }
                Spacer(minLength: 0)
                Text(name)
                    .font(SK.label)
                    .foregroundStyle(
                        isMuted ? SK.inkTertiary : (dimmed ? SK.inkDisabled : (hasNotes ? SK.ivory : SK.inkSecondary))
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape
                    .fill(LinearGradient(
                        colors: isMuted || dimmed ? [SK.panelBottom, SK.well] : [SK.rubberTop, SK.rubberBottom],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(isMuted ? SK.accent.opacity(0.8) : color.opacity(hasNotes ? 0.95 : (dimmed ? 0.1 : 0.35)))
                            .frame(height: 2.5)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 3)
                    }
                    .overlay {
                        shape.strokeBorder(isMuted ? SK.accent.opacity(0.65) : SK.highlight.opacity(dimmed ? 0.3 : 1), lineWidth: 1)
                    }
                    .overlay { shape.stroke(SK.seam, lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
        .help(isMuted ? "点击取消此段中「\(name)」的静音" : "点击在此段中静音「\(name)」")
        .accessibilityLabel(Text("打击垫 \(localIndex + 1)，\(name)\(isMuted ? String(localized: "，已静音") : "")"))
        .accessibilityAddTraits(isMuted ? .isSelected : [])
    }

    // MARK: - Model Construction

    private var timelineModel: ArrangeTimelineModel {
        let padColors = session.project.pads.map(\.colorIndex)
        var blocks: [ArrangeTimelineModel.BlockInfo] = []
        var barCursor = 0
        for section in session.project.arrangement {
            guard let pattern = session.project.patterns.first(where: { $0.id == section.patternID }) else { continue }
            let total = pattern.bars * max(section.repeats, 1)
            blocks.append(ArrangeTimelineModel.BlockInfo(
                section: section,
                pattern: pattern,
                startBar: barCursor,
                totalBars: total,
                padColors: padColors
            ))
            barCursor += total
        }
        return ArrangeTimelineModel(
            blocks: blocks,
            totalBars: barCursor,
            selectedSectionID: selectedSection?.id,
            pixelsPerBar: pixelsPerBar,
            isPlaying: session.isPlaying,
            isSongMode: session.isSongMode
        )
    }

    // MARK: - Editing Actions (All via session.edit for Undo)

    private func appendPattern(_ patternID: UUID) {
        let section = SongSection(patternID: patternID, repeats: 1)
        session.edit { $0.arrangement.append(section) }
        selectedSectionID = section.id
    }

    private func setRepeats(_ sectionID: UUID, to count: Int) {
        session.edit { project in
            if let idx = project.arrangement.firstIndex(where: { $0.id == sectionID }) {
                project.arrangement[idx].repeats = min(max(count, 1), 16)
            }
        }
    }

    private func toggleSectionMute(sectionID: UUID, pad: Int) {
        session.edit { project in
            guard let idx = project.arrangement.firstIndex(where: { $0.id == sectionID }) else { return }
            if project.arrangement[idx].mutedPads.contains(pad) {
                project.arrangement[idx].mutedPads.remove(pad)
            } else {
                project.arrangement[idx].mutedPads.insert(pad)
            }
        }
    }

    private func clearSectionMutes(_ sectionID: UUID) {
        session.edit { project in
            if let idx = project.arrangement.firstIndex(where: { $0.id == sectionID }) {
                project.arrangement[idx].mutedPads.removeAll()
            }
        }
    }

    private func deleteSelectedSection() {
        guard let idx = selectedSectionIndex, session.project.arrangement.indices.contains(idx) else { return }
        session.edit { project in
            guard project.arrangement.indices.contains(idx) else { return }
            project.arrangement.remove(at: idx)
        }
        let nextList = session.project.arrangement
        if nextList.isEmpty {
            selectedSectionID = nil
        } else {
            selectedSectionID = nextList[min(idx, nextList.count - 1)].id
        }
    }

    private func generateStarterArrangement() {
        let patterns = session.project.patterns
        guard let first = patterns.first else { return }
        let kickMute: Set<Int> = first.events.contains(where: { $0.pad == 0 }) ? [0] : []
        var sections: [SongSection] = []
        if patterns.count == 1 {
            sections = [
                SongSection(patternID: first.id, repeats: 2, mutedPads: kickMute),
                SongSection(patternID: first.id, repeats: 4),
                SongSection(patternID: first.id, repeats: 2, mutedPads: kickMute),
            ]
        } else if patterns.count == 2 {
            let second = patterns[1]
            sections = [
                SongSection(patternID: first.id, repeats: 2, mutedPads: kickMute),
                SongSection(patternID: first.id, repeats: 2),
                SongSection(patternID: second.id, repeats: 1),
                SongSection(patternID: first.id, repeats: 2),
                SongSection(patternID: second.id, repeats: 1),
            ]
        } else {
            let second = patterns[1]
            let third = patterns[2]
            sections = [
                SongSection(patternID: first.id, repeats: 2, mutedPads: kickMute),
                SongSection(patternID: first.id, repeats: 2),
                SongSection(patternID: second.id, repeats: 1),
                SongSection(patternID: third.id, repeats: 2),
                SongSection(patternID: first.id, repeats: 2),
                SongSection(patternID: second.id, repeats: 1),
            ]
        }
        session.edit { $0.arrangement = sections }
        selectedSectionID = sections.first?.id
    }
}
