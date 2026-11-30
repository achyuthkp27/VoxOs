import CoreFoundation
import Foundation
import VoxOSCore

/// The settings a backup carries by key: every preference not already held by a named field of
/// `GeneralBackup`.
///
/// Named fields meant each new setting needed code in three places, so new settings were left out
/// and a restore brought back only part of a setup. A typed `Setting` says itself whether it is
/// backed up; any other is one line below, and `PreferencesBackupTests` fails when a key in
/// `DefaultsKeys`, or one a view stores with `@AppStorage`, is on none of the lists.
struct PreferencesBackup: Codable, Equatable {
    let values: [String: PreferenceValue]

    /// Settings that say for themselves whether a backup carries them.
    private static let settings: [any AnySetting] = NotchSettings.all

    private static func keys(_ backup: SettingBackup) -> [String] {
        settings.filter { $0.backup == backup }.map(\.key)
    }

    /// Kept as raw data, which a backup's JSON has no form for: carried as base64 text, so the
    /// backup still opens in a VoxOS that does not know that.
    private static let dataKeys = Set(settings.filter(\.isStoredAsData).map(\.key))

    /// Backed up by key.
    static let keys = listedKeys + keys(.included)
    /// Backed up by a named field of `GeneralBackup`, or by another backup category.
    static let coveredElsewhere = listedElsewhere + keys(.elsewhere)
    /// Never backed up: true only of this Mac or this install, secret, or a one-time note.
    static let excluded = listedExcluded + keys(.never)

    private static let listedKeys: [String] = [
        // Pasting
        DefaultsKeys.appendTrailingSpace, DefaultsKeys.pasteMethod, PasteMethod.userDefaultsKey,
        DefaultsKeys.useAppleScriptPaste, WritingDestination.isEnabledKey,
        // Sound and recording
        DefaultsKeys.audioPlaybackRate, DefaultsKeys.isSoundFeedbackEnabled, DefaultsKeys.selectedLanguage,
        DefaultsKeys.identifySpeakers, DefaultsKeys.isVADEnabled, DefaultsKeys.edgeHistoryEnabled,
        DefaultsKeys.prewarmModelOnWake, DefaultsKeys.transcriptionPrompt,
        RecorderDisplaySettingsKeys.showLiveTranscript,
        DictationSend.stopWhenQuietKey, DictationSend.pressReturnKey,
        SystemAudioCaptureController.DefaultsKey.bufferEnabled, SystemAudioCaptureController.DefaultsKey.bufferSeconds,
        SystemAudioCaptureController.DefaultsKey.pasteAtCursor, SystemAudioCaptureController.DefaultsKey.saveToHistory,
        // A master switch; applied through `MasterSwitches` so the shortcuts follow
        DefaultsKeys.voiceAssistantEnabled,
        // Meeting notes
        DefaultsKeys.meetingNotesEnabled, DefaultsKeys.meetingNotesIncludeMicrophone,
        DefaultsKeys.meetingNotesLiveTranscript, DefaultsKeys.meetingActionsToReminders,
        // Focus Blur
        DefaultsKeys.focusBlurEnabled, DefaultsKeys.focusBlurStrength, DefaultsKeys.focusBlurTint,
        DefaultsKeys.focusBlurDim, DefaultsKeys.focusBlurGrain, DefaultsKeys.focusBlurAppWide,
        DefaultsKeys.focusBlurOtherDisplays, DefaultsKeys.focusBlurShake, DefaultsKeys.focusBlurIgnoredApps,
        // Voice Prompter (the script itself is a file, not a setting)
        DefaultsKeys.prompterFontSize, DefaultsKeys.prompterLines, DefaultsKeys.prompterWidth,
        DefaultsKeys.prompterOpacity, DefaultsKeys.prompterHiddenFromCapture, DefaultsKeys.prompterTextColor,
        DefaultsKeys.prompterFollow, DefaultsKeys.prompterPace, DefaultsKeys.prompterPaceWhileSpeaking,
        DefaultsKeys.prompterMicSensitivity,
        // Claude Code: how its cards behave, not whether its hooks are installed on this Mac
        DefaultsKeys.claudeCodeApprovalsEnabled, DefaultsKeys.claudeCodeStatusEnabled,
        DefaultsKeys.claudeCodeQuietInTerminal, DefaultsKeys.claudeCodeRepliesEnabled,
        DefaultsKeys.claudeCodeSpeaksReplies, DefaultsKeys.claudeCodeCIEnabled,
        // AI models and cleanup
        DefaultsKeys.selectedAIProvider, DefaultsKeys.customProviderModel, DefaultsKeys.customProviderBaseURL,
        DefaultsKeys.ollamaBaseURL, DefaultsKeys.ollamaSelectedModel, DefaultsKeys.aiMainProvider,
        DefaultsKeys.aiMainModel, DefaultsKeys.aiAgentProvider, DefaultsKeys.aiAgentModel,
        DefaultsKeys.aiFallbackProvider, DefaultsKeys.aiFallbackModel, DefaultsKeys.skipShortEnhancement,
        DefaultsKeys.shortEnhancementWordThreshold, DefaultsKeys.enhancementTimeoutSeconds,
        DefaultsKeys.enhancementRetryOnTimeout, DefaultsKeys.useSelectedTextContext, DefaultsKeys.useClipboardContext,
        DefaultsKeys.useScreenCaptureContext,
        // Agent
        AgentControlMode.userDefaultsKey, AgentAutoSend.enabledKey, AgentAutoSend.pauseKey, AgentAutoClose.enabledKey,
        DefaultsKeys.agentAutoCloseAfterOpen, AgentShell.allowRiskyKey, DefaultsKeys.agentLearningLanguage,
        // Dictionary and the rest
        DefaultsKeys.vocabularySortMode, DefaultsKeys.wordReplacementSortMode,
        DefaultsKeys.dismissedCorrectionSuggestions, DefaultsKeys.dismissedReviewSuggestions,
        DefaultsKeys.voiceSnippets, DefaultsKeys.snippetsSortDescending, DefaultsKeys.dashboardDisplayName,
    ]

    private static let listedElsewhere: [String] = [
        DefaultsKeys.isMenuBarOnly, DefaultsKeys.restoreClipboardAfterPaste, DefaultsKeys.clipboardRestoreDelay,
        DefaultsKeys.isSystemMuteEnabled, DefaultsKeys.isPauseMediaEnabled, DefaultsKeys.audioResumptionDelay,
        DefaultsKeys.isTextFormattingEnabled, DefaultsKeys.recorderType, DefaultsKeys.isExperimentalFeaturesEnabled,
        DefaultsKeys.primaryRecordingShortcut, DefaultsKeys.primaryRecordingShortcutMode,
        DefaultsKeys.secondaryRecordingShortcut, DefaultsKeys.secondaryRecordingShortcutMode,
        DefaultsKeys.isMiddleClickToggleEnabled, DefaultsKeys.middleClickActivationDelay,
        DefaultsKeys.appSwitcherEnabled, DefaultsKeys.appSwitcherLetters, DefaultsKeys.windowSwitcherEnabled,
        DefaultsKeys.appSwitcherTrigger, DefaultsKeys.appSwitcherIgnoredApps, DefaultsKeys.appSwitcherSameLetterHides,
        DefaultsKeys.appSwitcherShowsLetters, AppAppearancePreference.userDefaultsKey,
        CleanupSettingsKeys.isTranscriptionCleanupEnabled,
        CleanupSettingsKeys.transcriptionRetentionMinutes, CleanupSettingsKeys.isAudioCleanupEnabled,
        CleanupSettingsKeys.audioRetentionPeriod, DefaultsKeys.customPrompts,
    ]

    private static let listedExcluded: [String] = [
        // Steps already taken on this install
        DefaultsKeys.hasCompletedOnboardingV2, DefaultsKeys.hasPreparedOnboardingV2, DefaultsKeys.modeTipDismissed,
        DefaultsKeys.claudeCodeOfferAnswered, DefaultsKeys.aiFallbackMigrated,
        // Hooks and files installed on this Mac; restoring the switch without them would lie
        DefaultsKeys.claudeCodeEnabled, DefaultsKeys.claudeCodeUsageEnabled, DefaultsKeys.claudeCodeOriginalStatusLine,
        // This Mac's devices, downloaded models and macOS's own settings
        DefaultsKeys.lastUsedMicrophoneDeviceID, AudioDeviceManager.singleMicrophoneSourceKey,
        DefaultsKeys.currentTranscriptionModel, DefaultsKeys.currentModel, DefaultsKeys.appleFnUsageType,
        // Caches, superseded keys and where a view was left
        DefaultsKeys.openRouterModels, DefaultsKeys.aiFallbackProviders, DefaultsKeys.selectedPromptId,
        AppSidebar.collapsedKey, DefaultsKeys.meetingNotesPending,
        // Secrets
        DefaultsKeys.agentLinearAPIToken,
    ]

    /// Applied through `MasterSwitches` rather than written, so what they switch follows.
    static let masterSwitchKeys: Set<String> = [
        DefaultsKeys.voiceAssistantEnabled, NotchSettings.masterEnabled.key,
    ]

    /// What the user has set: values VoxOS only registers as defaults are left out, so a later
    /// change to a default still reaches a restored Mac.
    static func current(from setValues: [String: Any]) -> PreferencesBackup {
        var values: [String: PreferenceValue] = [:]
        for key in Set(keys) {
            guard let value = setValues[key] else { continue }
            if dataKeys.contains(key) {
                values[key] = (value as? Data).map { .string($0.base64EncodedString()) }
            } else {
                values[key] = PreferenceValue(value)
            }
        }
        return PreferencesBackup(values: values)
    }

    /// What is set in the app's own defaults now.
    static func current(_ defaults: UserDefaults = .standard) -> PreferencesBackup {
        let domain = Bundle.main.bundleIdentifier.flatMap(defaults.persistentDomain(forName:)) ?? [:]
        return current(from: domain)
    }

    /// Writes the backed-up values, except master switches, which are returned to be applied.
    /// Keys a newer VoxOS backed up but this one does not know are skipped.
    func apply(to defaults: UserDefaults = .standard) -> [String: Bool] {
        var switches: [String: Bool] = [:]
        let known = Set(Self.keys)
        for (key, value) in values where known.contains(key) {
            if Self.masterSwitchKeys.contains(key) {
                if case .bool(let isOn) = value { switches[key] = isOn }
            } else if Self.dataKeys.contains(key) {
                guard case .string(let text) = value, let data = Data(base64Encoded: text) else { continue }
                defaults.set(data, forKey: key)
            } else {
                defaults.set(value.propertyListValue, forKey: key)
            }
        }
        return switches
    }
}

/// One stored setting, in a form JSON can hold without losing whether it was a switch or a number.
enum PreferenceValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case strings([String])
    case stringMap([String: String])

    init?(_ value: Any) {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        case let string as String: self = .string(string)
        case let strings as [String]: self = .strings(strings)
        case let map as [String: String]: self = .stringMap(map)
        default: return nil
        }
    }

    var propertyListValue: Any {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .strings(let value): return value
        case .stringMap(let value): return value
        }
    }
}
