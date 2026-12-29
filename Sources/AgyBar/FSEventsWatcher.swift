import CoreServices
import Foundation

/// Recursive CoreServices `FSEvents` directory watcher with trailing debounce.
final class FSEventsWatcher: @unchecked Sendable {
    private let path: String
    private let debounceInterval: TimeInterval
    private let onSettled: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.agybar.fsevents")

    private var stream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?

    init(
        path: String,
        debounceInterval: TimeInterval = 60.0,
        onSettled: @escaping @Sendable () -> Void
    ) {
        self.path = path
        self.debounceInterval = debounceInterval
        self.onSettled = onSettled
    }

    deinit {
        stop()
    }

    /// Starts watching `path` recursively if it exists on disk and the stream is not already active.
    func ensureStarted() {
        queue.sync {
            guard stream == nil else { return }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                return
            }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.scheduleDebouncedCallback()
            }

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
                    | kFSEventStreamCreateFlagIgnoreSelf
            )

            let paths = [path] as CFArray
            guard let newStream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                paths,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                1.0,
                flags
            ) else {
                return
            }

            FSEventStreamSetDispatchQueue(newStream, queue)
            if FSEventStreamStart(newStream) {
                stream = newStream
            } else {
                FSEventStreamInvalidate(newStream)
                FSEventStreamRelease(newStream)
            }
        }
    }

    func stop() {
        queue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
    }

    private func scheduleDebouncedCallback() {
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceWorkItem = nil
            self.onSettled()
        }
        debounceWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }
}
