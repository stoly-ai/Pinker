import CoreAudio
import Darwin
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
    }

    enum ProbeError: LocalizedError {
        case processList(OSStatus)

        var errorDescription: String? {
            switch self {
            case .processList(let status): "读取 Core Audio 进程列表失败（OSStatus \(status)）"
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
            bundleID: bundleID
        )
    }

    static func isOutputActive(for pid: pid_t, bundleID: String?) -> Bool {
        guard let states = try? processIDs().compactMap(readState) else { return false }
        let group = getpgid(pid)
        return states.contains { state in
            guard state.isRunningOutput else { return false }
            if state.pid == pid { return true }
            if group > 0, getpgid(state.pid) == group { return true }
            return BrowserAudioAttribution.isHelper(audioBundle: state.bundleID, frontBundle: bundleID)
        }
    }

    static func snapshot() throws -> Snapshot {
        let ids = try processIDs()
        let states = ids.compactMap(readState)
        return Snapshot(
            processCount: ids.count,
            activeOutputCount: states.count(where: \.isRunningOutput),
            activeIOCount: states.count(where: \.isRunning),
            bundleIDCount: states.count(where: \.hasBundleID),
            unreadableCount: ids.count - states.count,
            ownOutputActive: states.contains { $0.pid == getpid() && $0.isRunningOutput }
        )
    }
}

enum BrowserAudioAttribution {
    static func isHelper(audioBundle: String?, frontBundle: String?) -> Bool {
        guard let audio = audioBundle?.lowercased(), let front = frontBundle?.lowercased() else { return false }
        if audio == front { return true }
        guard audio.hasPrefix(front + ".") else { return false }
        let rest = audio.dropFirst(front.count + 1)
        let component = rest.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? String(rest)
        switch component {
        case "helper", "plugin", "gpu", "webkit", "renderer": return true
        default: return false
        }
    }
}
