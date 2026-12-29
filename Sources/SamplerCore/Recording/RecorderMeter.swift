import Foundation
import Synchronization

final class RecorderMeter: @unchecked Sendable {
    static let capacity = 256

    private let peakBits = Atomic<UInt32>(0)
    private let cursor = Atomic<UInt64>(0)
    private let slots: UnsafeMutablePointer<Atomic<UInt32>>

    init() {
        slots = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: Self.capacity)
        for index in 0..<Self.capacity {
            slots.advanced(by: index).initialize(to: Atomic<UInt32>(0))
        }
    }

    deinit {
        slots.deinitialize(count: Self.capacity)
        slots.deallocate()
    }

    func update(peak: Float, appendPeak: Bool) {
        peakBits.store(peak.bitPattern, ordering: .relaxed)
        guard appendPeak else { return }
        let index = cursor.load(ordering: .relaxed)
        let clamped = max(0, min(1, peak))
        slots[Int(index % UInt64(Self.capacity))].store(clamped.bitPattern, ordering: .relaxed)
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
            result.append(Float(bitPattern: slots[index].load(ordering: .relaxed)))
        }
        return result
    }

    func resetPeak() {
        peakBits.store(0, ordering: .relaxed)
    }

    func reset() {
        peakBits.store(0, ordering: .relaxed)
        cursor.store(0, ordering: .releasing)
        for index in 0..<Self.capacity {
            slots[index].store(0, ordering: .relaxed)
        }
    }
}
