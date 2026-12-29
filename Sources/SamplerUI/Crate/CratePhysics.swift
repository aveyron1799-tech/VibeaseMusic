import Foundation

/// Per-sleeve secondary rotational dynamics for realistic neighbor lag and flip fall-through.
struct SleeveDynamicOffset {
    var positionLag: Double = 0
    var lagVelocity: Double = 0
    /// Extra tilt radians as a sleeve falls forward past vertical or bounces against neighbors.
    var tiltImpulse: Double = 0
    var tiltVelocity: Double = 0
}

/// Custom spring-momentum integrator for flipping records in a crate.
/// Runs on `NSView.displayLink`, stays O(visible sleeves) regardless of total library size,
/// always settles squarely on an integer sleeve index, and reports when it can pause.
final class CratePhysicsEngine {
    /// Continuous sleeve index (`0 ... count-1`).
    private(set) var position: Double = 0
    private(set) var velocity: Double = 0
    /// Target index while snapping or jumping to a divider / arrow key.
    private(set) var targetIndex: Int?
    private(set) var isInteracting = false
    private var lastRoundedIndex: Int = 0
    private var sleeves: [Int: SleeveDynamicOffset] = [:]

    /// Visible sleeve neighborhood maintained in `sleeves`.
    static let behindVisible = 14
    static let frontVisible = 5
    private static let maxVelocity: Double = 45.0
    private static let softWallOvershoot: Double = 0.8

    var roundedIndex: Int { lastRoundedIndex }

    func clampedIndex(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(Int(position.rounded()), 0), count - 1)
    }

    struct StepOutcome {
        var isAtRest: Bool
        var crossedSleeveBoundary: Bool
        var roundedIndex: Int
    }

    func clamp(to count: Int) {
        let maxIdx = max(count - 1, 0)
        position = min(max(position, 0), Double(maxIdx))
        if let target = targetIndex {
            targetIndex = min(max(target, 0), maxIdx)
        }
        lastRoundedIndex = min(max(Int(position.rounded()), 0), maxIdx)
    }

    func snapImmediately(to index: Int, count: Int) {
        let clamped = min(max(index, 0), max(count - 1, 0))
        position = Double(clamped)
        velocity = 0
        targetIndex = nil
        isInteracting = false
        lastRoundedIndex = clamped
        sleeves.removeAll(keepingCapacity: true)
    }

    func jump(to index: Int, count: Int) {
        guard count > 0 else { return }
        let clamped = min(max(index, 0), count - 1)
        isInteracting = false
        targetIndex = clamped
        // Give a small initial kick toward the target so the flip feels immediate.
        let delta = Double(clamped) - position
        if abs(delta) > 0.01 {
            velocity = min(max(velocity * 0.35 + min(max(delta * 5.2, -26), 26), -Self.maxVelocity), Self.maxVelocity)
        }
    }

    func stepBy(delta: Double, count: Int) {
        guard count > 0 else { return }
        let base = targetIndex ?? clampedIndex(count: count)
        let stepCount: Int
        if abs(delta) < 1 {
            // Fine encoder delta: accumulate continuously and snap to nearest on release.
            applyDirectDelta(delta, count: count)
            endInteraction(count: count)
            return
        } else {
            stepCount = Int(delta.rounded())
        }
        jump(to: base + stepCount, count: count)
    }

    func beginInteraction() {
        isInteracting = true
        targetIndex = nil
    }

    /// Direct continuous scroll / drag displacement in sleeve units.
    func applyDirectDelta(_ deltaSleeves: Double, count: Int, dtEstimate: Double = 1.0 / 60.0) {
        guard count > 0 else { return }
        targetIndex = nil
        let maxPos = Double(max(count - 1, 0))
        var next = position + deltaSleeves
        // Soft rubber-band resistance past the front or back wall of the crate.
        if next < 0 {
            next = position + deltaSleeves * 0.28
            next = max(next, -0.45)
        } else if next > maxPos {
            next = position + deltaSleeves * 0.28
            next = min(next, maxPos + 0.45)
        }
        let actualDelta = next - position
        position = next
        lastRoundedIndex = clampedIndex(count: count)
        let instantVel = actualDelta / max(dtEstimate, 0.004)
        velocity = min(max(velocity * 0.45 + instantVel * 0.55, -Self.maxVelocity), Self.maxVelocity)
        injectNeighborImpulse(delta: actualDelta, count: count)
    }

    /// Discrete scroll wheel detent impulse.
    func applyImpulse(_ deltaSleeves: Double, count: Int) {
        guard count > 0 else { return }
        isInteracting = false
        let base = targetIndex.map(Double.init) ?? position
        let desired = min(max((base + deltaSleeves).rounded(), 0), Double(count - 1))
        targetIndex = Int(desired)
        velocity = min(max(velocity + deltaSleeves * 7.5, -Self.maxVelocity), Self.maxVelocity)
        injectNeighborImpulse(delta: deltaSleeves * 0.35, count: count)
    }

    func endInteraction(count: Int) {
        guard count > 0 else { return }
        isInteracting = false
        let maxIdx = Double(count - 1)
        // Project momentum to pick a natural landing sleeve, then engage the spring.
        let friction = 5.4
        let projected = position + velocity / friction
        let clamped = min(max(projected.rounded(), 0), maxIdx)
        targetIndex = Int(clamped)
    }

    func effectiveOffset(for index: Int) -> (offset: Double, tiltImpulse: Double) {
        let base = Double(index) - position
        guard let dyn = sleeves[index] else { return (base, 0) }
        return (base + dyn.positionLag, dyn.tiltImpulse)
    }

    /// Advances the crate physics by `dt` seconds.
    func step(dt rawDT: Double, count: Int) -> StepOutcome {
        guard count > 0 else {
            position = 0
            velocity = 0
            targetIndex = nil
            isInteracting = false
            lastRoundedIndex = 0
            sleeves.removeAll(keepingCapacity: true)
            return StepOutcome(isAtRest: true, crossedSleeveBoundary: false, roundedIndex: 0)
        }
        let dt = min(max(rawDT, 1.0 / 240.0), 1.0 / 24.0)
        let maxIdx = Double(count - 1)
        let previousPosition = position

        if !isInteracting {
            if let target = targetIndex {
                let targetPos = Double(target)
                let dist = targetPos - position
                // Longer jumps use brisk travel; final approach uses a crisp tactile spring.
                let stiffness: Double = abs(dist) > 2.5 ? 58.0 : 125.0
                let damping: Double = abs(dist) > 2.5 ? 13.5 : 19.5
                let accel = stiffness * dist - damping * velocity
                velocity = min(max(velocity + accel * dt, -Self.maxVelocity), Self.maxVelocity)
                position += velocity * dt
            } else {
                // Free coasting with viscous drag until slow enough to choose a landing sleeve.
                let drag = exp(-4.8 * dt)
                velocity = min(max(velocity * drag, -Self.maxVelocity), Self.maxVelocity)
                position += velocity * dt
                if position < 0 || position > maxIdx || abs(velocity) < 3.2 {
                    endInteraction(count: count)
                }
            }
            let minPos = -Self.softWallOvershoot
            let maxPos = maxIdx + Self.softWallOvershoot
            if position < minPos {
                position = minPos
                if velocity < 0 { velocity = 0 }
            } else if position > maxPos {
                position = maxPos
                if velocity > 0 { velocity = 0 }
            }
        } else {
            // While finger/mouse is held, bleed velocity when still so stopping mid-gesture feels dead-accurate.
            velocity = min(max(velocity * exp(-10.0 * dt), -Self.maxVelocity), Self.maxVelocity)
        }

        let moved = position - previousPosition
        if abs(moved) > 0.0001 {
            injectNeighborImpulse(delta: moved, count: count)
        }

        // Update only visible neighborhood sleeve springs (O(20) constant time even for 300+ sleeves).
        let center = min(max(Int(position.rounded()), 0), count - 1)
        let minVisible = max(0, center - Self.frontVisible - 2)
        let maxVisible = min(count - 1, center + Self.behindVisible + 2)
        sleeves = sleeves.filter { $0.key >= minVisible && $0.key <= maxVisible }

        var anySleeveMoving = false
        if minVisible <= maxVisible {
            for idx in minVisible...maxVisible {
                guard var dyn = sleeves[idx] else { continue }
                // Neighbor coupling: slight physical lag proportional to distance from focal sleeve.
                let offset = Double(idx) - position
                let localStiff = offset < 0 ? 150.0 : 185.0
                let localDamp = offset < 0 ? 16.5 : 21.0

                let lagAcc = -localStiff * dyn.positionLag - localDamp * dyn.lagVelocity
                dyn.lagVelocity += lagAcc * dt
                dyn.positionLag += dyn.lagVelocity * dt

                // Extra rotational follow-through as a sleeve falls forward past vertical.
                let tiltStiff = 130.0
                let tiltDamp = 15.0
                let tiltAcc = -tiltStiff * dyn.tiltImpulse - tiltDamp * dyn.tiltVelocity
                dyn.tiltVelocity += tiltAcc * dt
                dyn.tiltImpulse += dyn.tiltVelocity * dt

                if abs(dyn.positionLag) < 0.0005 && abs(dyn.lagVelocity) < 0.002
                    && abs(dyn.tiltImpulse) < 0.0005 && abs(dyn.tiltVelocity) < 0.002 {
                    sleeves.removeValue(forKey: idx)
                } else {
                    sleeves[idx] = dyn
                    anySleeveMoving = true
                }
            }
        }

        let newRounded = min(max(Int(position.rounded()), 0), count - 1)
        let crossed = newRounded != lastRoundedIndex
        lastRoundedIndex = newRounded

        var atRest = false
        if !isInteracting, let target = targetIndex {
            let err = abs(position - Double(target))
            if err < 0.0008 && abs(velocity) < 0.004 && !anySleeveMoving {
                position = Double(target)
                velocity = 0
                targetIndex = nil
                sleeves.removeAll(keepingCapacity: true)
                atRest = true
            }
        } else if !isInteracting && targetIndex == nil && abs(velocity) < 0.004 && !anySleeveMoving {
            let snapped = Double(newRounded)
            if abs(position - snapped) < 0.0008 {
                position = snapped
                velocity = 0
                atRest = true
            }
        }

        return StepOutcome(isAtRest: atRest, crossedSleeveBoundary: crossed, roundedIndex: newRounded)
    }

    private func injectNeighborImpulse(delta: Double, count: Int) {
        guard count > 0 else { return }
        let center = min(max(Int(position.rounded()), 0), count - 1)
        let clampedDelta = min(max(delta, -0.65), 0.65)
        for offset in -3...5 {
            let idx = center + offset
            guard idx >= 0 && idx < count else { continue }
            var dyn = sleeves[idx] ?? SleeveDynamicOffset()
            // Trailing sleeves lag slightly behind the focal sleeve; flipped sleeves kick forward past vertical.
            let falloff = exp(-abs(Double(offset)) * 0.55)
            let lagSign = Double(offset) >= 0 ? 1.0 : -0.7
            dyn.positionLag = min(max(dyn.positionLag + clampedDelta * 0.22 * falloff * lagSign, -0.32), 0.32)
            // Forward flip (delta > 0) nudges the passing sleeve to lean eagerly forward into the drop.
            let passZone = exp(-pow(Double(offset) + 0.35, 2) * 1.4)
            dyn.tiltVelocity += clampedDelta * 14.0 * passZone
            dyn.tiltVelocity = min(max(dyn.tiltVelocity, -4.5), 4.5)
            sleeves[idx] = dyn
        }
    }
}
