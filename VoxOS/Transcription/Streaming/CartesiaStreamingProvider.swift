import Foundation
import LLMkit
import os

/// Cartesia Ink 2 streaming provider wrapping `LLMkit.CartesiaStreamingClient`.
actor CartesiaStreamingProvider: StreamingTranscriptionProvider {

    private let client = LLMkit.CartesiaStreamingClient()
    private let eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation
    private var forwardingTask: Task<Void, Never>?
    private let finalizationRequested = OSAllocatedUnfairLock(initialState: false)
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

    func connect(model: any TranscriptionModel, language _: String?) async throws {
        guard let apiKey = APIKeyManager.shared.getAPIKey(forProvider: "Cartesia"), !apiKey.isEmpty else {
            throw StreamingTranscriptionError.missingAPIKey
        }

        forwardingTask?.cancel()
        finalizationRequested.withLock { $0 = false }
        startEventForwarding()

        do {
            try await client.connect(apiKey: apiKey, model: model.name, language: nil, customVocabulary: [])
        } catch {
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
        finalizationRequested.withLock { $0 = true }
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
        let finalizationRequested = finalizationRequested
        forwardingTask = Task {
            defer {
                if finalizationRequested.withLock({ $0 }) {
                    continuation.yield(.committed(text: ""))
                }
                continuation.finish()
            }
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
