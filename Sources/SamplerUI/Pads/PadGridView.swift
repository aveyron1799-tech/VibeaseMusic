import SamplerCore
import SwiftUI

/// The 4x4 pad module. Pad 1 is bottom left, as on the MPK mini and every MPC.
struct PadGridView: View {
    let session: SamplerSession

    var body: some View {
        VStack(spacing: SK.gap) {
            SKModuleHeader(title: "打击垫") { BankKeys(session: session) }
            GeometryReader { proxy in
                let spacing: CGFloat = 10
                let side = min((proxy.size.width - spacing * 5) / 4, (proxy.size.height - spacing * 5) / 4)
                VStack(spacing: spacing) {
                    ForEach((0..<4).reversed(), id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<4, id: \.self) { column in
                                PadCell(session: session, pad: session.bank * 16 + row * 4 + column, showsShortcut: true)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("打击垫库")
    }
}

struct PadCell: View {
    let session: SamplerSession
    let pad: Int
    let showsShortcut: Bool

    var body: some View {
        let settings = session.project.pads[pad]
        let isMissing = session.missingPads.contains(pad)
        let isSilenced = settings.mute || (session.hasSolo && !settings.solo)
        SKPadSurface(session: session, pad: pad, color: SK.padNSColor(settings.colorIndex),
                     isSelected: session.selectedPad == pad, isLoaded: !settings.isEmpty, isMuted: isSilenced)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("\(pad % 16 + 1)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(SK.inkTertiary)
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
            .accessibilityLabel(settings.isEmpty ? Text("打击垫 \(pad % 16 + 1)，空") : Text("打击垫 \(pad % 16 + 1)，\(session.padName(pad))"))
            .accessibilityAddTraits(session.selectedPad == pad ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { session.hitPad(pad); session.releasePad(pad) }
    }
}

private struct PadMenu: View {
    let session: SamplerSession
    let pad: Int

    var body: some View {
        let settings = session.project.pads[pad]
        Button(settings.mute ? "取消静音" : "静音") { session.editPad(pad) { $0.mute.toggle() } }
        Button(settings.solo ? "取消独奏" : "独奏") { session.editPad(pad) { $0.solo.toggle() } }
        Divider()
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
