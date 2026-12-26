import Foundation
import CoreServices

public final class FSEventsWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let callback: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.personal.swiftsync.fsevents", qos: .utility)
    public init(path: String, callback: @escaping @Sendable () -> Void) throws {
        self.callback = callback
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let handler: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue().callback()
        }
        guard let stream = FSEventStreamCreate(nil, handler, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
                                                   | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)) else {
            throw SyncError("无法创建文件夹监控。")
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else { stop(); throw SyncError("无法启动文件夹监控。") }
    }
    public func stop() {
        if let stream {
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream)
            // Drain callbacks before the unretained context can be destroyed.
            queue.sync {}
            FSEventStreamRelease(stream); self.stream = nil
        }
    }
    deinit { stop() }
}
