import AppKit
import SwiftUI

/// Menu item descriptor for hardware-styled AppKit popup menus (`NSMenu`).
struct DeckMenuItem: Identifiable {
    let id = UUID()
    let title: String
    var isSelected = false
    var isEnabled = true
    var isSeparator = false
    let action: () -> Void

    static func separator() -> DeckMenuItem {
        DeckMenuItem(title: "", isSeparator: true, action: {})
    }
}

/// Hardware `SKKey` button that pops up a native `NSMenu` right underneath, avoiding
/// SwiftUI `Menu`'s tint-coloured borderless text rendering.
struct DeckPopupMenuKey<Label: View>: View {
    let items: () -> [DeckMenuItem]
    var isEnabled: Bool = true
    var light: Color = SK.ivory
    var padding: CGFloat = 9
    let help: LocalizedStringKey
    let accessibilityLabel: LocalizedStringKey
    var accessibilityValue: String? = nil
    @ViewBuilder var label: () -> Label

    @State private var anchorView: NSView?

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 4) {
                label()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isEnabled ? SK.inkSecondary : SK.inkDisabled)
            }
            .fixedSize()
        }
        .buttonStyle(.skKey(light: light, padding: padding))
        .fixedSize()
        .background { MenuAnchorBridge(view: $anchorView) }
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? "")
    }

    private func showMenu() {
        guard let anchorView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = MenuActionBox()
        for entry in items() {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: entry.title, action: #selector(MenuActionBox.invoke(_:)), keyEquivalent: "")
            item.target = target
            item.isEnabled = entry.isEnabled
            item.state = entry.isSelected ? .on : .off
            item.representedObject = ClosureBox(entry.action)
            menu.addItem(item)
        }
        // Keep `target` alive for the synchronous tracking duration of `popUp`.
        _ = withExtendedLifetime(target) {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorView.bounds.height + 3), in: anchorView)
        }
    }
}

private final class ClosureBox: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

private final class MenuActionBox: NSObject {
    @objc func invoke(_ sender: NSMenuItem) {
        (sender.representedObject as? ClosureBox)?.run()
    }
}

private struct MenuAnchorBridge: NSViewRepresentable {
    @Binding var view: NSView?

    func makeNSView(context: Context) -> AnchorNSView {
        let v = AnchorNSView()
        DispatchQueue.main.async { self.view = v }
        return v
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        if view !== nsView {
            DispatchQueue.main.async { self.view = nsView }
        }
    }

    final class AnchorNSView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
