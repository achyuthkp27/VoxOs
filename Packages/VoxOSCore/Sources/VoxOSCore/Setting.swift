import Foundation
import SwiftUI

/// A value kept in UserDefaults: its key, its type, what it is while nothing is saved, and whether
/// a backup carries it, all in one place.
///
/// `UserDefaults.bool(forKey:)` and the rest need the default registered somewhere else, and read
/// back false or 0 where it is not. A setting always reads back its own.
public struct Setting<Value: SettingValue>: AnySetting {
    public let key: String
    public let defaultValue: Value
    public let backup: SettingBackup

    public init(_ key: String, default defaultValue: Value, backup: SettingBackup = .included) {
        self.key = key
        self.defaultValue = defaultValue
        self.backup = backup
    }

    /// In the app's own defaults.
    public var value: Value {
        get { value(in: .standard) }
        nonmutating set { set(newValue) }
    }

    /// What is saved; the default where nothing is, or something that is not a `Value`.
    public func value(in defaults: UserDefaults) -> Value { Value.read(key, from: defaults) ?? defaultValue }

    /// Saves a value; nil, for an optional one, removes what was saved.
    public func set(_ value: Value, in defaults: UserDefaults = .standard) {
        if let stored = value.storedValue {
            defaults.set(stored, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Back to the default.
    public func reset(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }

    public var isStoredAsData: Bool { Value.isStoredAsData }
    public var storedDefault: Any? { defaultValue.storedValue }
}

/// Whether a backup carries a setting.
public enum SettingBackup: Sendable {
    /// Saved in a backup, and restored from it.
    case included
    /// Held by a named field of the backup, or by another of its categories.
    case elsewhere
    /// True only of this Mac or this install, secret, or just where a view was left.
    case never
}

/// A setting of any type, for what goes through all of them: registering defaults, and backups.
public protocol AnySetting: Sendable {
    var key: String { get }
    var backup: SettingBackup { get }
    /// Kept as raw data, which a backup holds as text.
    var isStoredAsData: Bool { get }
    /// The default as UserDefaults would keep it; nil where it is nothing.
    var storedDefault: Any? { get }
}

extension Sequence where Element == any AnySetting {
    /// For `UserDefaults.register(defaults:)`, so a read by key alone agrees with the setting.
    public var registeredDefaults: [String: Any] {
        reduce(into: [:]) { defaults, setting in defaults[setting.key] = setting.storedDefault }
    }
}

// MARK: - Values

/// A type a setting can hold. Each is read with UserDefaults' own method for it, so a value given
/// as a launch argument, which is always text, still counts.
public protocol SettingValue: Sendable {
    /// nil where nothing is saved, or something that is not this type.
    static func read(_ key: String, from defaults: UserDefaults) -> Self?
    /// As UserDefaults keeps it; nil for nothing.
    var storedValue: Any? { get }
    static var isStoredAsData: Bool { get }
}

extension SettingValue {
    public var storedValue: Any? { self }
    public static var isStoredAsData: Bool { false }
}

extension Bool: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
    }
}

extension Int: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Int? {
        defaults.object(forKey: key) == nil ? nil : defaults.integer(forKey: key)
    }
}

extension Double: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Double? {
        defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key)
    }
}

extension String: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> String? { defaults.string(forKey: key) }
}

extension Data: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Data? { defaults.data(forKey: key) }
    public static var isStoredAsData: Bool { true }
}

extension [String]: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> [String]? {
        defaults.stringArray(forKey: key)
    }
}

extension [String: String]: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> [String: String]? {
        defaults.dictionary(forKey: key) as? [String: String]
    }
}

/// Nothing saved is nil, and saving nil removes what was saved.
extension Optional: SettingValue where Wrapped: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Wrapped?? {
        Wrapped.read(key, from: defaults).map(Optional.some)
    }
    public var storedValue: Any? { flatMap(\.storedValue) }
    public static var isStoredAsData: Bool { Wrapped.isStoredAsData }
}

/// An enum is kept as its raw value; one this version does not know reads as the default. It only
/// has to say it is a `SettingValue`.
extension SettingValue where Self: RawRepresentable, RawValue: SettingValue {
    public static func read(_ key: String, from defaults: UserDefaults) -> Self? {
        RawValue.read(key, from: defaults).flatMap(Self.init(rawValue:))
    }
    public var storedValue: Any? { rawValue.storedValue }
    public static var isStoredAsData: Bool { RawValue.isStoredAsData }
}

// MARK: - Views

/// `@AppStorage(NotchSettings.material) private var material`: the setting's key, type and default.
extension AppStorage {
    public init(_ setting: Setting<Value>, store: UserDefaults? = nil) where Value == Bool {
        self.init(wrappedValue: setting.defaultValue, setting.key, store: store)
    }

    public init(_ setting: Setting<Value>, store: UserDefaults? = nil) where Value == Int {
        self.init(wrappedValue: setting.defaultValue, setting.key, store: store)
    }

    public init(_ setting: Setting<Value>, store: UserDefaults? = nil) where Value == Double {
        self.init(wrappedValue: setting.defaultValue, setting.key, store: store)
    }

    public init(_ setting: Setting<Value>, store: UserDefaults? = nil) where Value == String {
        self.init(wrappedValue: setting.defaultValue, setting.key, store: store)
    }

    public init(_ setting: Setting<Value>, store: UserDefaults? = nil)
    where Value: RawRepresentable, Value.RawValue == String {
        self.init(wrappedValue: setting.defaultValue, setting.key, store: store)
    }
}
