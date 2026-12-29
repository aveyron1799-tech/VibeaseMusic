import Foundation
import Observation

public enum MIDIControlEvent: Sendable, Equatable {
    /// `index` is 0...15: hardware bank A is 0...7, bank B is 8...15.
    case padDown(index: Int, velocity: Double)
    case padUp(index: Int)
    case padPressure(Double)
    case keyDown(note: Int, velocity: Double)
    case keyUp(note: Int)
    /// `value` is the raw position 0...1, `delta` the change since the previous message.
    case knob(index: Int, value: Double, delta: Double)
    /// -1...1, springs back to 0.
    case joystickX(Double)
    /// -1...1, springs back to 0.
    case joystickY(Double)
    case sustain(Bool)
    /// The device vanished; anything it was holding must be released.
    case disconnected
}

public struct MIDIDeviceInfo: Identifiable, Hashable, Sendable {
    public var id: Int32
    public var name: String
    public var isOnline: Bool

    public init(id: Int32, name: String, isOnline: Bool) {
        self.id = id
        self.name = name
        self.isOnline = isOnline
    }
}

/// A physical control that can be assigned with MIDI learn.
public enum MIDITarget: Hashable, Codable, Sendable {
    case pad(Int)
    case knob(Int)
    case joystickX
    case joystickY
}

public struct MIDIAddress: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case note, controlChange, pitchBend }
    public var kind: Kind
    /// 0...15
    public var channel: Int
    public var number: Int

    public init(kind: Kind, channel: Int, number: Int) {
        self.kind = kind
        self.channel = channel
        self.number = number
    }
}

/// Which message drives which control.
public struct MIDIMap: Codable, Hashable, Sendable {
    public var programName: String
    public var padChannel: Int
    public var keyChannel: Int
    public var controls: [MIDIAddress: MIDITarget]

    public init(programName: String, padChannel: Int, keyChannel: Int, controls: [MIDIAddress: MIDITarget]) {
        self.programName = programName
        self.padChannel = padChannel
        self.keyChannel = keyChannel
        self.controls = controls
    }
}

@MainActor
@Observable
public final class MIDIController {
    public private(set) var devices: [MIDIDeviceInfo] = []
    public private(set) var activeDevice: MIDIDeviceInfo?
    /// Program currently loaded in the MPK, e.g. "PGM:MPC". Read from the device, never written.
    public private(set) var programName: String?
    public private(set) var map: MIDIMap?
    /// While set, the next message from the device is bound to this control.
    public var learnTarget: MIDITarget?
    public private(set) var hasCustomBindings = false

    /// Called on the CoreMIDI thread before `onEvent`. Used to start voices without a main-thread hop.
    @ObservationIgnored public nonisolated(unsafe) var realtimeHandler: (@Sendable (MIDIControlEvent) -> Void)?
    /// Called on the main actor, in order.
    @ObservationIgnored public var onEvent: ((MIDIControlEvent) -> Void)?

    public init(defaults: UserDefaults = .standard) {}

    public func start() {}
    public func stop() {}
    public func resetBindings() {}
}
