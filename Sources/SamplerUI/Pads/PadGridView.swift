import AppKit
import SamplerCore
import SwiftUI

/// The 4x4 pad module. Pad 1 is bottom left, as on the MPK mini and every MPC.
struct PadGridView: View {
    let session: SamplerSession

    @State private var isGroupingMode = false
    @State private var editingGroup = 1

    var body: some View {
        VStack(spacing: isGroupingMode ? 8 : SK.gap) {
            SKModuleHeader(title: "打击垫") {
                HStack(spacing: 5) {
                    Button {
                        isGroupingMode.toggle()
                        if isGroupingMode {
                            let current = session.project.pads[session.selectedPad].chokeGroup
                            editingGroup = current > 0 ? current : max(editingGroup, 1)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            SKLamp(isOn: isGroupingMode,
                                   color: editingGroup > 0 ? SK.padColor(editingGroup - 1) : SK.amber)
                            Text("分组")
                        }
                        .fixedSize()
                    }
                    .buttonStyle(.skKey(isOn: isGroupingMode, light: SK.amber, padding: 8))
                    .fixedSize()
                    .help("分组模式：点击打击垫快速归入同一组（同组发声互斥且参数同步）")
                    .accessibilityLabel("分组模式")
                    .accessibilityAddTraits(isGroupingMode ? .isSelected : [])

                    SKMenuKey(
                        light: SK.accent,
                        horizontalPadding: 6,
                        isEnabled: session.project.pads.contains { !$0.isEmpty },
                        helpText: "批量清除打击垫（支持 ⌘Z 撤销）",
                        makeMenu: buildClearPadsMenu
                    ) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 14)
                    }
                    .accessibilityLabel("批量清除打击垫")

                    BankKeys(session: session)
                }
            }
            if isGroupingMode {
                PadGroupingBar(session: session, editingGroup: $editingGroup)
            }
            GeometryReader { proxy in
                let spacing: CGFloat = 10
                let side = min((proxy.size.width - spacing * 5) / 4, (proxy.size.height - spacing * 5) / 4)
                VStack(spacing: spacing) {
                    ForEach((0..<4).reversed(), id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<4, id: \.self) { column in
                                let pad = session.bank * 16 + row * 4 + column
                                PadCell(
                                    session: session,
                                    pad: pad,
                                    showsShortcut: true,
                                    isGroupingMode: isGroupingMode,
                                    editingGroup: editingGroup,
                                    onGroupTap: { toggleGroupMembership(for: pad) }
                                )
                                .frame(width: max(side, 0), height: max(side, 0))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .skWell()
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .padding(SK.inset)
        .frame(width: 384)
        .skModule()
    }

    private func toggleGroupMembership(for pad: Int) {
        session.selectPad(pad)
        let current = session.project.pads[pad].chokeGroup
        if editingGroup == 0 {
            session.setChokeGroup(0, for: pad)
        } else {
            session.setChokeGroup(current == editingGroup ? 0 : editingGroup, for: pad)
        }
    }

    private func buildClearPadsMenu() -> NSMenu {
        let menu = NSMenu()
        let selected = session.selectedPad
        let bank = session.bank
        let bankName = SamplerConstants.bankNames[bank]
        let bankRange = (bank * SamplerConstants.padsPerBank)..<((bank + 1) * SamplerConstants.padsPerBank)
        let bankLoaded = bankRange.filter { !session.project.pads[$0].isEmpty }.count
        let totalLoaded = session.project.pads.filter { !$0.isEmpty }.count

        menu.addActionItem(
            title: String(localized: "清空当前打击垫（\(session.padName(selected))）"),
            enabled: !session.project.pads[selected].isEmpty
        ) {
            session.clearPad(selected)
        }
        menu.addItem(.separator())
        menu.addActionItem(
            title: String(localized: "清空库 \(bankName) 所有打击垫（\(bankLoaded) 个）"),
            enabled: bankLoaded > 0
        ) {
            session.clearBank(bank, clearNotes: false)
            session.post(.info, String(localized: "已清空库 \(bankName) 所有打击垫（⌘Z 可撤销）"))
        }
        menu.addActionItem(
            title: String(localized: "清空库 \(bankName) 打击垫及音符"),
            enabled: bankLoaded > 0
        ) {
            session.clearBank(bank, clearNotes: true)
            session.post(.info, String(localized: "已清空库 \(bankName) 打击垫及音符（⌘Z 可撤销）"))
        }
        menu.addItem(.separator())
        menu.addActionItem(
            title: String(localized: "清空全部 4 个库（共 \(totalLoaded) 个）"),
            enabled: totalLoaded > 0
        ) {
            session.clearAllPads(clearNotes: false)
            session.post(.info, String(localized: "已清空全部打击垫（⌘Z 可撤销）"))
        }
        menu.addActionItem(
            title: String(localized: "清空全部打击垫及音符"),
            enabled: totalLoaded > 0
        ) {
            session.clearAllPads(clearNotes: true)
            session.post(.info, String(localized: "已清空全部打击垫及音符（⌘Z 可撤销）"))
        }
        return menu
    }
}

/// Compact inline toolbar shown above the 4x4 grid while quick choke-group painting is active.
private struct PadGroupingBar: View {
    let session: SamplerSession
    @Binding var editingGroup: Int

    var body: some View {
        HStack(spacing: 6) {
            ChokeGroupStrip(selection: $editingGroup, allowsToggleOff: false)
                .frame(maxWidth: .infinity)
            SKMenuKey(horizontalPadding: 7, helpText: "批量分配或清除分组", makeMenu: buildBatchMenu) {
                HStack(spacing: 3) {
                    Text("批量")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(SK.inkTertiary)
                }
            }
            .accessibilityLabel("批量分组")
        }
        .frame(height: SK.keyHeight)
    }

    private func buildBatchMenu() -> NSMenu {
        let menu = NSMenu()
        let bank = session.bank
        let bankName = SamplerConstants.bankNames[bank]
        let bankRange = (bank * SamplerConstants.padsPerBank)..<((bank + 1) * SamplerConstants.padsPerBank)
        let hasLoadedInBank = bankRange.contains { !session.project.pads[$0].isEmpty }
        let hasGroupedInBank = bankRange.contains { session.project.pads[$0].chokeGroup > 0 }

        if editingGroup > 0 {
            let group = editingGroup
            menu.addActionItem(
                title: String(localized: "将库 \(bankName) 所有采样设为组 \(group)"),
                enabled: hasLoadedInBank,
                image: SequencerFormat.colorSwatch(group - 1)
            ) {
                session.setChokeGroupForBank(group, bank: bank, loadedOnly: true)
            }

            if let assetID = session.project.pads[session.selectedPad].assetID {
                let sharedCount = session.project.pads.filter { $0.assetID == assetID }.count
                if sharedCount > 1 {
                    menu.addActionItem(
                        title: String(localized: "将同源切片（\(sharedCount) 个）设为组 \(group)"),
                        image: SequencerFormat.colorSwatch(group - 1)
                    ) {
                        session.groupPadsSharingAsset(with: session.selectedPad, group: group)
                    }
                }
            }

            let members = session.chokeGroupMembers(group)
            if !members.isEmpty {
                menu.addItem(.separator())
                menu.addActionItem(title: String(localized: "解散组 \(group)（\(members.count) 个打击垫）")) {
                    session.clearChokeGroup(group)
                }
            }
            menu.addItem(.separator())
        }

        menu.addActionItem(
            title: String(localized: "清除库 \(bankName) 所有分组"),
            enabled: hasGroupedInBank
        ) {
            session.setChokeGroupForBank(0, bank: bank, loadedOnly: false)
        }
        return menu
    }
}

/// Reusable horizontal selector for choke groups `关` (0) and `1...8`, colour-coded to match pad badges.
struct ChokeGroupStrip: View {
    @Binding var selection: Int
    var allowsToggleOff: Bool = true

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0...SamplerConstants.chokeGroupCount, id: \.self) { group in
                let isOn = selection == group
                let light = group == 0 ? SK.ivory : SK.padColor(group - 1)
                let shape = RoundedRectangle(cornerRadius: SK.keyRadius - 1, style: .continuous)
                Button {
                    if allowsToggleOff && group > 0 && isOn {
                        selection = 0
                    } else {
                        selection = group
                    }
                } label: {
                    Text(group == 0 ? String(localized: "关") : "\(group)")
                        .font(group == 0 ? (isOn ? .system(size: 10.5, weight: .semibold) : SK.caption)
                              : .system(size: 10.5, weight: isOn ? .bold : .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? Color.white : SK.inkSecondary)
                        .shadow(color: isOn ? light.opacity(0.45) : .clear, radius: 3)
                        .frame(maxWidth: .infinity)
                        .frame(height: SK.keyHeight - 4)
                        .background {
                            if isOn {
                                ZStack {
                                    shape.fill(LinearGradient(colors: [SK.keyTop, SK.keyBottom], startPoint: .top, endPoint: .bottom))
                                    shape.fill(LinearGradient(colors: [light.opacity(group > 0 ? 0.36 : 0.24), light.opacity(group > 0 ? 0.18 : 0.12)], startPoint: .top, endPoint: .bottom))
                                }
                                .overlay {
                                    shape.strokeBorder(light.opacity(group > 0 ? 0.92 : 0.72), lineWidth: 1.1)
                                }
                                .shadow(color: light.opacity(group > 0 ? 0.30 : 0.16), radius: 3.5, y: 0)
                                .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(group == 0 ? Text("关闭分组") : Text("分组 \(group)"))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .skWell(radius: SK.keyRadius + 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分组")
    }
}

/// Two rows of eight in the hardware's own layout, used below the crate.
struct PadStripView: View {
    let session: SamplerSession

    var body: some View {
        HStack(alignment: .center, spacing: SK.inset) {
            VStack(alignment: .leading, spacing: 8) {
                Text("打击垫").font(SK.moduleTitle).foregroundStyle(SK.inkSecondary)
                BankKeys(session: session)
                Text("把采样拖到打击垫上")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
            }
            .frame(width: 150, alignment: .leading)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach([1, 0], id: \.self) { row in
                    GridRow {
                        ForEach(0..<8, id: \.self) { column in
                            PadCell(session: session, pad: session.bank * 16 + row * 8 + column, showsShortcut: false)
                                .frame(height: 52)
                        }
                    }
                }
            }
            .padding(8)
            .skWell()
        }
        .padding(SK.inset)
        .skModule()
    }
}

struct BankKeys: View {
    let session: SamplerSession

    var body: some View {
        SKSegmented(options: Array(0..<SamplerConstants.bankCount),
                    selection: Binding(get: { session.bank }, set: { session.selectBank($0) })) {
            SamplerConstants.bankNames[$0]
        }
        .accessibilityLabel("打击垫库")
    }
}

struct PadCell: View {
    let session: SamplerSession
    let pad: Int
    let showsShortcut: Bool
    var isGroupingMode: Bool = false
    var editingGroup: Int = 1
    var onGroupTap: (() -> Void)? = nil

    var body: some View {
        let settings = session.project.pads[pad]
        let isMissing = session.missingPads.contains(pad)
        let isSilenced = settings.mute || (session.hasSolo && !settings.solo)
        let selectedPadGroup = session.project.pads[session.selectedPad].chokeGroup
        let isMatchingEditGroup = isGroupingMode && editingGroup > 0 && settings.chokeGroup == editingGroup
        let isGroupHighlighted = isMatchingEditGroup
            || (!isGroupingMode && selectedPadGroup > 0 && settings.chokeGroup == selectedPadGroup)

        SKPadSurface(session: session, pad: pad, color: SK.padNSColor(settings.colorIndex),
                     isSelected: session.selectedPad == pad, isLoaded: !settings.isEmpty, isMuted: isSilenced)
            .overlay {
                if isGroupingMode {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isMatchingEditGroup
                              ? SK.padColor(editingGroup - 1).opacity(0.16)
                              : Color.clear)
                        .overlay {
                            if isMatchingEditGroup {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(SK.padColor(editingGroup - 1), lineWidth: 1.5)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { onGroupTap?() }
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("\(pad % 16 + 1)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(SK.inkTertiary)
                        if settings.chokeGroup > 0 {
                            ChokeGroupBadge(group: settings.chokeGroup, isHighlighted: isGroupHighlighted)
                        }
                        Spacer(minLength: 0)
                        if isMissing {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(SK.amber)
                        } else if settings.solo || settings.mute {
                            Text(settings.solo ? "S" : "M")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(settings.solo ? SK.amber : SK.accent)
                        } else if showsShortcut {
                            Text(SamplerKeyboard.label(forPad: pad % 16))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(SK.inkDisabled)
                        }
                    }
                    Spacer(minLength: 0)
                    if !settings.isEmpty {
                        Text(session.padName(pad))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isSilenced ? SK.inkTertiary : SK.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.top, 7)
                .padding(.bottom, 13)
                .allowsHitTesting(false)
            }
            .contextMenu { PadMenu(session: session, pad: pad) }
            .accessibilityElement()
            .accessibilityLabel(accessibilityTitle(settings: settings))
            .accessibilityAddTraits(session.selectedPad == pad ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                if isGroupingMode, let onGroupTap {
                    onGroupTap()
                } else {
                    session.hitPad(pad)
                    session.releasePad(pad)
                }
            }
    }

    private func accessibilityTitle(settings: PadSettings) -> Text {
        let groupSuffix = settings.chokeGroup > 0 ? String(localized: "，分组 \(settings.chokeGroup)") : ""
        if settings.isEmpty {
            return Text("打击垫 \(pad % 16 + 1)，空\(groupSuffix)")
        }
        return Text("打击垫 \(pad % 16 + 1)，\(session.padName(pad))\(groupSuffix)")
    }
}

private struct ChokeGroupBadge: View {
    let group: Int
    let isHighlighted: Bool

    var body: some View {
        let color = SK.padColor(group - 1)
        Text("组\(group)")
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(isHighlighted ? SK.ivory : color)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 0.5)
            .background {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(color.opacity(isHighlighted ? 0.42 : 0.16))
                    .overlay {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .strokeBorder(color.opacity(isHighlighted ? 0.95 : 0.55), lineWidth: 0.75)
                    }
            }
            .fixedSize()
    }
}

private struct PadMenu: View {
    let session: SamplerSession
    let pad: Int

    var body: some View {
        let settings = session.project.pads[pad]
        let bank = pad / SamplerConstants.padsPerBank
        let bankName = SamplerConstants.bankNames[bank]
        let bankRange = (bank * SamplerConstants.padsPerBank)..<((bank + 1) * SamplerConstants.padsPerBank)
        let hasGroupedInBank = bankRange.contains { session.project.pads[$0].chokeGroup > 0 }
        let sharedAssetPads = settings.assetID.map { id in
            session.project.pads.indices.filter { session.project.pads[$0].assetID == id }
        } ?? []

        Button(settings.mute ? "取消静音" : "静音") {
            let target = !settings.mute
            session.editPad(pad, syncGroup: !NSEvent.modifierFlags.contains(.option)) { $0.mute = target }
        }
        Button(settings.solo ? "取消独奏" : "独奏") {
            let target = !settings.solo
            session.editPad(pad, syncGroup: !NSEvent.modifierFlags.contains(.option)) { $0.solo = target }
        }
        Button(settings.mono ? "切换为复音模式（支持和弦）" : "切换为单音模式") {
            session.setPadMono(!settings.mono, for: pad)
        }
        Menu("分组") {
            Button {
                session.setChokeGroup(0, for: pad)
            } label: {
                if settings.chokeGroup == 0 {
                    Label("关（独立发声）", systemImage: "checkmark")
                } else {
                    Text("关（独立发声）")
                }
            }
            Divider()
            ForEach(1...SamplerConstants.chokeGroupCount, id: \.self) { group in
                let count = session.chokeGroupMembers(group).count
                let label = count > 0
                    ? String(localized: "组 \(group)（\(count) 个）")
                    : String(localized: "组 \(group)")
                Button {
                    session.setChokeGroup(group, for: pad)
                } label: {
                    Label {
                        Text(settings.chokeGroup == group ? "✓ \(label)" : label)
                    } icon: {
                        Image(nsImage: Self.swatch(group - 1))
                    }
                }
            }
            Divider()
            if sharedAssetPads.count > 1 {
                Button("将同源切片（\(sharedAssetPads.count) 个）归为同一组") {
                    session.groupPadsSharingAsset(with: pad)
                }
            }
            Button("将库 \(bankName) 所有采样归为同一组") {
                let target = settings.chokeGroup > 0 ? settings.chokeGroup : session.nextUnusedChokeGroup()
                session.setChokeGroupForBank(target, bank: bank, loadedOnly: true)
            }
            if hasGroupedInBank {
                Button("清除库 \(bankName) 所有分组") {
                    session.setChokeGroupForBank(0, bank: bank, loadedOnly: false)
                }
            }
        }
        Divider()
        Button("在钢琴卷帘中编辑") {
            session.selectPad(pad)
            session.playbackFocus = .sequencer
            session.sequencerMode = .pianoRoll
            session.page = .workbench
        }
        if let id = settings.assetID, let asset = session.library.asset(id) {
            Button("在波形台中编辑") {
                session.openInDeck(asset)
                session.page = .workbench
            }
        }
        Menu("颜色") {
            ForEach(0..<8, id: \.self) { index in
                Button { session.editPad(pad) { $0.colorIndex = index } } label: {
                    Label { Text("颜色 \(index + 1)") } icon: { Image(nsImage: Self.swatch(index)) }
                }
            }
        }
        Button("清除此轨的音符") { session.clearPattern(pad: pad) }
        Divider()
        Button("清空打击垫", role: .destructive) { session.clearPad(pad) }
            .disabled(settings.isEmpty)
        Button("清空库 \(bankName) 所有打击垫", role: .destructive) {
            session.clearBank(bank, clearNotes: false)
            session.post(.info, String(localized: "已清空库 \(bankName) 所有打击垫（⌘Z 可撤销）"))
        }
        .disabled(!bankRange.contains { !session.project.pads[$0].isEmpty })
    }

    private static func swatch(_ index: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            SK.padNSColor(index).setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
