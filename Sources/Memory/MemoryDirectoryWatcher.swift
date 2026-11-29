import CoreServices
import Foundation

/// 监听明文记忆目录。事件先做防抖，调用方自己忽略刚写过的路径。
final class MemoryDirectoryWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var queue: DispatchQueue?
    private var handler: (@Sendable (URL) -> Void)?
    private var pending = Set<String>()
    private var debounce: DispatchWorkItem?
    private var debounceInterval: TimeInterval = 0.3

    func start(path: String, debounce: TimeInterval, handler: @escaping @Sendable (URL) -> Void) {
        stop()
        lock.lock()
        debounceInterval = debounce
        self.handler = handler
        let queue = DispatchQueue(label: "ai.stoly.pixelpet.memory.fsevents")
        self.queue = queue
        lock.unlock()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            UInt32(kFSEventStreamCreateFlagFileEvents)
                | UInt32(kFSEventStreamCreateFlagUseCFTypes)
                | UInt32(kFSEventStreamCreateFlagNoDefer)
        )
        guard let stream = FSEventStreamCreate(
            nil,
            Self.callback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    func stop() {
        lock.lock()
        debounce?.cancel()
        debounce = nil
        pending.removeAll()
        handler = nil
        let stream = self.stream
        self.stream = nil
        lock.unlock()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private static let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
        guard let info else { return }
        let watcher = Unmanaged<MemoryDirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
        let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
        var urls: [URL] = []
        let count = min(numEvents, CFArrayGetCount(array))
        for index in 0..<count {
            guard let value = CFArrayGetValueAtIndex(array, index) else { continue }
            let text = Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
            urls.append(URL(fileURLWithPath: text))
        }
        watcher.enqueue(urls)
    }

    private func enqueue(_ urls: [URL]) {
        lock.lock()
        for url in urls {
            pending.insert(url.path)
        }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        debounce = work
        let queue = queue
        let delay = debounceInterval
        lock.unlock()
        queue?.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flush() {
        lock.lock()
        let paths = pending
        pending.removeAll()
        let handler = handler
        lock.unlock()
        guard let handler else { return }
        for path in paths {
            handler(URL(fileURLWithPath: path))
        }
    }
}
