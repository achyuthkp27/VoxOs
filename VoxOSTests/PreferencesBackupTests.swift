import Foundation
import Testing
import VoxOSCore

@testable import VoxOS

/// A backup should bring back a whole setup. These keep every setting on one of the backup's
/// lists, and check a backup survives the trip through its JSON file with each value's type.
@Suite
struct PreferencesBackupTests {

    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private static func source(_ path: String) -> String {
        (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }

    private static let backupSource = source("VoxOS/Services/PreferencesBackup.swift")

    /// Written as a whole list entry, so `notchMusic` is not found inside `notchMusicBarsEnabled`.
    private static func isListed(_ symbol: String) -> Bool {
        [",", "\n", "]"].contains { backupSource.contains(symbol + $0) }
    }

    @Test func theSourcesWereFound() {
        #expect(Self.backupSource.contains("struct PreferencesBackup"))
        #expect(Self.source("VoxOS/DefaultsKeys.swift").contains("enum DefaultsKeys"))
    }

    @Test func everyDefaultsKeyIsBackedUpOrLeftOutOnPurpose() throws {
        let keys = try Self.source("VoxOS/DefaultsKeys.swift")
            .matches(of: Regex(#"static let (\w+)\s*="#))
            .map { String($0.output[1].substring ?? "") }
        #expect(keys.count > 50)
        for key in keys {
            #expect(Self.isListed("DefaultsKeys.\(key)"), "DefaultsKeys.\(key) is in none of PreferencesBackup's lists")
        }
    }

    @Test func everySettingAViewStoresIsBackedUpOrLeftOutOnPurpose() throws {
        let files = ["VoxOS", "Packages"].flatMap { folder in
            FileManager.default.enumerator(
                at: Self.repo.appendingPathComponent(folder), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        }
        var symbols = Set<String>()
        for file in files {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            for match in text.matches(of: try Regex(#"@AppStorage\(([A-Za-z_][\w.]*)"#)) {
                symbols.insert(String(match.output[1].substring ?? ""))
            }
        }
        #expect(symbols.count > 30)
        // A typed setting says itself whether it is backed up; `NotchSettingsTests` checks each.
        for symbol in symbols where !symbol.hasPrefix("NotchSettings.") {
            #expect(
                Self.backupSource.contains(symbol), "@AppStorage(\(symbol)) is in none of PreferencesBackup's lists")
        }
    }

    @Test func noKeyIsOnTwoLists() {
        let backedUp = Set(PreferencesBackup.keys)
        let elsewhere = Set(PreferencesBackup.coveredElsewhere)
        let excluded = Set(PreferencesBackup.excluded)
        #expect(backedUp.isDisjoint(with: elsewhere))
        #expect(backedUp.isDisjoint(with: excluded))
        #expect(elsewhere.isDisjoint(with: excluded))
    }

    // MARK: - The round trip

    private func roundTrip(_ backup: PreferencesBackup) throws -> PreferencesBackup {
        try JSONDecoder().decode(PreferencesBackup.self, from: JSONEncoder().encode(backup))
    }

    private func freshDefaults() -> (UserDefaults, String) {
        let name = "PreferencesBackupTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func eachKindOfValueComesBackAsItWas() throws {
        let set: [String: Any] = [
            NotchSettings.homeEnabled.key: false,
            DefaultsKeys.shortEnhancementWordThreshold: Int(7),
            DefaultsKeys.enhancementTimeoutSeconds: Double(12.5),
            NotchSettings.material.key: "solidBlack",
            NotchSettings.pageOrder.key: ["shelf", "music"],
        ]
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        _ = try roundTrip(PreferencesBackup.current(from: set)).apply(to: defaults)

        #expect(defaults.object(forKey: NotchSettings.homeEnabled.key) as? Bool == false)
        #expect(defaults.object(forKey: DefaultsKeys.shortEnhancementWordThreshold) as? Int == 7)
        #expect(defaults.double(forKey: DefaultsKeys.enhancementTimeoutSeconds) == 12.5)
        #expect(defaults.string(forKey: NotchSettings.material.key) == "solidBlack")
        #expect(defaults.stringArray(forKey: NotchSettings.pageOrder.key) == ["shelf", "music"])
    }

    @Test func aSwitchStaysASwitchAndNotANumber() throws {
        let backup = try roundTrip(PreferencesBackup.current(from: [NotchSettings.lyricsEnabled.key: true]))
        #expect(backup.values[NotchSettings.lyricsEnabled.key] == .bool(true))
    }

    @Test func settingsLeftOutAreNotExported() {
        let backup = PreferencesBackup.current(from: [
            DefaultsKeys.agentLinearAPIToken: "token", DefaultsKeys.hasCompletedOnboardingV2: true,
            DefaultsKeys.claudeCodeEnabled: true, "SomethingElse": 1,
        ])
        #expect(backup.values.isEmpty)
    }

    @Test func masterSwitchesAreHandedBackNotWritten() throws {
        let backup = PreferencesBackup.current(from: [NotchSettings.masterEnabled.key: false])
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        let switches = backup.apply(to: defaults)

        #expect(switches == [NotchSettings.masterEnabled.key: false])
        // Read what was saved: the suite also sees the defaults VoxOS registers at launch.
        #expect(defaults.persistentDomain(forName: name)?[NotchSettings.masterEnabled.key] == nil)
    }

    @Test func aKeyThisVersionDoesNotKnowIsSkipped() throws {
        let fromNewerApp = PreferencesBackup(values: ["SomeFutureSetting": .bool(true)])
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        _ = fromNewerApp.apply(to: defaults)

        #expect(defaults.persistentDomain(forName: name)?["SomeFutureSetting"] == nil)
    }

    /// Volume presets are raw data: they were on the list, yet never in the file.
    @Test func rawDataIsBackedUp() throws {
        let presets = Data(#"[{"name":"Calls"}]"#.utf8)
        let backup = try roundTrip(.current(from: [NotchSettings.volumePresets.key: presets]))
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        _ = backup.apply(to: defaults)

        #expect(NotchSettings.volumePresets.value(in: defaults) == presets)
    }

    @Test func textThatIsNotDataIsNotRestoredAsData() throws {
        let backup = PreferencesBackup(values: [NotchSettings.volumePresets.key: .string("not base64!")])
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        _ = backup.apply(to: defaults)

        #expect(defaults.persistentDomain(forName: name)?[NotchSettings.volumePresets.key] == nil)
    }

    @Test func aBackupFromBeforePreferencesStillOpens() throws {
        let json = #"{"version":"1.0","generalSettings":{"isMenuBarOnly":true}}"#
        let backup = try JSONDecoder().decode(BackupFile.self, from: Data(json.utf8))
        #expect(backup.generalSettings?.isMenuBarOnly == true)
        #expect(backup.generalSettings?.preferences == nil)
    }
}

/// Every shortcut the user can record is carried by a backup.
@Suite
struct ShortcutBackupCoverageTests {

    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// The actions with a shortcut recorder somewhere in the app, by case name.
    private static func recordableActions() throws -> Set<String> {
        let appFolder = repo.appendingPathComponent("VoxOS")
        let files =
            FileManager.default.enumerator(at: appFolder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        var names = Set<String>()
        let pattern = try Regex(#"ShortcutRecorder\(\s*action:\s*\.(\w+)"#)
        for file in files {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            for match in text.matches(of: pattern) { names.insert(String(match.output[1].substring ?? "")) }
        }
        return names
    }

    /// The simple actions, by case name, so the scan's names can be checked.
    private let simpleActions: [String: ShortcutAction] = [
        "primaryRecording": .primaryRecording, "secondaryRecording": .secondaryRecording,
        "pasteLastTranscription": .pasteLastTranscription, "pasteLastEnhancement": .pasteLastEnhancement,
        "retryLastTranscription": .retryLastTranscription, "cancelRecorder": .cancelRecorder,
        "openHistoryWindow": .openHistoryWindow, "quickAddToDictionary": .quickAddToDictionary,
        "undoLastPaste": .undoLastPaste, "toggleMeetingNotes": .toggleMeetingNotes,
        "toggleLiveTranscript": .toggleLiveTranscript, "newNote": .newNote,
        "dictateToTodaysNote": .dictateToTodaysNote,
        "captureSystemAudio": .captureSystemAudio,
        "recallSystemAudio": .recallSystemAudio, "agentDoubleTap": .agentDoubleTap, "dictateAndSend": .dictateAndSend,
    ]

    @Test func everyRecordableShortcutIsBackedUp() throws {
        let recordable = try Self.recordableActions()
        #expect(recordable.count >= 10)
        for name in recordable where name != "mode" {
            let action = try #require(simpleActions[name], "\(name) has a recorder but no entry here")
            #expect(action.backupCoverage != .notRecordable, "\(name) has a recorder but is not backed up")
        }
    }

    @Test func theByNameListHoldsExactlyTheByNameActions() {
        let byName = simpleActions.values.filter { $0.backupCoverage == .byName }
        #expect(Set(byName) == Set(ShortcutAction.backedUpByName))
    }

    @Test func aBackupFromBeforeShortcutsByNameStillOpens() throws {
        let json = #"{"version":"1.0","generalSettings":{"isMenuBarOnly":true}}"#
        let backup = try JSONDecoder().decode(BackupFile.self, from: Data(json.utf8))
        #expect(backup.generalSettings?.shortcuts == nil)
    }
}
