import Foundation
import SwiftData
import os

/// Handles the full post-recording pipeline:
/// transcribe → filter → format → word-replace → AI enhance → deliver → save
@MainActor
class TranscriptionPipeline {
    struct AssistantHooks {
        let isFollowUp: Bool
        let sendFollowUp: @MainActor (String, Transcription) async -> Void
        let startResponse: (String, EnhancementRuntimeConfiguration) async -> Void
        let showResponse: (String, String?) async -> Void
        let failResponse: (String) async -> Void

        static var inactive: AssistantHooks {
            AssistantHooks(
                isFollowUp: false,
                sendFollowUp: { _, _ in },
                startResponse: { _, _ in },
                showResponse: { _, _ in },
                failResponse: { _ in }
            )
        }
    }

    private let modelContext: ModelContext
    private let serviceRegistry: TranscriptionServiceRegistry
    private let enhancementService: AIEnhancementService?
    private let delivery = TranscriptionDelivery()
    private let logger = Logger(subsystem: "com.achyuthkp.voxos", category: "TranscriptionPipeline")

    init(
        modelContext: ModelContext,
        serviceRegistry: TranscriptionServiceRegistry,
        enhancementService: AIEnhancementService?
    ) {
        self.modelContext = modelContext
        self.serviceRegistry = serviceRegistry
        self.enhancementService = enhancementService
    }

    /// Run the full pipeline for a given transcription record.
    /// - Parameters:
    ///   - transcription: The pending Transcription SwiftData object to populate and save.
    ///   - audioURL: The recorded audio file.
    ///   - transcriptionConfiguration: Mode-resolved transcription engine settings for this phase.
    ///   - session: An active streaming session if one was prepared, otherwise nil.
    ///   - onStateChange: Called when the pipeline moves to a new recording state (e.g. `.enhancing`).
    ///   - shouldCancel: Returns true if the user requested cancellation.
    ///   - onCancel: Called when cancellation is detected to cancel active session state.
    ///   - onDismiss: Called when delivery should close the recorder panel.
    func run(
        transcription: Transcription,
        audioURL: URL,
        transcriptionConfiguration: TranscriptionRuntimeConfiguration,
        formattingConfiguration resolveFormattingConfiguration: @escaping () -> TranscriptionFormattingConfiguration,
        session: TranscriptionSession?,
        triggerWordModeSelection: @escaping (String) -> String? = { _ in nil },
        enhancementConfiguration: @escaping () -> EnhancementRuntimeConfiguration?,
        recordingContextSnapshot: @escaping () async -> RecordingContextSnapshot? = { nil },
        outputConfiguration: @escaping () -> OutputRuntimeConfiguration,
        onStateChange: @escaping (RecordingState) -> Void,
        shouldCancel: () -> Bool,
        onCancel: @escaping () async -> Void,
        onDismiss: @escaping () async -> Void,
        assistant: AssistantHooks = .inactive
    ) async {
        let model = transcriptionConfiguration.model
        var finalText: String?
        /// A snippet, pasted exactly as saved.
        var isVerbatim = false
        var responseError: String?
        var outputForDelivery: OutputRuntimeConfiguration?
        var responseConfig: EnhancementRuntimeConfiguration?

        func finishCanceledTranscription() async {
            await onCancel()

            let canceledDuration: TimeInterval?
            if transcription.duration > 0 {
                canceledDuration = nil
            } else {
                let duration = await AudioFileMetadata.duration(for: audioURL)
                canceledDuration = duration > 0 ? duration : nil
            }

            transcription.markAsCanceledTranscription(
                duration: canceledDuration,
                modelName: transcription.transcriptionModelName ?? model.displayName
            )

            do {
                try modelContext.save()
            } catch {
                logger.error("Failed to save canceled transcription: \(error, privacy: .public)")
            }
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        do {
            let transcriptionStart = Date()
            var text: String
            if let session {
                text = try await session.transcribe(audioURL: audioURL)
            } else {
                text = try await serviceRegistry.transcribe(
                    audioURL: audioURL,
                    model: model,
                    context: transcriptionConfiguration.requestContext
                )
            }
            text = TranscriptionOutputFilter.filter(text)
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)

            if shouldCancel() {
                await finishCanceledTranscription()
                return
            }

            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            /// Drops the recording and its history row, for a dictation with nothing to keep.
            func discardRecording() async {
                modelContext.delete(transcription)
                do {
                    try modelContext.save()
                } catch {
                    // Failing here leaves the blank row this branch exists to avoid.
                    logger.error("Could not discard empty transcription: \(error, privacy: .public)")
                }
                do {
                    try FileManager.default.removeItem(at: audioURL)
                } catch {
                    logger.error("Could not remove discarded audio file: \(error, privacy: .public)")
                }
                onStateChange(.idle)
                await onDismiss()
            }

            // Silence or an unintelligible hold produces no words. Rather than opening an empty
            // assistant panel and leaving a blank row in history, drop the recording quietly.
            if text.isEmpty {
                logger.info("Transcription produced no words; discarding the recording")
                await discardRecording()
                return
            }

            if !assistant.isFollowUp,
                let processedText = triggerWordModeSelection(text)
            {
                text = processedText
            }

            let formattingConfiguration = resolveFormattingConfiguration()
            let resolvedEnhancementConfiguration = enhancementConfiguration()
            let resolvedOutputConfiguration = outputConfiguration()
            let modeMetadata = metadata(
                for: formattingConfiguration.mode ?? resolvedEnhancementConfiguration?.mode
                    ?? resolvedOutputConfiguration.mode ?? transcriptionConfiguration.mode
            )

            // A whole dictation that is "scratch that" or a snippet's trigger is a command, not text:
            // only when it would be pasted, so the Agent and Respond still hear every word.
            let spokenCommand =
                assistant.isFollowUp || resolvedOutputConfiguration.outputMode != .paste
                ? nil : SpokenCommand.interpret(text, snippets: VoiceSnippetStore.all())
            if spokenCommand == .undoLastPaste {
                logger.info("Dictation was an undo phrase; undoing the last paste")
                PasteUndo.undoLastPaste()
                await discardRecording()
                return
            }
            // A snippet is pasted exactly as saved: no formatting, replacements or AI cleanup.
            if case .snippet(let body) = spokenCommand {
                text = body
                isVerbatim = true
            }

            if formattingConfiguration.isTextFormattingEnabled, !isVerbatim {
                text = ParagraphFormatter.format(text)
            }

            if !isVerbatim {
                text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
            }
            let cleanedText = text

            let actualDuration = await AudioFileMetadata.duration(for: audioURL)

            transcription.text = cleanedText
            transcription.duration = actualDuration
            transcription.transcriptionModelName = model.displayName
            transcription.transcriptionDuration = transcriptionDuration
            transcription.modeName = modeMetadata.name
            transcription.modeEmoji = modeMetadata.emoji
            finalText = cleanedText

            if !assistant.isFollowUp {
                let shouldRespondInRecorder =
                    resolvedOutputConfiguration.outputMode == .respond
                    && resolvedEnhancementConfiguration?.isEnabled == true
                    && resolvedEnhancementConfiguration.map { configuration in
                        enhancementService?.isConfigured(for: configuration) == true
                    } == true
                let isConfiguredForGate =
                    resolvedEnhancementConfiguration.map { self.enhancementService?.isConfigured(for: $0) == true }
                    ?? false
                logger.debug(
                    "pipeline gate: outputMode=\(String(describing: resolvedOutputConfiguration.outputMode), privacy: .public) enhancementEnabled=\(String(describing: resolvedEnhancementConfiguration?.isEnabled), privacy: .public) provider=\(String(describing: resolvedEnhancementConfiguration?.provider), privacy: .public) prompt=\(String(describing: resolvedEnhancementConfiguration?.prompt?.title), privacy: .public) isConfigured=\(isConfiguredForGate, privacy: .public) shouldRespond=\(shouldRespondInRecorder, privacy: .public)"
                )
                outputForDelivery = resolvedOutputConfiguration
                responseConfig = shouldRespondInRecorder ? resolvedEnhancementConfiguration : nil

                let isSkipShortEnhancementEnabled = UserDefaults.standard.bool(
                    forKey: DefaultsKeys.skipShortEnhancement)
                let savedThreshold = UserDefaults.standard.integer(forKey: DefaultsKeys.shortEnhancementWordThreshold)
                let shortEnhancementWordThreshold = savedThreshold > 0 ? savedThreshold : 3
                // Never skip for a mode that rewrites a selection. The spoken text is an
                // instruction ("make it shorter" — three words), not dictation, so the short
                // -text shortcut would hand the raw instruction to delivery and paste it over
                // whatever the user had selected.
                let shouldSkipEnhancement =
                    isVerbatim
                    || (!shouldRespondInRecorder
                        && !resolvedOutputConfiguration.outputMode.requiresSelectedText
                        && isSkipShortEnhancementEnabled
                        && WordCounter.count(in: text) <= shortEnhancementWordThreshold)

                // Checked before the enhancement branch, not inside it: a rewrite whose
                // provider is unconfigured, whose enhancement is off, or which was skipped
                // above still reaches delivery, and pasting there replaces the very selection
                // the mode exists to edit.
                if resolvedOutputConfiguration.outputMode.requiresSelectedText {
                    let hasSelection = !(await recordingContextSnapshot()?.selectedText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                    if !hasSelection {
                        logger.info("Rewrite requested with nothing selected; pasting nothing")
                        await MainActor.run {
                            NotificationManager.shared.showNotification(
                                title: String(
                                    localized: "Select some text first — Rewrite replaces the selection."),
                                type: .warning
                            )
                        }
                        transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
                        saveTranscriptionAndPostCompletion()
                        onStateChange(.idle)
                        await onDismiss()
                        return
                    }

                    let canRewrite =
                        enhancementService != nil
                        && resolvedEnhancementConfiguration?.isEnabled == true
                        && resolvedEnhancementConfiguration.map {
                            enhancementService?.isConfigured(for: $0) == true
                        } == true

                    // Without a working provider there is no rewritten text to put back, and
                    // delivery would paste the spoken instruction over the selection instead.
                    if !canRewrite {
                        logger.info("Rewrite requested without a configured AI provider; pasting nothing")
                        await MainActor.run {
                            NotificationManager.shared.showNotification(
                                title: String(
                                    localized: "Rewrite needs an AI provider — set one up in Settings."),
                                type: .warning
                            )
                        }
                        transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
                        saveTranscriptionAndPostCompletion()
                        onStateChange(.idle)
                        await onDismiss()
                        return
                    }
                }

                if let enhancementService,
                    let resolvedEnhancementConfiguration,
                    resolvedEnhancementConfiguration.isEnabled,
                    enhancementService.isConfigured(for: resolvedEnhancementConfiguration),
                    !shouldSkipEnhancement
                {
                    if shouldCancel() {
                        await finishCanceledTranscription()
                        return
                    }

                    onStateChange(.enhancing)
                    let textForAI = text
                    if shouldRespondInRecorder {
                        await assistant.startResponse(textForAI, resolvedEnhancementConfiguration)
                    }

                    do {
                        let contextSnapshot = await recordingContextSnapshot()

                        let enhancementResult = try await enhancementService.enhance(
                            textForAI,
                            configuration: resolvedEnhancementConfiguration,
                            contextSnapshot: contextSnapshot
                        )
                        transcription.enhancedText = enhancementResult.text
                        transcription.aiEnhancementModelName =
                            resolvedEnhancementConfiguration.modelName
                            ?? resolvedEnhancementConfiguration.provider?.defaultModel
                        transcription.promptName = enhancementResult.promptName
                        transcription.enhancementDuration = enhancementResult.duration
                        transcription.aiRequestSystemMessage = enhancementResult.systemMessage
                        transcription.aiRequestUserMessage = enhancementResult.userMessage
                        finalText = enhancementResult.text
                    } catch {
                        let errorDescription = EnhancementFailureFormatter.description(for: error)
                        let failureMessage = EnhancementFailureFormatter.message(description: errorDescription)
                        transcription.enhancedText = failureMessage
                        responseError = errorDescription
                        await MainActor.run {
                            NotificationManager.shared.showNotification(
                                title: failureMessage,
                                type: .warning
                            )
                        }
                        if shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                    }
                }
            }

            transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
        } catch {
            let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription

            if let nativeAppleError = error as? NativeAppleTranscriptionService.ServiceError,
                nativeAppleError.shouldShowNotification
            {
                await MainActor.run {
                    NotificationManager.shared.showNotification(
                        title: errorDescription,
                        type: .error,
                        duration: 5.0
                    )
                }
            }

            transcription.text = String(format: String(localized: "Transcription Failed: %@"), errorDescription)
            transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
        }

        func saveTranscriptionAndPostCompletion() {
            var didInsertSessionMetric = false

            if transcription.transcriptionStatus == TranscriptionStatus.completed.rawValue {
                do {
                    didInsertSessionMetric = try SessionMetricRecorder.recordRecorderSession(
                        transcription: transcription,
                        model: model,
                        in: modelContext
                    )
                } catch {
                    logger.error("Failed to record session metric: \(error, privacy: .public)")
                }
            }

            do {
                try modelContext.save()
                if didInsertSessionMetric {
                    NotificationCenter.default.post(name: .sessionMetricsDidChange, object: nil)
                }
                NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)
            } catch {
                logger.error("Failed to save transcription: \(error, privacy: .public)")
            }
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        await delivery.deliver(
            TranscriptionDelivery.Request(
                transcription: transcription,
                text: finalText,
                output: outputForDelivery ?? outputConfiguration(),
                responseConfig: responseConfig,
                responseError: responseError,
                isAssistantFollowUp: assistant.isFollowUp,
                isVerbatim: isVerbatim
            ),
            actions: TranscriptionDelivery.Actions(
                setState: onStateChange,
                dismiss: onDismiss,
                sendFollowUp: assistant.sendFollowUp,
                showResponse: assistant.showResponse,
                failResponse: assistant.failResponse
            )
        )

        saveTranscriptionAndPostCompletion()
    }

    private func metadata(for mode: ModeConfig?) -> (name: String?, emoji: String?) {
        guard let mode, mode.isEnabled else {
            return (nil, nil)
        }

        return (mode.name, mode.icon.value)
    }
}
