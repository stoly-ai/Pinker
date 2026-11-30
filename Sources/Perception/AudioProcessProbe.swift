import AVFoundation
import CoreAudio
import Foundation

@available(macOS 14.2, *)
enum AudioProcessProbe {
    private struct ProcessState {
        let pid: pid_t
        let isRunning: Bool
        let isRunningOutput: Bool
        let hasBundleID: Bool
        let bundleID: String?
    }

    struct Snapshot {
        let processCount: Int
        let activeOutputCount: Int
        let activeIOCount: Int
        let bundleIDCount: Int
        let unreadableCount: Int
        let ownOutputActive: Bool
        let activeOutputPIDs: Set<pid_t>
        let activeOutputBundleIDs: Set<String>
    }

    struct PlaybackCheck {
        let before: Snapshot
        let during: Snapshot
        let after: Snapshot
    }

    enum ProbeError: LocalizedError {
        case processList(OSStatus)
        case testSound

        var errorDescription: String? {
            switch self {
            case .processList(let status): "读取 Core Audio 进程列表失败（OSStatus \(status)）"
            case .testSound: "无法播放系统测试音"
            }
        }
    }

    private static func processIDs() throws -> [AudioObjectID] {
        var address = property(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        // Processes can connect between the size query and the data query.
        for attempt in 0...1 {
            var size: UInt32 = 0
            let sizeStatus = AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
            guard sizeStatus == noErr else { throw ProbeError.processList(sizeStatus) }
            guard size > 0 else { return [] }
            let stride = MemoryLayout<AudioObjectID>.stride
            guard Int(size).isMultiple(of: stride) else {
                throw ProbeError.processList(kAudioHardwareBadPropertySizeError)
            }
            var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
            let status = ids.withUnsafeMutableBufferPointer { buffer -> OSStatus in
                guard let baseAddress = buffer.baseAddress else { return kAudioHardwareBadPropertySizeError }
                return AudioObjectGetPropertyData(system, &address, 0, nil, &size, baseAddress)
            }
            if status == noErr { return Array(ids.prefix(Int(size) / stride)) }
            if status != kAudioHardwareBadPropertySizeError || attempt == 1 {
                throw ProbeError.processList(status)
            }
        }
        throw ProbeError.processList(kAudioHardwareBadPropertySizeError)
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func readState(_ id: AudioObjectID) -> ProcessState? {
        func read(_ selector: AudioObjectPropertySelector, into value: UnsafeMutableRawPointer, size: Int) -> Bool {
            var address = property(selector)
            var byteCount = UInt32(size)
            return AudioObjectGetPropertyData(id, &address, 0, nil, &byteCount, value) == noErr
                && byteCount == UInt32(size)
        }

        var pid: pid_t = 0
        var running: UInt32 = 0
        var output: UInt32 = 0
        guard read(kAudioProcessPropertyPID, into: &pid, size: MemoryLayout<pid_t>.size),
              read(kAudioProcessPropertyIsRunning, into: &running, size: MemoryLayout<UInt32>.size),
              read(kAudioProcessPropertyIsRunningOutput, into: &output, size: MemoryLayout<UInt32>.size)
        else { return nil }

        var bundle: Unmanaged<CFString>?
        let readBundle = read(
            kAudioProcessPropertyBundleID, into: &bundle, size: MemoryLayout<Unmanaged<CFString>?>.size
        )
        let bundleID = bundle?.takeRetainedValue() as String?
        return ProcessState(
            pid: pid, isRunning: running != 0, isRunningOutput: output != 0,
            hasBundleID: readBundle && (bundleID.map { !$0.isEmpty } ?? false),
            bundleID: readBundle ? bundleID?.lowercased() : nil
        )
    }

    static func snapshot() throws -> Snapshot {
        let ids = try processIDs()
        let states = ids.compactMap(readState)
        let activeOutputs = states.filter(\.isRunningOutput)
        return Snapshot(
            processCount: ids.count,
            activeOutputCount: activeOutputs.count,
            activeIOCount: states.count(where: \.isRunning),
            bundleIDCount: states.count(where: \.hasBundleID),
            unreadableCount: ids.count - states.count,
            ownOutputActive: activeOutputs.contains { $0.pid == getpid() },
            activeOutputPIDs: Set(activeOutputs.map(\.pid)),
            activeOutputBundleIDs: Set(activeOutputs.compactMap(\.bundleID))
        )
    }

    @MainActor
    static func checkPlayback() async throws -> PlaybackCheck {
        let before = try snapshot()
        let sound = URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff")
        let player = try AVAudioPlayer(contentsOf: sound)
        player.volume = 0.05
        player.numberOfLoops = -1
        guard player.play() else { throw ProbeError.testSound }
        defer { player.stop() }

        var during = try snapshot()
        for _ in 0..<15 where !during.ownOutputActive {
            try await Task.sleep(for: .milliseconds(100))
            during = try snapshot()
        }
        player.stop()
        var after = try snapshot()
        for _ in 0..<20 where after.ownOutputActive {
            try await Task.sleep(for: .milliseconds(100))
            after = try snapshot()
        }
        return PlaybackCheck(before: before, during: during, after: after)
    }
}
