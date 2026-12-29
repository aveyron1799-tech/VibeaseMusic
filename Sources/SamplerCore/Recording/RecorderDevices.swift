import CoreAudio
import Foundation

struct InputDeviceRecord: Sendable {
    var device: AudioInputDevice
    var deviceID: AudioDeviceID
}

enum AudioInputDevices {
    static func query() -> [InputDeviceRecord] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        var dataSize = size
        let status = ids.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(system, &address, 0, nil, &dataSize, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }

        var records: [InputDeviceRecord] = []
        for id in ids where hasInputChannels(id) {
            guard let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: id) else { continue }
            let name = stringProperty(kAudioObjectPropertyName, on: id) ?? uid
            records.append(InputDeviceRecord(
                device: AudioInputDevice(id: uid, name: name),
                deviceID: id
            ))
        }
        if let defaultID = defaultInputDeviceID(),
           let index = records.firstIndex(where: { $0.deviceID == defaultID }) {
            let first = records.remove(at: index)
            records.insert(first, at: 0)
        }
        if records.count > 2 {
            let rest = records[1...].sorted {
                $0.device.name.localizedStandardCompare($1.device.name) == .orderedAscending
            }
            records = [records[0]] + rest
        }
        return records
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 {
            let raw = UnsafeMutableRawPointer.allocate(
                byteCount: Int(size),
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { raw.deallocate() }
            var dataSize = size
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, raw) == noErr {
                let list = UnsafeMutableAudioBufferListPointer(
                    raw.assumingMemoryBound(to: AudioBufferList.self)
                )
                var channels = 0
                for buffer in list {
                    channels += Int(buffer.mNumberChannels)
                }
                if channels > 0 { return true }
            }
        }
        var streamAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &streamAddress, 0, nil, &streamSize) == noErr
            && streamSize >= MemoryLayout<AudioStreamID>.size
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector,
                                       on objectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(
                objectID, &address, 0, nil, &size, UnsafeMutableRawPointer(pointer)
            )
        }
        guard status == noErr, let value else { return nil }
        let string = value.takeRetainedValue() as String
        return string.isEmpty ? nil : string
    }
}

final class DeviceChangeObserver: @unchecked Sendable {
    private var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var block: AudioObjectPropertyListenerBlock?

    init?(onChange: @escaping () -> Void) {
        let listener: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
        guard status == noErr else { return nil }
        block = listener
    }

    deinit {
        guard let block else { return }
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }
}
