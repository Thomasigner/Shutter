import Foundation

/// Long-running work that an update must not interrupt.
final class Activity: @unchecked Sendable {
    static let exports = Activity()

    private let lock = NSLock()
    private var count = 0

    func begin() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func end() {
        lock.lock()
        count = max(0, count - 1)
        lock.unlock()
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return count > 0
    }
}
