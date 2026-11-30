import Foundation
import VoxOSCore

enum CleanupSettingsKeys {
    static let isTranscriptionCleanupEnabled = "IsTranscriptionCleanupEnabled"
    static let transcriptionRetentionMinutes = "TranscriptionRetentionMinutes"
    static let isAudioCleanupEnabled = "IsAudioCleanupEnabled"
    static let audioRetentionPeriod = "AudioRetentionPeriod"
    static let lastAutomaticAudioCleanupDate = "AudioCleanupLastAutomaticCleanupDate"
}

enum RecorderDisplaySettingsKeys {
    static let showLiveTranscript = "ShowLiveTranscript"
}

enum AppDefaults {
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: NotchSettings.all.registeredDefaults)
        UserDefaults.standard.register(defaults: [
            // Onboarding & General
            // The test host has fresh defaults; without this it opens onboarding, which asks for permissions.
            DefaultsKeys.hasCompletedOnboardingV2: ProcessIdentity.isTestHost,
            DefaultsKeys.hasPreparedOnboardingV2: false,

            // Clipboard
            DefaultsKeys.restoreClipboardAfterPaste: true,
            DefaultsKeys.clipboardRestoreDelay: 2.0,
            DefaultsKeys.useAppleScriptPaste: false,

            // Audio & Media
            DefaultsKeys.isSystemMuteEnabled: true,
            DefaultsKeys.audioResumptionDelay: 0.0,
            DefaultsKeys.isPauseMediaEnabled: false,
            // Empty means no choice recorded yet; Settings then falls back to the last custom device.
            AudioDeviceManager.singleMicrophoneSourceKey: "",
            CustomSoundManager.SoundType.start.builtInSoundKey: CustomSoundManager.SoundType.start.defaultBuiltInSound
                .rawValue,
            CustomSoundManager.SoundType.stop.builtInSoundKey: CustomSoundManager.SoundType.stop.defaultBuiltInSound
                .rawValue,

            // Recording & Transcription
            DefaultsKeys.isTextFormattingEnabled: true,
            DefaultsKeys.isVADEnabled: true,
            DefaultsKeys.selectedLanguage: "en",
            DefaultsKeys.appendTrailingSpace: true,
            DefaultsKeys.recorderType: "notch",
            // On by default so the feature is not silently removed; the cost of leaving it on
            // is a global mouse-move monitor, which is why it can be switched off.
            DefaultsKeys.edgeHistoryEnabled: true,
            // Off until asked for: turning it on edits Claude Code's own settings file.
            DefaultsKeys.claudeCodeEnabled: false,
            DefaultsKeys.claudeCodeApprovalsEnabled: true,
            // Off: the notch is for what needs the user (a request or a question), not for
            // narrating that a session is busy.
            DefaultsKeys.claudeCodeStatusEnabled: false,
            DefaultsKeys.claudeCodeOfferAnswered: false,
            // On: the terminal in front is already asking; the band says a request waits.
            DefaultsKeys.claudeCodeQuietInTerminal: true,
            // Off: the notch is for what needs the user; a finished turn is opt-in.
            DefaultsKeys.claudeCodeRepliesEnabled: false,
            DefaultsKeys.claudeCodeSpeaksReplies: false,
            // Off: it edits another tool's settings.
            DefaultsKeys.claudeCodeUsageEnabled: false,
            DefaultsKeys.claudeCodeCIEnabled: true,
            DefaultsKeys.voiceAssistantEnabled: true,
            DefaultsKeys.meetingNotesIncludeMicrophone: true,
            DefaultsKeys.meetingNotesLiveTranscript: true,
            DefaultsKeys.meetingActionsToReminders: false,
            RecorderDisplaySettingsKeys.showLiveTranscript: true,

            // Focus Blur: off until asked for.
            DefaultsKeys.focusBlurEnabled: false,
            DefaultsKeys.focusBlurStrength: 0.85,
            DefaultsKeys.focusBlurTint: FocusBlur.Tint.system.rawValue,
            DefaultsKeys.focusBlurDim: 0.15,
            DefaultsKeys.focusBlurGrain: false,
            DefaultsKeys.focusBlurAppWide: false,
            DefaultsKeys.focusBlurOtherDisplays: FocusBlur.OtherDisplays.blur.rawValue,
            // Off: watching the pointer is a wake-up on every move.
            DefaultsKeys.focusBlurShake: false,

            // Voice Prompter
            DefaultsKeys.prompterFontSize: 20.0,
            DefaultsKeys.prompterLines: 4,
            DefaultsKeys.prompterWidth: 380.0,
            DefaultsKeys.prompterOpacity: 1.0,
            DefaultsKeys.prompterTextColor: "",
            DefaultsKeys.prompterFollow: "words",
            DefaultsKeys.prompterPace: 140.0,
            DefaultsKeys.prompterPaceWhileSpeaking: true,
            DefaultsKeys.prompterMicSensitivity: 0.5,
            // On: a script read on a call is for the reader only.
            DefaultsKeys.prompterHiddenFromCapture: true,

            // Cleanup
            CleanupSettingsKeys.isTranscriptionCleanupEnabled: false,
            CleanupSettingsKeys.transcriptionRetentionMinutes: 1440,
            CleanupSettingsKeys.isAudioCleanupEnabled: false,
            CleanupSettingsKeys.audioRetentionPeriod: 7,

            // UI & Behavior
            // Menu bar only by default: VoxOS is driven by fn / ⌃⌃ and lives in the background.
            DefaultsKeys.isMenuBarOnly: true,
            // One-shot: LaunchAtLoginManager registers the login item on a machine's first run.
            LaunchAtLoginManager.didApplyDefaultKey: false,
            AppAppearancePreference.userDefaultsKey: AppAppearancePreference.system.rawValue,
            // Shortcuts
            DefaultsKeys.isMiddleClickToggleEnabled: false,
            DefaultsKeys.middleClickActivationDelay: 200,

            // Enhancement
            DefaultsKeys.skipShortEnhancement: true,
            DefaultsKeys.shortEnhancementWordThreshold: 3,
            DefaultsKeys.enhancementTimeoutSeconds: 7,
            DefaultsKeys.enhancementRetryOnTimeout: true,
            DefaultsKeys.aiFallbackProviders: [String](),
            DefaultsKeys.agentAutoCloseAfterOpen: true,

            // Model
            DefaultsKeys.prewarmModelOnWake: true,

        ])

        PasteMethod.migrateLegacyUserDefaultIfNeeded()
    }
}
