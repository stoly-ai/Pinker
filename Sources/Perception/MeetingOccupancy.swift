import CoreAudio
import CoreMediaIO
import Foundation

/// Camera or a process's live microphone input. Callers inject the checks in tests.
struct MeetingOccupancy: Sendable {
    var cameraInUse: @Sendable () -> Bool
    var microphoneInUse: @Sendable () -> Bool

    func isMeeting() -> Bool { cameraInUse() || microphoneInUse() }

    static let live = MeetingOccupancy(
        cameraInUse: MeetingHardware.cameraRunning,
        microphoneInUse: MeetingHardware.microphoneInputRunning
    )
}

enum MeetingHardware {
    static func cameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var dataSize: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let stride = MemoryLayout<CMIODeviceID>.size
        guard Int(dataSize).isMultiple(of: stride) else { return false }
        let count = Int(dataSize) / stride
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var used = dataSize
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, used, &used, &devices) == noErr,
              Int(used).isMultiple(of: stride) else { return false }
        return devices.prefix(Int(used) / stride).contains { device in
            var runningAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard CMIOObjectGetPropertyData(device, &runningAddress, 0, nil, runningSize, &runningSize, &running) == noErr else {
                return false
            }
            return running != 0
        }
    }

    /// True when some process has a live *input* stream. Playback-only devices (headphones) do not count.
    static func microphoneInputRunning() -> Bool {
        if #available(macOS 14.2, *) {
            if let processes = processObjects(), !processes.isEmpty {
                return processes.contains { object in
                    bool(object, kAudioProcessPropertyIsRunningInput)
                }
            }
        }
        return inputDeviceHasLiveStream()
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        guard Int(size).isMultiple(of: stride) else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(system, &address, 0, nil, &size, base)
        }
        guard status == noErr, Int(size).isMultiple(of: stride) else { return nil }
        return Array(ids.prefix(Int(size) / stride))
    }

    private static func bool(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<UInt32>.size) else { return false }
        return value != 0
    }

    private static func inputDeviceHasLiveStream() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let stride = MemoryLayout<AudioDeviceID>.size
        guard Int(dataSize).isMultiple(of: stride) else { return false }
        var devices = [AudioDeviceID](repeating: 0, count: Int(dataSize) / stride)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &devices) == noErr,
              Int(dataSize).isMultiple(of: stride) else { return false }
        return devices.prefix(Int(dataSize) / stride).contains { device in
            guard hasInputChannels(device) else { return false }
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &runningSize, &running) == noErr,
                  runningSize == UInt32(MemoryLayout<UInt32>.size) else { return false }
            return running != 0
        }
    }

    private static func hasInputChannels(_ device: AudioDeviceID) -> Bool {
        var inputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var inputSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &inputAddress, 0, nil, &inputSize) == noErr,
              inputSize >= MemoryLayout<UInt32>.size else { return false }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(inputSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { buffer.deallocate() }
        var used = inputSize
        guard AudioObjectGetPropertyData(device, &inputAddress, 0, nil, &used, buffer) == noErr,
              used >= MemoryLayout<UInt32>.size, used <= inputSize else { return false }
        let count = Int(buffer.assumingMemoryBound(to: UInt32.self).pointee)
        guard bufferListIsValid(byteCount: Int(used), bufferCount: count) else { return false }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer<AudioBufferList>(OpaquePointer(buffer)))
        return list.prefix(count).contains { $0.mNumberChannels > 0 }
    }

    static var bufferListHeaderBytes: Int {
        MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) ?? MemoryLayout<UInt32>.size
    }

    static func bufferListIsValid(byteCount: Int, bufferCount: Int) -> Bool {
        guard bufferCount >= 0 else { return false }
        let offset = bufferListHeaderBytes
        let stride = MemoryLayout<AudioBuffer>.stride
        if bufferCount > 0 {
            guard stride > 0, bufferCount <= (Int.max - offset) / stride else { return false }
        }
        return byteCount >= offset + bufferCount * stride
    }
}
