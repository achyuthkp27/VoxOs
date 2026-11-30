import Foundation

/// A short trail of what the app was doing, so a stall can be read instead of guessed at.
/// Marks are cheap (a lock and an append) and only the last `capacity` are kept.
public enum ActivityTrail {
    public static let capacity = 24
    private static let lock = NSLock()
    // Guarded by `lock`.
    nonisolated(unsafe) private static var entries: [(Date, String)] = []

    public static func mark(_ what: @autoclosure () -> String) {
        let text = what()
        lock.lock()
        defer { lock.unlock() }
        entries.append((Date(), text))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    /// Immutable after setup, and DateFormatter is thread-safe for formatting.
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    public static func recent() -> [String] {
        // Copy under the lock, format outside it: `mark` is called from the event-tap callback
        // while it holds the shortcut state lock, so every millisecond this lock is held during
        // a stall report is a millisecond the whole machine's keyboard waits.
        lock.lock()
        let snapshot = entries
        lock.unlock()
        return snapshot.map { "\(timeFormatter.string(from: $0.0)) \($0.1)" }
    }

    public static func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
    }
}
