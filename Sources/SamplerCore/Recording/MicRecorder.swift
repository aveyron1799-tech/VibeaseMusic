import Foundation
import Observation

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// CoreAudio device UID, stable across reconnects.
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum MicRecorderError: LocalizedError {
    case permissionDenied
    case noInput
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: return String(localized: "没有麦克风权限，请在系统设置的“隐私与安全性”中开启")
        case .noInput: return String(localized: "没有可用的录音设备")
        case .failed(let reason): return String(localized: "录音失败：\(reason)")
        }
    }
}

@MainActor
@Observable
public final class MicRecorder {
    public enum State: Equatable { case idle, monitoring, armed, recording }

    public private(set) var state: State = .idle
    public private(set) var devices: [AudioInputDevice] = []
    public var selectedDeviceID: String?
    /// Seconds recorded so far.
    public private(set) var elapsed: TimeInterval = 0
    /// When armed, recording begins once the input crosses this level.
    public var thresholdDb: Double = -36
    public static let maximumDuration: TimeInterval = 300

    /// Linear peak, polled by the level meter each frame. Any thread.
    @ObservationIgnored public nonisolated var inputPeak: Float { 0 }

    /// Rolling peaks of the current take for the live waveform, newest last. Any thread.
    public nonisolated func livePeaks() -> [Float] { [] }

    public init() {}

    public func refreshDevices() {}

    /// Asks for microphone access on first use, then opens the input for metering only.
    public func startMonitoring() async throws { throw MicRecorderError.noInput }
    public func stopMonitoring() { state = .idle }

    /// `waitForSignal` arms the recorder; otherwise it starts at once. Keeps 50 ms of
    /// pre-roll so the attack that crossed the threshold is not lost.
    public func start(waitForSignal: Bool) throws { throw MicRecorderError.noInput }

    /// Ends the take. `nil` when nothing was captured.
    public func finish() async -> SampleBuffer? { nil }
    public func cancel() {}
}
