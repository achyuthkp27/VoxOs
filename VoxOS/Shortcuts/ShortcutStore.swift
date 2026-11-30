import Foundation

enum ShortcutStore {
    static let shortcutDidChange = Notification.Name("ShortcutStoreShortcutDidChange")

    static func rawShortcut(for action: ShortcutAction) -> Shortcut? {
        shortcutData(for: action)
            .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
    }

    static func shortcut(for action: ShortcutAction) -> Shortcut? {
        guard action.isStored else {
            return nil
        }

        guard !isShortcutCleared(for: action), !isSuspended(action) else {
            return nil
        }

        // The dashboard's voice assistant switch: off, the shortcuts that start dictation or the
        // Agent read as unset, so no monitor listens for them.
        guard !action.isVoice || MasterSwitches.voiceEnabled else {
            return nil
        }

        return rawShortcut(for: action)
    }

    /// Actions whose shortcut is hidden from readers without touching storage. The recorder
    /// suspends the action it is re-recording so the old shortcut cannot fire mid-recording;
    /// the monitors see "no shortcut" and drop it until `resume`. Nothing is written to
    /// defaults, so a crash mid-recording leaves the old shortcut intact instead of persisting
    /// "cleared" — which also blocked the fn default from ever being re-seeded.
    // Guarded by `suspendedLock`: the shortcut monitors read it as well as the recorder.
    nonisolated(unsafe) private static var suspendedActions = Set<ShortcutAction>()
    private static let suspendedLock = NSLock()

    private static func isSuspended(_ action: ShortcutAction) -> Bool {
        suspendedLock.withLock { suspendedActions.contains(action) }
    }

    static func suspend(_ action: ShortcutAction) {
        guard suspendedLock.withLock({ suspendedActions.insert(action).inserted }) else { return }
        NotificationCenter.default.post(name: shortcutDidChange, object: action)
    }

    static func resume(_ action: ShortcutAction) {
        guard suspendedLock.withLock({ suspendedActions.remove(action) != nil }) else { return }
        NotificationCenter.default.post(name: shortcutDidChange, object: action)
    }

    @MainActor
    static func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        guard action.isStored else {
            return
        }

        if let shortcut, ShortcutValidator.validationError(for: shortcut, action: action) != nil {
            return
        }

        if let shortcut,
            let data = try? JSONEncoder().encode(shortcut)
        {
            UserDefaults.standard.set(data, forKey: action.userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        } else {
            UserDefaults.standard.removeObject(forKey: action.userDefaultsKey)
            UserDefaults.standard.set(true, forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        }

        NotificationCenter.default.post(
            name: shortcutDidChange,
            object: action
        )
    }

    @MainActor
    static func seedShortcut(
        _ shortcut: Shortcut,
        for action: ShortcutAction,
        replacingCleared: Bool = false
    ) {
        guard action.isStored,
            rawShortcut(for: action) == nil,
            replacingCleared || !isShortcutCleared(for: action)
        else {
            return
        }

        setShortcut(shortcut, for: action)
    }

    static func removeShortcutStorage(for action: ShortcutAction) {
        guard action.isStored else {
            return
        }

        UserDefaults.standard.removeObject(forKey: action.userDefaultsKey)
        UserDefaults.standard.removeObject(forKey: clearedUserDefaultsKey(for: action))
        ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
        ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        NotificationCenter.default.post(
            name: shortcutDidChange,
            object: action
        )
    }

    static func shortcuts(for actions: [ShortcutAction]) -> [ShortcutAction: Shortcut] {
        actions.reduce(into: [:]) { result, action in
            if let shortcut = shortcut(for: action) {
                result[action] = shortcut
            }
        }
    }

    private static func shortcutData(for action: ShortcutAction) -> Data? {
        UserDefaults.standard.data(forKey: action.userDefaultsKey)
    }

    static func isShortcutCleared(for action: ShortcutAction) -> Bool {
        UserDefaults.standard.bool(forKey: clearedUserDefaultsKey(for: action))
    }

    private static func clearedUserDefaultsKey(for action: ShortcutAction) -> String {
        "\(action.userDefaultsKey)_cleared"
    }
}
