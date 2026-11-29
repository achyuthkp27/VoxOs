import Foundation
import LLMkit

/// Speechmatics streaming provider wrapping `LLMkit.SpeechmaticsStreamingClient`.
actor SpeechmaticsStreamingProvider: StreamingTranscriptionProvider {

    private let client = LLMkit.SpeechmaticsStreamingClient()
    private let eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation
    private var forwardingTask: Task<Void, Never>?
    private let vocabulary: VocabularySource

    nonisolated let transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>

    init(vocabulary: @escaping VocabularySource) {
        self.vocabulary = vocabulary
        (transcriptionEvents, eventsContinuation) = AsyncStream.makeStream(of: StreamingTranscriptionEvent.self)
    }

    deinit {
        forwardingTask?.cancel()
        eventsContinuation.finish()
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        guard let apiKey = APIKeyManager.shared.getAPIKey(forProvider: "Speechmatics"), !apiKey.isEmpty else {
            throw StreamingTranscriptionError.missingAPIKey
        }

        let vocabulary = await self.vocabulary(nil)

        // Cancel any existing forwarding task before starting a new one
        forwardingTask?.cancel()
        startEventForwarding()

        do {
            let operatingPoint = model.name.contains("standard") ? "standard" : "enhanced"
            try await client.connect(
                apiKey: apiKey, model: operatingPoint, language: language, customVocabulary: vocabulary)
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
