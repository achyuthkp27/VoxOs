import Foundation

/// UserDefaults keys used across the app, so a mistyped key is a compile error instead of a
/// setting that silently reads back its zero value.
///
/// Defaults for these are registered in `AppDefaults.swift`; a key registered there with a
/// different value than the code assumes wins, so the two files are meant to be read together.
/// Domain-specific keys keep their own enums (`CleanupSettingsKeys`,
/// `RecorderDisplaySettingsKeys`, `UserDefaults.Keys`, `OnboardingStorageKeys`). The notch's are
/// typed, with their defaults, in `NotchSettings`.
enum DefaultsKeys {
    // MARK: General
    static let hasCompletedOnboardingV2 = "hasCompletedOnboardingV2"
    static let dashboardDisplayName = "dashboardDisplayName"
    static let isExperimentalFeaturesEnabled = "isExperimentalFeaturesEnabled"
    static let modeTipDismissed = "ModeTipDismissed"
    static let hasPreparedOnboardingV2 = "hasPreparedOnboardingV2"
    static let isMenuBarOnly = "IsMenuBarOnly"

    // MARK: Clipboard & paste
    static let restoreClipboardAfterPaste = "restoreClipboardAfterPaste"
    static let clipboardRestoreDelay = "clipboardRestoreDelay"
    static let appendTrailingSpace = "AppendTrailingSpace"
    static let pasteMethod = "pasteMethod"
    static let useAppleScriptPaste = "useAppleScriptPaste"

    // MARK: Audio & media
    static let isSystemMuteEnabled = "isSystemMuteEnabled"
    static let isPauseMediaEnabled = "isPauseMediaEnabled"
    static let audioResumptionDelay = "audioResumptionDelay"
    static let audioPlaybackRate = "audioPlaybackRate"
    static let isSoundFeedbackEnabled = "isSoundFeedbackEnabled"
    static let lastUsedMicrophoneDeviceID = "lastUsedMicrophoneDeviceID"

    // MARK: Recording & transcription
    static let selectedLanguage = "SelectedLanguage"
    static let identifySpeakers = "IdentifySpeakers"
    static let isVADEnabled = "IsVADEnabled"
    static let isTextFormattingEnabled = "IsTextFormattingEnabled"
    static let recorderType = "RecorderType"
    static let edgeHistoryEnabled = "EdgeHistoryEnabled"
    /// Claude Code in the notch: hooks installed in ~/.claude/settings.json and the bridge listening.
    static let claudeCodeEnabled = "ClaudeCodeEnabled"
    /// Permission requests can be allowed or denied from the notch.
    static let claudeCodeApprovalsEnabled = "ClaudeCodeApprovalsEnabled"
    /// The notch shows when a session is working and when it finishes.
    static let claudeCodeStatusEnabled = "ClaudeCodeStatusEnabled"
    /// A request whose session's terminal is in front waits as a small band instead of a card.
    static let claudeCodeQuietInTerminal = "ClaudeCodeQuietInTerminal"
    /// Claude's last message shows in the notch when a turn ends…
    static let claudeCodeRepliesEnabled = "ClaudeCodeRepliesEnabled"
    /// …and is read aloud.
    static let claudeCodeSpeaksReplies = "ClaudeCodeSpeaksReplies"
    /// The status line is wrapped so its input (usage limits, costs) also reaches VoxOS…
    static let claudeCodeUsageEnabled = "ClaudeCodeUsageEnabled"
    /// …and the user's own status line, to put back exactly.
    static let claudeCodeOriginalStatusLine = "ClaudeCodeOriginalStatusLine"
    /// After a session pushes, the notch says how its CI run ended.
    static let claudeCodeCIEnabled = "ClaudeCodeCIEnabled"
    /// Right Command and a letter brings an app forward (see `AppSwitcher`). Off by default.
    static let appSwitcherEnabled = "AppSwitcherEnabled"
    /// Letters given to apps for the app switcher: lowercased letter to bundle identifier.
    static let appSwitcherLetters = "AppSwitcherLetters"
    /// The app switcher's key and Tab shows the window switcher. On unless switched off.
    static let windowSwitcherEnabled = "WindowSwitcherEnabled"
    /// The key held with a letter: `AppSwitcher.Trigger.rawValue`.
    static let appSwitcherTrigger = "AppSwitcherTrigger"
    /// Bundle identifiers of apps the app switcher leaves alone while they are in front.
    static let appSwitcherIgnoredApps = "AppSwitcherIgnoredApps"
    /// The same letter again, with only one app on it, hides that app. On unless switched off.
    static let appSwitcherSameLetterHides = "AppSwitcherSameLetterHides"
    /// Holding the app switcher's key alone shows the letters and their apps. On unless switched off.
    static let appSwitcherShowsLetters = "AppSwitcherShowsLetters"
    /// Focus Blur: every window but the one in use is blurred. Off until switched on.
    static let focusBlurEnabled = "FocusBlurEnabled"
    /// How strongly the windows behind are blurred, 0.1…1.
    static let focusBlurStrength = "FocusBlurStrength"
    /// The blur's tint, as `FocusBlur.Tint.rawValue`.
    static let focusBlurTint = "FocusBlurTint"
    /// How much the tint darkens (or, light, brightens) the windows behind, 0…0.6.
    static let focusBlurDim = "FocusBlurDim"
    /// A little film grain over the blur.
    static let focusBlurGrain = "FocusBlurGrain"
    /// The front app's other windows stacked behind its front one stay sharp too.
    static let focusBlurAppWide = "FocusBlurAppWide"
    /// What displays without the front window do, as `FocusBlur.OtherDisplays.rawValue`.
    static let focusBlurOtherDisplays = "FocusBlurOtherDisplays"
    /// Shaking the pointer turns Focus Blur on or off.
    static let focusBlurShake = "FocusBlurShake"
    /// Apps that are never blurred behind, by bundle identifier: nothing blurs while one is in front.
    static let focusBlurIgnoredApps = "FocusBlurIgnoredApps"
    /// Voice Prompter's text size, in points.
    static let prompterFontSize = "PrompterFontSize"
    /// How many lines of the script the prompter shows.
    static let prompterLines = "PrompterLines"
    /// The prompter's width, in points.
    static let prompterWidth = "PrompterWidth"
    /// How opaque the prompter's background is, 0.4…1.
    static let prompterOpacity = "PrompterOpacity"
    /// The prompter stays out of screenshots, recordings and screen sharing.
    static let prompterHiddenFromCapture = "PrompterHiddenFromCapture"
    /// The script's colour as "#RRGGBB"; empty for white.
    static let prompterTextColor = "PrompterTextColor"
    /// What moves the prompter on: "words" follows the words read aloud (speech recognition),
    /// "pace" moves at a steady pace (`PrompterFollow`).
    static let prompterFollow = "PrompterFollow"
    /// The steady pace, in words per minute.
    static let prompterPace = "PrompterPace"
    /// At a steady pace, move only while the microphone hears speaking.
    static let prompterPaceWhileSpeaking = "PrompterPaceWhileSpeaking"
    /// How quiet a voice still counts as speaking for the steady pace, 0…1 (higher hears quieter).
    static let prompterMicSensitivity = "PrompterMicSensitivity"
    /// Dashboard master switch: dictation and the Agent by their shortcuts.
    static let voiceAssistantEnabled = "VoiceAssistantEnabled"
    /// Joining a call from VoxOS records its sound and writes meeting notes to History. Off by default.
    static let meetingNotesEnabled = "MeetingNotesEnabled"
    /// Meeting notes record the microphone too, mixed with the call, so both sides are heard. On by default.
    static let meetingNotesIncludeMicrophone = "MeetingNotesIncludeMicrophone"
    /// A window shows the meeting's words as they are said while it is recorded. On by default.
    static let meetingNotesLiveTranscript = "MeetingNotesLiveTranscript"
    /// A meeting's action items are added to Reminders when its notes are written. Off by default.
    static let meetingActionsToReminders = "MeetingActionsToReminders"
    /// Meetings recorded when VoxOS quit, written up at the next launch: path and title.
    static let meetingNotesPending = "MeetingNotesPending"
    /// The one-time "Show Claude Code in the notch?" card has been answered.
    static let claudeCodeOfferAnswered = "ClaudeCodeOfferAnswered"
    static let transcriptionPrompt = "TranscriptionPrompt"
    static let currentTranscriptionModel = "CurrentTranscriptionModel"
    static let currentModel = "CurrentModel"
    static let prewarmModelOnWake = "PrewarmModelOnWake"

    // MARK: Shortcuts
    static let primaryRecordingShortcut = "primaryRecordingShortcut"
    static let primaryRecordingShortcutMode = "primaryRecordingShortcutMode"
    static let secondaryRecordingShortcut = "secondaryRecordingShortcut"
    static let secondaryRecordingShortcutMode = "secondaryRecordingShortcutMode"
    static let isMiddleClickToggleEnabled = "isMiddleClickToggleEnabled"
    static let middleClickActivationDelay = "middleClickActivationDelay"
    static let appleFnUsageType = "AppleFnUsageType"

    // MARK: AI providers
    static let selectedAIProvider = "selectedAIProvider"
    static let customProviderModel = "customProviderModel"
    static let customProviderBaseURL = "customProviderBaseURL"
    static let ollamaBaseURL = "ollamaBaseURL"
    static let ollamaSelectedModel = "ollamaSelectedModel"
    static let openRouterModels = "openRouterModels"

    // MARK: Enhancement
    static let skipShortEnhancement = "SkipShortEnhancement"
    static let shortEnhancementWordThreshold = "ShortEnhancementWordThreshold"
    static let enhancementTimeoutSeconds = "EnhancementTimeoutSeconds"
    static let enhancementRetryOnTimeout = "EnhancementRetryOnTimeout"
    /// Ordered provider names (`AIProvider.rawValue`) the agent may fall back to when the chosen one is down.
    /// Superseded by `aiFallbackProvider`; read once to migrate its first entry.
    static let aiFallbackProviders = "AIFallbackProviders"
    /// Global main model (`AIProvider.rawValue` + model). When set, every mode uses it.
    static let aiMainProvider = "AIMainProvider"
    static let aiMainModel = "AIMainModel"
    /// Global Agent model; when set, Agent conversations use it instead of the main model.
    static let aiAgentProvider = "AIAgentProvider"
    static let aiAgentModel = "AIAgentModel"
    /// Global fallback model, tried when the main one is down or answers with nothing.
    static let aiFallbackProvider = "AIFallbackProvider"
    static let aiFallbackModel = "AIFallbackModel"
    static let aiFallbackMigrated = "AIFallbackMigrated"
    /// Close the Agent panel by itself after a request that only opened something.
    static let agentAutoCloseAfterOpen = "AgentAutoCloseAfterOpen"
    static let customPrompts = "customPrompts"
    static let selectedPromptId = "selectedPromptId"

    // MARK: Recording context
    static let useSelectedTextContext = "useSelectedTextContext"
    static let useClipboardContext = "useClipboardContext"
    static let useScreenCaptureContext = "useScreenCaptureContext"

    // MARK: Agent
    static let agentLearningLanguage = "agentLearningLanguage"
    static let agentLinearAPIToken = "AgentLinearAPIToken"

    // MARK: Dictionary
    static let vocabularySortMode = "vocabularySortMode"
    static let wordReplacementSortMode = "wordReplacementSortMode"
    static let dismissedCorrectionSuggestions = "dismissedCorrectionSuggestions"
    /// History → Review suggestions the user said were not mishearings.
    static let dismissedReviewSuggestions = "dismissedReviewSuggestions"
    /// Voice snippets: trigger phrase to the text pasted when it is the whole dictation.
    static let voiceSnippets = "VoiceSnippets"
    /// The Snippets list runs Z to A by phrase instead of A to Z.
    static let snippetsSortDescending = "SnippetsSortDescending"
}
