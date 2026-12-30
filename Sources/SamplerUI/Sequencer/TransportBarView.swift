import AppKit
import SamplerCore
import SwiftUI

/// Top 56 pt hardware transport bar integrated into the window's title bar.
struct TransportBarView: View {
    let session: SamplerSession
    var isFullScreen: Bool = false

    @State private var isRenamingProject = false
    @State private var projectDraftName = ""
    @FocusState private var isRenameFocused: Bool

    @State private var tapTimestamps: [TimeInterval] = []
    @State private var isTapLit = false
    @State private var showMIDIPopover = false
    @State private var showAudioPopover = false
    @State private var showExportSheet = false

    var body: some View {
        CenteredBarLayout(spacing: 8) {
            leadingSection
            pageSwitch
            trailingSection
        }
        .frame(height: SK.topBarHeight)
        .background {
            TransportWindowBridge(allowsWindowDrag: !isFullScreen) { _ in }
        }
        .sheet(isPresented: $showExportSheet) {
            ExportSheetView(session: session)
        }
    }

    // MARK: - Leading (Project + Undo/Redo + Transport)

    private var leadingSection: some View {
        HStack(spacing: 5) {
            if !isFullScreen {
                // Keep the first 84 pt from the window's left edge clear for the traffic lights
                // (SamplerRootView provides 10 pt horizontal padding).
                Color.clear
                    .frame(width: 74, height: SK.topBarHeight)
                    .allowsHitTesting(false)
            }
            projectControl
            undoRedoCluster
            transportCluster
        }
    }

    private var projectControl: some View {
        Group {
            if isRenamingProject {
                TextField("", text: $projectDraftName)
                    .textFieldStyle(.plain)
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ivory)
                    .focused($isRenameFocused)
                    .frame(width: 112)
                    .padding(.horizontal, 8)
                    .frame(height: SK.keyHeight)
                    .skScreen(radius: SK.keyRadius)
                    .onSubmit(commitRename)
                    .onExitCommand { isRenamingProject = false }
                    .onChange(of: isRenameFocused) { _, focused in
                        if !focused, isRenamingProject { commitRename() }
                    }
            } else {
                HStack(spacing: 2) {
                    Text(session.project.name)
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 48, maxWidth: 94, alignment: .leading)
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .frame(height: SK.keyHeight)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: SK.keyRadius, style: .continuous)
                            shape
                                .fill(LinearGradient(colors: [SK.panelTop, SK.panelBottom], startPoint: .top, endPoint: .bottom))
                                .overlay { shape.strokeBorder(SK.highlight, lineWidth: 1) }
                                .overlay { shape.stroke(SK.seam, lineWidth: 1) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { beginRename() }
                        .help("双击重命名工程")
                        .accessibilityLabel(Text("工程名称：\(session.project.name)"))
                        .accessibilityHint("双击可重命名")

                    SKMenuKey(horizontalPadding: 5, helpText: "工程菜单", makeMenu: buildProjectMenu) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 12)
                    }
                    .accessibilityLabel("工程菜单")
                }
                .background { WindowDragBlocker() }
            }
        }
    }

    private var undoRedoCluster: some View {
        HStack(spacing: 2) {
            SKIconKey(systemName: "arrow.uturn.backward", help: "撤销 (⌘Z)", size: 11) {
                session.undoLatest()
            }
            .disabled(!session.canUndoAny)

            SKIconKey(systemName: "arrow.uturn.forward", help: "重做 (⇧⌘Z)", size: 11) {
                session.redoLatest()
            }
            .disabled(!session.canRedoAny)
        }
        .background { WindowDragBlocker() }
    }

    private var transportCluster: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                SKIconKey(
                    systemName: session.isPlaying ? "stop.fill" : "play.fill",
                    help: "播放 / 停止音序器（焦点在音序器时按空格，任意时刻按 ⇧空格）",
                    isOn: session.isPlaying,
                    light: SK.ivory,
                    size: 11
                ) {
                    session.playbackFocus = .sequencer
                    session.togglePlay()
                }

                Button { session.toggleRecord() } label: {
                    TransportRecordLamp(
                        session: session,
                        isRecording: session.isRecording,
                        isPlaying: session.isPlaying
                    )
                    .frame(width: 10, height: 10)
                    .frame(width: 14)
                }
                .buttonStyle(.skKey(isOn: session.isRecording, light: SK.accent, padding: 6))
                .help("录入 (回车)")
                .accessibilityLabel(session.isRecording ? "停止录入" : "开始录入")
                .accessibilityAddTraits(session.isRecording ? .isSelected : [])

                SKIconKey(
                    systemName: "metronome",
                    help: "节拍器",
                    isOn: session.isMetronomeOn,
                    light: SK.ivory,
                    size: 11.5
                ) {
                    session.isMetronomeOn.toggle()
                }
            }

            // Position readout + BPM + Swing unified display screen
            HStack(spacing: 0) {
                TransportPositionDisplay(
                    session: session,
                    isPlaying: session.isPlaying,
                    isSongMode: session.isSongMode
                )
                .frame(width: 52, height: SK.keyHeight - 2)

                screenDivider

                HStack(spacing: 1) {
                    SKReadout(
                        value: session.project.bpm,
                        range: SamplerConstants.bpmRange,
                        speed: 0.2,
                        font: SK.readout,
                        width: 40,
                        accessibilityLabel: "速度 BPM",
                        format: { String(format: "%.1f", $0) },
                        onChange: { session.setBPM($0) }
                    )
                    Text("BPM")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(SK.inkTertiary)
                        .fixedSize()
                        .padding(.trailing, 4)
                }
                .fixedSize()

                screenDivider

                HStack(spacing: 1) {
                    Text("摇摆")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(SK.inkTertiary)
                        .fixedSize()
                        .padding(.leading, 5)
                    SKReadout(
                        value: session.project.swing * 100,
                        range: 50...75,
                        speed: 0.15,
                        font: SK.readout,
                        width: 32,
                        accessibilityLabel: "摇摆幅度",
                        format: { "\(Int($0.rounded()))%" },
                        onChange: { session.setSwing($0 / 100) }
                    )
                }
                .fixedSize()
                .help("摇摆幅度（上下拖动或滚轮调整，双击输入）")
            }
            .fixedSize()
            .padding(.horizontal, 2)
            .frame(height: SK.keyHeight)
            .skScreen(radius: SK.keyRadius)

            Button("测速") { handleTapTempo() }
                .buttonStyle(.skKey(isOn: isTapLit, light: SK.amber, padding: 6))
                .fixedSize()
                .help("连续点击按节拍设定速度")
                .accessibilityLabel("手动测速")

            SKMenuKey(
                isOn: session.recordQuantize != .off,
                light: SK.ivory,
                horizontalPadding: 7,
                helpText: "录入量化网格",
                makeMenu: buildQuantizeMenu
            ) {
                HStack(spacing: 3) {
                    Text(recordQuantizeShort(session.recordQuantize))
                        .font(SK.readout)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel(Text("录入量化：\(recordQuantizeTitle(session.recordQuantize))"))
        }
        .background { WindowDragBlocker() }
    }

    private var screenDivider: some View {
        Rectangle()
            .fill(SK.hairline)
            .frame(width: 1, height: 14)
    }

    // MARK: - Centre (Page Switch)

    private var pageSwitch: some View {
        SKSegmented(
            options: SamplerPage.allCases,
            selection: Bindable(session).page,
            light: SK.ivory
        ) { page in
            switch page {
            case .workbench: return String(localized: "工作台")
            case .arrange: return String(localized: "编排")
            case .crate: return String(localized: "唱片箱")
            }
        }
        .fixedSize()
        .accessibilityLabel("页面切换")
        .background { WindowDragBlocker() }
    }

    // MARK: - Trailing (Meter + MIDI + Audio + Export)

    private var trailingSection: some View {
        HStack(spacing: 5) {
            MasterLevelMeterView(
                session: session,
                isActive: session.isPlaying || session.isDeckPlaying
            )
            .frame(width: 76, height: SK.keyHeight)
            .skScreen(radius: SK.keyRadius)
            .help("主输出立体声电平表（点击清除削波灯）")

            Button { showMIDIPopover.toggle() } label: {
                HStack(spacing: 5) {
                    MIDIActivityLamp(
                        session: session,
                        isConnected: session.midi.activeDevice != nil
                    )
                    .frame(width: 8, height: 8)
                    Text("MIDI")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(
                isOn: showMIDIPopover || session.midi.learnTarget != nil,
                light: session.midi.learnTarget != nil ? SK.amber : SK.ivory,
                padding: 8
            ))
            .fixedSize()
            .help("MIDI 控制器与按键学习")
            .accessibilityLabel(session.midi.activeDevice != nil ? Text("MIDI 已连接") : Text("MIDI 设置"))
            .popover(isPresented: $showMIDIPopover, arrowEdge: .bottom) {
                MIDIPopoverView(session: session)
            }

            Button { showAudioPopover.toggle() } label: {
                HStack(spacing: 5) {
                    SKLamp(
                        isOn: session.engineError != nil || session.engine.isRunning,
                        color: session.engineError != nil ? SK.accent : SK.green
                    )
                    Text(session.engineError != nil ? "音频异常" : "音频")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(
                isOn: showAudioPopover || session.engineError != nil,
                light: session.engineError != nil ? SK.accent : SK.ivory,
                padding: 8
            ))
            .fixedSize()
            .help(session.engineError ?? String(localized: "音频引擎状态与缓冲大小"))
            .accessibilityLabel(session.engineError != nil ? "音频异常，点击重试" : "音频设置")
            .popover(isPresented: $showAudioPopover, arrowEdge: .bottom) {
                AudioStatusPopoverView(session: session)
            }

            Button { showExportSheet = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                    Text("导出")
                }
                .fixedSize()
            }
            .buttonStyle(.skKey(light: SK.amber, padding: 9))
            .fixedSize()
            .help("导出混音、分轨或 MIDI 文件")
        }
        .fixedSize()
        .background { WindowDragBlocker() }
    }

    // MARK: - Menus

    private func buildProjectMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addActionItem(title: String(localized: "新建")) {
            session.newProject()
        }

        let openItem = NSMenuItem(title: String(localized: "打开"), action: nil, keyEquivalent: "")
        let openSubmenu = NSMenu()
        let projects = session.store.list()
        if projects.isEmpty {
            let empty = NSMenuItem(title: String(localized: "暂无已保存工程"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            openSubmenu.addItem(empty)
        } else {
            for item in projects {
                openSubmenu.addActionItem(
                    title: "\(item.name)  (\(String(format: "%.0f", item.bpm)) BPM)",
                    checked: item.id == session.project.id
                ) {
                    session.openProject(item.id)
                }
            }
        }
        openItem.submenu = openSubmenu
        menu.addItem(openItem)

        menu.addActionItem(title: String(localized: "创建副本")) {
            session.duplicateProject()
        }
        menu.addItem(.separator())
        menu.addActionItem(title: String(localized: "重命名…")) {
            beginRename()
        }
        return menu
    }

    private func buildQuantizeMenu() -> NSMenu {
        let menu = NSMenu()
        for value in RecordQuantize.allCases {
            menu.addActionItem(
                title: recordQuantizeTitle(value),
                checked: session.recordQuantize == value
            ) {
                session.recordQuantize = value
            }
        }
        return menu
    }

    // MARK: - Actions

    private func beginRename() {
        projectDraftName = session.project.name
        isRenamingProject = true
        isRenameFocused = true
    }

    private func commitRename() {
        isRenamingProject = false
        session.renameProject(projectDraftName)
    }

    private func handleTapTempo() {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = tapTimestamps.last, now - last > 2.0 {
            tapTimestamps.removeAll()
        }
        tapTimestamps.append(now)
        if tapTimestamps.count > 6 { tapTimestamps.removeFirst() }
        if tapTimestamps.count >= 2 {
            var total = 0.0
            for index in 1..<tapTimestamps.count {
                total += tapTimestamps[index] - tapTimestamps[index - 1]
            }
            let average = total / Double(tapTimestamps.count - 1)
            if average > 0.1 {
                session.setBPM(60.0 / average)
            }
        }
        isTapLit = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            isTapLit = false
        }
    }

    private func recordQuantizeTitle(_ quantize: RecordQuantize) -> String {
        switch quantize {
        case .off: return String(localized: "量化：关闭")
        case .eighth: return String(localized: "量化：1/8 音符")
        case .sixteenth: return String(localized: "量化：1/16 音符")
        case .triplet: return String(localized: "量化：1/16 三连音")
        case .thirtySecond: return String(localized: "量化：1/32 音符")
        }
    }

    private func recordQuantizeShort(_ quantize: RecordQuantize) -> String {
        switch quantize {
        case .off: return String(localized: "关")
        case .eighth: return "1/8"
        case .sixteenth: return "1/16"
        case .triplet: return "1/16T"
        case .thirtySecond: return "1/32"
        }
    }
}
