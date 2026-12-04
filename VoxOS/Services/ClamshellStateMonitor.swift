import Foundation
import IOKit
import os

/// Whether the lid is closed, and a call when that changes.
///
/// The root power domain posts an interest message for every power event — sleep, wake, the
/// dark wakes of Power Nap — not only the lid. Reading its registry property on the main
/// queue for each one stalled the app for over a second at a time during dark wakes
/// (hang.log), so the messages are taken and the property read on a queue of their own; the
/// main actor hears only about a real change.
@MainActor
final class ClamshellStateMonitor {
    private let onChange: @MainActor (Bool) -> Void
    private let reader: Reader?

    private(set) var isClosed = false

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        let reader = Reader()
        self.reader = reader
        guard let reader else { return }
        isClosed = reader.readNow() ?? false
        reader.start { [weak self] closed in
            Task { @MainActor in self?.update(closed) }
        }
    }

    private func update(_ closed: Bool) {
        guard closed != isClosed else { return }
        isClosed = closed
        onChange(closed)
    }

    /// Owns the IOKit objects and the queue their messages arrive on.
    private final class Reader: @unchecked Sendable {
        private let logger = Logger(subsystem: "com.achyuthkp.voxos", category: "ClamshellStateMonitor")
        private let queue = DispatchQueue(label: "com.achyuthkp.voxos.clamshell", qos: .utility)
        private let rootDomain: io_registry_entry_t
        private var notificationPort: IONotificationPortRef?
        private var notifier: io_object_t = 0
        /// Last value read; touched only on `queue` once started.
        private var lastSeen: Bool?
        private var onValue: (@Sendable (Bool) -> Void)?

        init?() {
            rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            guard rootDomain != 0 else {
                Logger(subsystem: "com.achyuthkp.voxos", category: "ClamshellStateMonitor")
                    .warning("Unable to access IOPMrootDomain")
                return nil
            }
        }

        func readNow() -> Bool? {
            let value =
                IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Bool
            return value
        }

        func start(onValue: @escaping @Sendable (Bool) -> Void) {
            queue.sync {
                self.onValue = onValue
                self.lastSeen = readNow()
            }
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
                logger.warning("Unable to create clamshell notification port")
                return
            }
            notificationPort = port
            IONotificationPortSetDispatchQueue(port, queue)

            let status = IOServiceAddInterestNotification(
                port,
                rootDomain,
                kIOGeneralInterest,
                { userData, _, _, _ in
                    guard let userData else { return }
                    Unmanaged<Reader>.fromOpaque(userData).takeUnretainedValue().refresh()
                },
                Unmanaged.passUnretained(self).toOpaque(),
                &notifier
            )
            if status != kIOReturnSuccess {
                logger.error("Failed to monitor clamshell state: \(status, privacy: .public)")
            }
        }

        /// Runs on `queue`.
        private func refresh() {
            guard let value = readNow(), value != lastSeen else { return }
            lastSeen = value
            onValue?(value)
        }

        deinit {
            if notifier != 0 { IOObjectRelease(notifier) }
            if let notificationPort { IONotificationPortDestroy(notificationPort) }
            IOObjectRelease(rootDomain)
        }
    }
}
