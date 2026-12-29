import AppKit
import SamplerCore
import SwiftUI

/// The record crate page: browsable 3D vinyl bin, pulled record showcase with spinning
/// waveform-grooved disc and back-cover track list, compact list mode, search/filter bar,
/// MPK mini 3 browsing, drag-out export, and drop-in import.
struct CrateView: View {
    let session: SamplerSession

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state = CrateState()
    @State private var audition = CrateAuditionController()
    @State private var keyMonitor: Any?
    @State private var mpkKnobAccumulator: Double = 0

    private var snapshot: CrateSnapshot {
        CrateSnapshot(sections: session.library.crate)
    }

    private var totalSampleCount: Int {
        snapshot.sleeves.reduce(0) { $0 + $1.assets.count }
    }

    private var focusedSleeve: RecordSleeve? {
        if let id = state.focusedSleeveID, let found = snapshot.sleeves.first(where: { $0.id == id }) {
            return found
        }
        return snapshot.sleeves.first
    }

    private var pulledSleeve: RecordSleeve? {
        guard let id = state.pulledSleeveID else { return nil }
        return snapshot.sleeves.first(where: { $0.id == id })
    }

    private var selectedAssetForPulled: SampleAsset? {
        guard let sleeve = pulledSleeve else { return nil }
        let live = sleeve.assets.map { session.library.asset($0.id) ?? $0 }
        if let id = state.selectedAssetID, let match = live.first(where: { $0.id == id }) {
            return match
        }
        return live.first
    }

    var body: some View {
        VStack(spacing: SK.gap) {
            CrateFilterBar(
                session: session,
                state: state,
                sleeveCount: snapshot.sleeves.count,
                sampleCount: totalSampleCount,
                onRestoreLastDeletion: restoreLastDeletion
            )

            stageContainer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .skWell()
                .overlay { importDropLandingOverlay }
                .onDrop(of: [.fileURL], delegate: CrateImportDropDelegate(
                    isTargeted: { state.isImportDropTargeted = $0 },
                    onImport: importDroppedURLs
                ))
        }
        .padding(SK.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skModule()
        .onAppear(perform: activateCrate)
        .onDisappear(perform: deactivateCrate)
        .onChange(of: session.page) { _, newPage in
            if newPage == .crate {
                activateCrate()
            } else {
                deactivateCrate()
            }
        }
        .onChange(of: session.selectedPad) { _, _ in
            syncCompatibleKeyWithSelectedPad()
        }
        .onChange(of: snapshot) { _, next in
            reconcileSelection(with: next)
        }
        .alert(
            "确认将采样移到废纸篓？",
            isPresented: Binding(
                get: { !state.pendingDeleteAssets.isEmpty },
                set: { if !$0 { state.pendingDeleteAssets = []; state.pendingDeleteProjects = [] } }
            )
        ) {
            Button("取消", role: .cancel) {
                state.pendingDeleteAssets = []
                state.pendingDeleteProjects = []
            }
            Button("仍移到废纸篓", role: .destructive) {
                let assets = state.pendingDeleteAssets
                state.pendingDeleteAssets = []
                state.pendingDeleteProjects = []
                performDelete(assets)
            }
        } message: {
            let names = state.pendingDeleteProjects.map(\.name).joined(separator: "、")
            Text("这些采样正在被以下工程使用：\(names)。移到废纸篓后仍可随时撤销恢复。")
        }
    }

    // MARK: Main Stage

    @ViewBuilder
    private var stageContainer: some View {
        if session.library.assets.isEmpty {
            CrateEmptyView(isFiltered: false) {
                session.page = .workbench
            }
        } else if snapshot.sleeves.isEmpty {
            CrateEmptyView(isFiltered: true) {
                state.matchSelectedPadKey = false
                let sort = session.library.query.sort
                var reset = LibraryQuery()
                reset.sort = sort
                session.library.query = reset
            }
        } else if state.viewMode == .list {
            CrateListView(
                session: session,
                snapshot: snapshot,
                state: state,
                audition: audition,
                onRequestDelete: requestDelete
            )
        } else {
            crateStage
        }
    }

    private var crateStage: some View {
        GeometryReader { proxy in
            let isPulled = (pulledSleeve != nil)
            let totalW = proxy.size.width
            let binWidth = isPulled ? floor(min(max(totalW * 0.255, 240), 348)) : totalW

            HStack(spacing: 0) {
                // Browsable 3D record crate (full width at rest, compact browsable column when a record is pulled).
                ZStack(alignment: .bottom) {
                    CrateBinRepresentable(
                        session: session,
                        snapshot: snapshot,
                        pulledSleeveID: state.pulledSleeveID,
                        scrollRequestToken: state.scrollRequestToken,
                        scrollRequestIndex: state.scrollRequestIndex,
                        scrollRequestAnimated: state.scrollRequestAnimated,
                        stepRequestToken: state.stepRequestToken,
                        stepRequestDelta: state.stepRequestDelta,
                        reduceMotion: reduceMotion,
                        onFocusChanged: { id in
                            state.focusedSleeveID = id
                        },
                        onPullSleeve: { id in
                            pullSleeve(id)
                        },
                        onReturnPulled: {
                            returnPulledRecord()
                        },
                        onArrowVertical: { delta in
                            moveTrackSelection(by: delta)
                        }
                    )

                    crateFooterHUD(compact: isPulled)
                }
                .frame(width: binWidth, height: proxy.size.height)

                // Pulled record showcase + back-cover track list beside the browsable crate.
                if let sleeve = pulledSleeve {
                    Rectangle().fill(SK.hairline).frame(width: 1)

                    let remainingW = max(totalW - binWidth - 1, 0)
                    let showcaseW = floor(min(max(remainingW * 0.44, 300), 446))

                    HStack(spacing: 12) {
                        PulledRecordStageRepresentable(
                            session: session,
                            sleeve: sleeve,
                            selectedAsset: selectedAssetForPulled,
                            audition: audition,
                            isAuditioningThisSleeve: state.isAuditionPlaying
                                && sleeve.assets.contains { $0.id == state.auditioningAssetID },
                            reduceMotion: reduceMotion,
                            onReturn: returnPulledRecord
                        )
                        .frame(width: showcaseW, height: proxy.size.height)

                        BackCoverTrackListView(
                            session: session,
                            sleeve: sleeve,
                            state: state,
                            audition: audition,
                            onReturn: returnPulledRecord,
                            onRequestDelete: requestDelete
                        )
                        .padding(.vertical, 10)
                        .padding(.trailing, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: remainingW, height: proxy.size.height)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .trailing)),
                        removal: .opacity
                    ))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.16) : SK.panel, value: state.pulledSleeveID)
        }
        .clipped()
    }

    // MARK: Crate Footer HUD

    private func crateFooterHUD(compact: Bool) -> some View {
        let current = focusedSleeve
        let index = current.flatMap { snapshot.index(of: $0.id) } ?? 0
        return HStack(spacing: 10) {
            if let current {
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.source.title)
                        .font(compact ? SK.label : SK.bodyStrong)
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                    if !compact {
                        HStack(spacing: 6) {
                            Text(CrateFormatters.sleeveSubtitle(current.source))
                                .font(SK.caption)
                                .foregroundStyle(SK.inkSecondary)
                                .lineLimit(1)
                            Text("·")
                                .foregroundStyle(SK.inkTertiary)
                            Text("\(current.assets.count) 个采样")
                                .font(SK.caption)
                                .foregroundStyle(SK.inkTertiary)
                            if let bpm = current.assets.first?.bpm {
                                Text("·")
                                    .foregroundStyle(SK.inkTertiary)
                                Text("\(CrateFormatters.bpm(bpm)) BPM")
                                    .font(SK.readout)
                                    .foregroundStyle(SK.inkSecondary)
                            }
                            if let key = current.assets.first?.key {
                                Text("·")
                                    .foregroundStyle(SK.inkTertiary)
                                Text(CrateFormatters.keyPair(key))
                                    .font(SK.readout)
                                    .foregroundStyle(SK.amber.opacity(0.9))
                            }
                        }
                    }
                }

                Spacer(minLength: 6)

                Text("\(index + 1) / \(snapshot.sleeves.count)")
                    .font(SK.readout)
                    .foregroundStyle(SK.inkTertiary)

                if !compact {
                    Button("抽出唱片") {
                        pullSleeve(current.id)
                    }
                    .buttonStyle(.skKey(light: SK.ivory, height: 24, padding: 10))
                    .help("点击当前封面或按回车抽出唱片")
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, 8)
        .background {
            LinearGradient(
                colors: [Color(hex: 0x0E0D0C).opacity(0), Color(hex: 0x0E0D0C).opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
    }

    // MARK: Import Drop Landing State

    @ViewBuilder
    private var importDropLandingOverlay: some View {
        if state.isImportDropTargeted {
            ZStack {
                Color(hex: 0x141211).opacity(0.84)
                VStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(SK.amber)
                    Text("松开导入到唱片箱")
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ivory)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .background(Color(hex: 0x1F1D1B), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(SK.amber.opacity(0.85), lineWidth: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous)
                    .strokeBorder(SK.amber, lineWidth: 1.5)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Lifecycle, MPK mini 3 & Keyboard

    private func activateCrate() {
        guard session.page == .crate else { return }
        reconcileSelection(with: snapshot)

        audition.onStateChange = { assetID, playing in
            state.auditioningAssetID = assetID
            state.isAuditionPlaying = playing
        }

        session.crateControl = { event in
            handleMPKEvent(event)
        }

        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleKeyEvent(event) ? nil : event
            }
        }
    }

    private func deactivateCrate() {
        audition.stopAndRestore(in: session)
        session.crateControl = nil
        mpkKnobAccumulator = 0
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleMPKEvent(_ event: MIDIControlEvent) -> Bool {
        switch event {
        case .knob(let index, _, let delta) where index == 0:
            // Knob 1 flips through the crate smoothly; accumulate small encoder steps.
            mpkKnobAccumulator += delta * 28.0
            let steps = mpkKnobAccumulator >= 0 ? floor(mpkKnobAccumulator) : ceil(mpkKnobAccumulator)
            if steps != 0 {
                mpkKnobAccumulator -= steps
                state.requestStep(delta: steps)
            }
            return true
        case .padDown(let index, _):
            // Pads 1-16 audition samples of the current (or pulled) sleeve.
            let targetSleeve = pulledSleeve ?? focusedSleeve
            if let sleeve = targetSleeve, sleeve.assets.indices.contains(index) {
                let raw = sleeve.assets[index]
                let asset = session.library.asset(raw.id) ?? raw
                state.selectedAssetID = asset.id
                audition.audition(asset, in: session)
            }
            return true
        case .padUp:
            return true
        default:
            return false
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard session.page == .crate else { return false }
        // Never steal typing from search field or inline rename inputs.
        if NSApp.keyWindow?.firstResponder is NSText { return false }
        // Space ALWAYS stays with the transport.
        if event.keyCode == 49 { return false }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }

        switch event.keyCode {
        case 123: // Left arrow -> previous sleeve in crate mode
            guard state.viewMode == .crate else { return false }
            state.requestStep(delta: -1)
            return true
        case 124: // Right arrow -> next sleeve in crate mode
            guard state.viewMode == .crate else { return false }
            state.requestStep(delta: 1)
            return true
        case 126: // Up arrow -> previous track when pulled or in list mode; deeper sleeve in crate mode
            if state.viewMode == .list || pulledSleeve != nil {
                moveTrackSelection(by: -1)
            } else {
                state.requestStep(delta: 1)
            }
            return true
        case 125: // Down arrow -> next track when pulled or in list mode; forward sleeve in crate mode
            if state.viewMode == .list || pulledSleeve != nil {
                moveTrackSelection(by: 1)
            } else {
                state.requestStep(delta: -1)
            }
            return true
        case 36, 76: // Return / Enter -> pull focused sleeve (or return if already pulled)
            guard state.viewMode == .crate, let current = focusedSleeve else { return false }
            if state.pulledSleeveID == current.id {
                returnPulledRecord()
            } else {
                pullSleeve(current.id)
            }
            return true
        case 53: // Escape -> return pulled record
            guard state.pulledSleeveID != nil else { return false }
            returnPulledRecord()
            return true
        default:
            return false
        }
    }

    // MARK: Actions

    private func pullSleeve(_ id: String) {
        guard let sleeve = snapshot.sleeves.first(where: { $0.id == id }) else { return }
        state.focusedSleeveID = id
        state.pulledSleeveID = id
        if let first = sleeve.assets.first {
            let live = session.library.asset(first.id) ?? first
            state.selectedAssetID = live.id
        }
        if let idx = snapshot.index(of: id) {
            state.requestJump(to: idx, animated: true)
        }
    }

    private func returnPulledRecord() {
        audition.stopAndRestore(in: session)
        state.pulledSleeveID = nil
    }

    private func moveTrackSelection(by delta: Int) {
        let items: [SampleAsset]
        if state.viewMode == .list {
            items = snapshot.sleeves.flatMap(\.assets).map { session.library.asset($0.id) ?? $0 }
        } else if let sleeve = pulledSleeve {
            items = sleeve.assets.map { session.library.asset($0.id) ?? $0 }
        } else {
            return
        }
        guard !items.isEmpty else { return }
        let currentIdx = items.firstIndex { $0.id == state.selectedAssetID } ?? 0
        let nextIdx = min(max(currentIdx + delta, 0), items.count - 1)
        let target = items[nextIdx]
        state.selectedAssetID = target.id
        audition.audition(target, in: session)
    }

    private func reconcileSelection(with next: CrateSnapshot) {
        if let focused = state.focusedSleeveID, !next.sleeves.contains(where: { $0.id == focused }) {
            state.focusedSleeveID = next.sleeves.first?.id
        } else if state.focusedSleeveID == nil {
            state.focusedSleeveID = next.sleeves.first?.id
        }
        if let pulled = state.pulledSleeveID, !next.sleeves.contains(where: { $0.id == pulled }) {
            audition.stopAndRestore(in: session)
            state.pulledSleeveID = nil
        }
    }

    private func syncCompatibleKeyWithSelectedPad() {
        guard state.matchSelectedPadKey else { return }
        if let id = session.project.pads[session.selectedPad].assetID,
           let key = session.library.asset(id)?.key {
            session.library.query.compatibleKey = key
        }
    }

    private func importDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else {
            session.post(.info, String(localized: "未找到可导入的音频文件"))
            return
        }
        Task {
            await session.importFiles(urls)
        }
    }

    private func requestDelete(_ assets: [SampleAsset]) {
        let ids = Set(assets.map(\.id))
        let usedBy = session.store.projects(using: ids)
        if !usedBy.isEmpty {
            state.pendingDeleteAssets = assets
            state.pendingDeleteProjects = usedBy
        } else {
            performDelete(assets)
        }
    }

    private func performDelete(_ assets: [SampleAsset]) {
        let ids = Set(assets.map(\.id))
        if let activeID = state.auditioningAssetID, ids.contains(activeID) {
            audition.stopAndRestore(in: session)
        }
        Task {
            do {
                try await session.library.delete(ids)
                session.post(.info, String(localized: "已将 \(ids.count) 个采样移到废纸篓"))
            } catch {
                session.post(.failure, error.localizedDescription)
            }
        }
    }

    private func restoreLastDeletion() {
        Task {
            do {
                try await session.library.restoreLastDeletion()
                session.post(.success, String(localized: "已恢复上次删除的采样"))
            } catch {
                session.post(.failure, error.localizedDescription)
            }
        }
    }
}
