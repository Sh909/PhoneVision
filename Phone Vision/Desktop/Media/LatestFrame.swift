#if os(macOS)
import Foundation

/// Hands values to slow work on its own queue, one at a time and always the newest: what
/// arrives while the work is busy replaces what was waiting. So decoding never waits for the
/// effects; a Mac that cannot keep up skips single frames instead of falling behind.
final class LatestFrame<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue
    private let work: (Value) -> Void
    private var waiting: Value?
    private var scheduled = false

    init(label: String, work: @escaping (Value) -> Void) {
        queue = DispatchQueue(label: label, qos: .userInteractive, autoreleaseFrequency: .workItem)
        self.work = work
    }

    /// Never blocks.
    func offer(_ value: Value) {
        lock.lock()
        waiting = value
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.async { self.run() } }
    }

    /// Forgets the value that was waiting (the stream ended).
    func clear() { lock.lock(); waiting = nil; lock.unlock() }

    private func run() {
        lock.lock()
        let next = waiting
        waiting = nil
        if next == nil { scheduled = false }
        lock.unlock()
        guard let next else { return }
        work(next)
        queue.async { self.run() }
    }
}
#endif
