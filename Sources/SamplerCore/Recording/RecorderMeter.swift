import Foundation
import Synchronization

final class RecorderMeter: @unchecked Sendable {
    static let capacity = 256

    private final class Slot: @unchecked Sendable {
        let bits = Atomic<UInt32>(0)
    }

    private let peakBits = Atomic<UInt32>(0)
    private let cursor = Atomic<UInt64>(0)
    private let slots: [Slot]

    init() {
        slots = (0..<Self.capacity).map { _ in Slot() }
    }

    func update(peak: Float, appendPeak: Bool) {
        peakBits.store(peak.bitPattern, ordering: .relaxed)
        guard appendPeak else { return }
        let index = cursor.load(ordering: .relaxed)
        let clamped = max(0, min(1, peak))
        slots[Int(index % UInt64(Self.capacity))].bits.store(clamped.bitPattern, ordering: .relaxed)
        cursor.store(index &+ 1, ordering: .releasing)
    }

    var peak: Float {
        Float(bitPattern: peakBits.load(ordering: .relaxed))
    }

    func livePeaks() -> [Float] {
        let end = cursor.load(ordering: .acquiring)
        let count = Int(min(end, UInt64(Self.capacity)))
        guard count > 0 else { return [] }
        let start = end - UInt64(count)
        var result: [Float] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            let index = Int((start + UInt64(offset)) % UInt64(Self.capacity))
            result.append(Float(bitPattern: slots[index].bits.load(ordering: .relaxed)))
        }
        return result
    }

    func resetPeak() {
        peakBits.store(0, ordering: .relaxed)
    }

    func reset() {
        peakBits.store(0, ordering: .relaxed)
        cursor.store(0, ordering: .releasing)
        for slot in slots {
            slot.bits.store(0, ordering: .relaxed)
        }
    }
}
