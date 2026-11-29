import Foundation
import LLMkit

/// Deepgram streaming provider wrapping `LLMkit.DeepgramStreamingClient`.
actor DeepgramStreamingProvider: StreamingTranscriptionProvider {

    private let client = LLMkit.DeepgramStreamingClient()
    private let eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation
    private var forwardingTask: Task<Void, Never>?
    private let vocabulary: VocabularySource

    nonisolated let transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>
    nonisolated var finalizationEvents: AsyncStream<String>? { client.finalizationEvents }

    init(vocabulary: @escaping VocabularySource) {
        self.vocabulary = vocabulary
        (transcriptionEvents, eventsContinuation) = AsyncStream.makeStream(of: StreamingTranscriptionEvent.self)
    }

    deinit {
        forwardingTask?.cancel()
        eventsContinuation.finish()
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        guard let apiKey = APIKeyManager.shared.getAPIKey(forProvider: "Deepgram"), !apiKey.isEmpty else {
            throw StreamingTranscriptionError.missingAPIKey
        }

        let vocabulary = await self.vocabulary(100)
        let deepgramLanguage =
            model.name == "nova-3" && (language == nil || language == "auto")
            ? "multi"
            : language

        // Cancel any existing forwarding task before starting a new one
        forwardingTask?.cancel()
        startEventForwarding()

        do {
            try await client.connect(
                apiKey: apiKey, model: model.name, language: deepgramLanguage, customVocabulary: vocabulary)
        } catch {
            // Clean up forwarding task on connection failure
            forwardingTask?.cancel()
            forwardingTask = nil
            throw mapError(error)
        }
    }

    func sendAudioChunk(_ data: Data) async throws {
        do {
            try await client.sendAudioChunk(data)
        } catch {
            throw mapError(error)
        }
    }

    func commit() async throws {
        do {
            try await client.commit()
        } catch {
            throw mapError(error)
        }
    }

    func disconnect() async {
        forwardingTask?.cancel()
        forwardingTask = nil
        await client.disconnect()
        eventsContinuation.finish()
    }

    // MARK: - Private

    private func startEventForwarding() {
        let events = client.transcriptionEvents
        let continuation = eventsContinuation
        forwardingTask = Task {
            for await event in events {
                switch event {
                case .sessionStarted:
                    continuation.yield(.sessionStarted)
                case .partial(let text):
                    continuation.yield(.partial(text: text))
                case .committed(let text):
                    continuation.yield(.committed(text: text))
                case .error(let message):
                    continuation.yield(.error(StreamingTranscriptionError.serverError(message)))
                }
            }
        }
    }

    private func mapError(_ error: Error) -> Error {
        guard let llmError = error as? LLMKitError else { return error }
        switch llmError {
        case .missingAPIKey:
            return StreamingTranscriptionError.missingAPIKey
        case .httpError(_, let message):
            return StreamingTranscriptionError.serverError(message)
        case .networkError(let detail):
            return StreamingTranscriptionError.connectionFailed(detail)
        default:
            return StreamingTranscriptionError.serverError(llmError.localizedDescription)
        }
    }
}
