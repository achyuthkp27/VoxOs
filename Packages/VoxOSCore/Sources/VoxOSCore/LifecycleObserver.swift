import AppKit
import Combine
import Foundation

@MainActor
public final class LifecycleObserver {
    public static let shared = LifecycleObserver()

    public enum Event: Hashable, Sendable {
        case audioDeviceChanged
        case systemWillSleep
        case systemDidWake
        case displaysDidWake
        case applicationDidBecomeActive
        case screenConfigurationChanged
    }

    private let events = PassthroughSubject<Event, Never>()
    /// Written on the main actor; deinit reads them once nothing else holds self.
    nonisolated(unsafe) private var defaultCenterObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []

    private init() {
        observeDefaultCenter(
            Notification.Name("AudioDeviceChanged"),
            as: .audioDeviceChanged
        )
        observeDefaultCenter(
            NSApplication.didBecomeActiveNotification,
            as: .applicationDidBecomeActive
        )
        observeDefaultCenter(
            NSApplication.didChangeScreenParametersNotification,
            as: .screenConfigurationChanged
        )

        observeWorkspace(
            NSWorkspace.willSleepNotification,
            as: .systemWillSleep
        )
        observeWorkspace(
            NSWorkspace.didWakeNotification,
            as: .systemDidWake
        )
        observeWorkspace(
            NSWorkspace.screensDidWakeNotification,
            as: .displaysDidWake
        )
    }

    public func publisher(for event: Event) -> AnyPublisher<Event, Never> {
        publisher(for: [event])
    }

    public func publisher(for selectedEvents: Set<Event>) -> AnyPublisher<Event, Never> {
        events
            .filter { selectedEvents.contains($0) }
            .eraseToAnyPublisher()
    }

    private func observeDefaultCenter(_ name: Notification.Name, as event: Event) {
        let observer = NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.events.send(event)
            }
        }
        defaultCenterObservers.append(observer)
    }

    private func observeWorkspace(_ name: Notification.Name, as event: Event) {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.events.send(event)
            }
        }
        workspaceObservers.append(observer)
    }

    deinit {
        for observer in defaultCenterObservers {
            NotificationCenter.default.removeObserver(observer)
        }

        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceNotifications.removeObserver(observer)
        }
    }
}
