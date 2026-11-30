import Foundation
import Testing
import VoxOSCore

@testable import VoxOS

/// A setting reads back its own type and default, whatever is or is not saved.
@Suite
struct SettingTests {
    private enum Size: String, SettingValue {
        case small
        case large
    }

    private final class Box {
        let name = "SettingTests.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }
        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private let box = Box()
    private var defaults: UserDefaults { box.defaults }

    @Test func nothingSavedReadsAsTheDefault() {
        #expect(Setting("SettingTests.on", default: true).value(in: defaults))
        #expect(Setting("SettingTests.count", default: 3).value(in: defaults) == 3)
        #expect(Setting("SettingTests.size", default: Size.large).value(in: defaults) == .large)
        #expect(Setting("SettingTests.name", default: String?.none).value(in: defaults) == nil)
    }

    @Test func eachTypeComesBackAsItWasSaved() {
        func check<Value: SettingValue & Equatable>(_ value: Value, default defaultValue: Value) {
            let setting = Setting("SettingTests.value", default: defaultValue)
            setting.set(value, in: defaults)
            #expect(setting.value(in: defaults) == value)
            setting.reset(in: defaults)
            #expect(setting.value(in: defaults) == defaultValue)
        }
        check(false, default: true)
        check(0, default: 5)
        check(0.5, default: 1)
        check("", default: "words")
        check(Data([1, 2]), default: Data())
        check(["a", "b"], default: [])
        check(["a": "b"], default: [:])
        check(Size.small, default: .large)
        check("saved", default: String?.none)
    }

    @Test func savingNilRemovesWhatWasSaved() {
        let setting = Setting("SettingTests.name", default: String?.none)
        setting.set("saved", in: defaults)
        setting.set(nil, in: defaults)
        #expect(defaults.object(forKey: setting.key) == nil)
    }

    @Test func whatCannotBeReadIsTheDefault() {
        defaults.set("huge", forKey: "SettingTests.size")
        #expect(Setting("SettingTests.size", default: Size.small).value(in: defaults) == .small)
        defaults.set("text", forKey: "SettingTests.list")
        #expect(Setting("SettingTests.list", default: ["kept"]).value(in: defaults) == ["kept"])
    }

    /// `-SettingTests.on NO` on the command line arrives as text.
    @Test func aLaunchArgumentCounts() {
        defaults.set("NO", forKey: "SettingTests.on")
        defaults.set("12", forKey: "SettingTests.count")
        #expect(!Setting("SettingTests.on", default: true).value(in: defaults))
        #expect(Setting("SettingTests.count", default: 3).value(in: defaults) == 12)
    }

    @Test func registeredDefaultsLeaveOutWhatIsNothing() {
        let settings: [any AnySetting] = [
            Setting("a", default: true), Setting("b", default: Size.small), Setting("c", default: String?.none),
        ]
        let registered = settings.registeredDefaults
        #expect(registered["a"] as? Bool == true)
        #expect(registered["b"] as? String == "small")
        #expect(registered["c"] == nil)
    }
}

/// `NotchSettings.all` drives registering the defaults and what a backup carries, so a setting
/// missing from it would quietly be left out of both.
@Suite
struct NotchSettingsTests {

    private static func source() throws -> String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = ["VoxOS", "Packages"].flatMap { folder in
            FileManager.default.enumerator(at: repo.appendingPathComponent(folder), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.lastPathComponent == "NotchSettings.swift" } ?? []
        }
        return try String(contentsOf: #require(files.first), encoding: .utf8)
    }

    @Test func everySettingIsInAll() throws {
        let declared = try Self.source().matches(of: Regex(#"static let \w+ = Setting\("#)).count
        #expect(declared > 30)
        #expect(NotchSettings.all.count == declared)
        #expect(Set(NotchSettings.all.map(\.key)).count == declared, "two settings share a key")
    }

    /// A backup can hold every kind of value the settings it carries are kept as.
    @Test func everyBackedUpSettingCanBeHeldByABackup() {
        for setting in NotchSettings.all where setting.backup == .included && !setting.isStoredAsData {
            let value = setting.storedDefault.flatMap(PreferenceValue.init)
            #expect(value != nil, "\(setting.key) is backed up, but as a kind of value a backup cannot hold")
        }
        #expect(PreferencesBackup.keys.contains(NotchSettings.volumePresets.key))
        #expect(PreferencesBackup.excluded.contains(NotchSettings.pinnedNote.key))
    }
}
