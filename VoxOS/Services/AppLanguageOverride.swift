import Foundation

/// VoxOS is English only. Earlier versions could set a language for VoxOS alone (`AppleLanguages`
/// in its own defaults); that is removed on launch so nothing is left forcing another language.
enum AppLanguageOverride {
    private static let preferenceKey = "AppLanguagePreference"
    private static let appleLanguagesKey = "AppleLanguages"
    private static let managedKey = "AppLanguagePreferenceManagedAppleLanguages"

    static func removeIfSet(in defaults: UserDefaults = .standard) {
        if defaults.bool(forKey: managedKey) { defaults.removeObject(forKey: appleLanguagesKey) }
        defaults.removeObject(forKey: managedKey)
        defaults.removeObject(forKey: preferenceKey)
    }
}
