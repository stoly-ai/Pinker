import CoreServices
import Foundation

/// 监听明文记忆目录。启停和回调都走同一条串行队列，避免句柄被并发释放。
final class MemoryDirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.stoly.pixelpet.memory.fsevents")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var stream: FSEventStreamRef?
    private var handler: (@Sendable (URL) -> Void)?
    private var pending = Set<String>()
    private var debounce: DispatchWorkItem?
    private var debounceInterval: TimeInterval = 0.3

    init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    func start(path: String, debounce: TimeInterval, handler: @escaping @Sendable (URL) -> Void) {
        sync {
            stopOnQueue()
            debounceInterval = debounce
            self.handler = handler
            let box = WatcherContext(owner: self)
            let retained = Unmanaged.passRetained(box).toOpaque()
            var context = FSEventStreamContext(
                version: 0,
                info: retained,
                retain: nil,
                release: { info in
                    guard let info else { return }
                    Unmanaged<WatcherContext>.fromOpaque(info).release()
                },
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
            ) else {
                Unmanaged<WatcherContext>.fromOpaque(retained).release()
                self.handler = nil
                return
            }
            self.stream = stream
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        sync { stopOnQueue() }
    }

    deinit {
        sync { stopOnQueue() }
    }

    private func sync(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    private func stopOnQueue() {
        debounce?.cancel()
        debounce = nil
        pending.removeAll()
        handler = nil
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private static let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
        guard let info else { return }
        let box = Unmanaged<WatcherContext>.fromOpaque(info).takeUnretainedValue()
        guard let watcher = box.owner else { return }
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
        for url in urls {
            pending.insert(url.path)
        }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        debounce = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private func flush() {
        let paths = pending
        pending.removeAll()
        guard let handler else { return }
        for path in paths {
            handler(URL(fileURLWithPath: path))
        }
    }
}

private final class WatcherContext {
    weak var owner: MemoryDirectoryWatcher?

    init(owner: MemoryDirectoryWatcher) {
        self.owner = owner
    }
}
