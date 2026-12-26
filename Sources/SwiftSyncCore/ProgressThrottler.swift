import Foundation

/// A single pending value and timer, independent of the producer's rate. Delivery is serialized;
/// the first value and finish's latest value are delivered even for a sub-interval job.
public final class ProgressThrottler<Value: Equatable & Sendable>: @unchecked Sendable {
    public static var minimumInterval: TimeInterval { 0.125 }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.personal.swiftsync.progress", qos: .utility)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let interval: TimeInterval
    private let deliver: @Sendable (Value) -> Void
    private var latest: Value?
    private var delivered: Value?
    private var lastEmission: TimeInterval = 0
    private var began = false
    private var closed = false
    private var tick: DispatchWorkItem?

    public init(interval: TimeInterval = 0.125, deliver: @escaping @Sendable (Value) -> Void) {
        self.interval = max(Self.minimumInterval, interval); self.deliver = deliver
        queue.setSpecific(key: queueKey, value: true)
    }

    public func submit(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        latest = value
        if !began {
            began = true
            // Enqueue under the lock so concurrent producers cannot overtake the first value.
            queue.async { [weak self] in self?.emitFirst(value) }
        } else if tick == nil {
            scheduleLocked(after: max(0, interval - (ProcessInfo.processInfo.systemUptime - lastEmission)))
        }
    }

    /// Synchronous fence on the delivery queue: no timer or delivery can escape after this returns.
    public func finish() {
        let finish = { [self] in
            lock.lock()
            guard !closed else { lock.unlock(); return }
            closed = true; tick?.cancel(); tick = nil
            let value = latest != delivered ? latest : nil
            latest = nil
            lock.unlock()
            if let value { deliver(value) }
        }
        if DispatchQueue.getSpecific(key: queueKey) == true { finish() } else { queue.sync(execute: finish) }
    }

    public func cancel() {
        lock.lock(); closed = true; latest = nil; tick?.cancel(); tick = nil; lock.unlock()
        if DispatchQueue.getSpecific(key: queueKey) != true { queue.sync {} }
    }

    private func emitFirst(_ value: Value) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        delivered = value; lastEmission = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        deliver(value)
    }
    private func scheduleLocked(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.emitTick() }
        tick = item; queue.asyncAfter(deadline: .now() + delay, execute: item)
    }
    private func emitTick() {
        lock.lock(); tick = nil
        guard !closed, let value = latest, value != delivered else { lock.unlock(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = interval - (now - lastEmission)
        if remaining > 0 { scheduleLocked(after: remaining); lock.unlock(); return }
        delivered = value; lastEmission = now
        lock.unlock()
        deliver(value)
    }
    deinit { tick?.cancel() }
}
