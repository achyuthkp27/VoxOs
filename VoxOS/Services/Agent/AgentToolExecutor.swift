import Foundation
import LLMkit

/// Provider-agnostic tool-calling loop. Works with every AIProvider (Gemini,
/// Anthropic, OpenAI, Groq, Ollama, Local CLI, ...) because it uses prompt-based
/// JSON tool calls instead of any vendor-specific function-calling API.
enum AgentToolExecutor {
    /// Presence of this marker in the system prompt is what turns the tool loop on.
    static let promptMarker = "VOXOS AGENT PROTOCOL"
    static let maxSteps = 14

    static let maxResultChars = 12_000

    /// Appended to the tool result when the model answered it with nothing.
    static let emptyReplyNudge =
        "Your previous reply was empty. Reply with the next tool-call JSON, or one plain-text sentence if the task is done."

    static func clipResult(_ json: String) -> String {
        guard json.count > maxResultChars else { return json }
        return String(json.prefix(maxResultChars)) + "… [truncated: \(json.count) characters in total]"
    }

    static func isAgentConversation(systemPrompt: String?) -> Bool {
        systemPrompt?.contains(promptMarker) == true
    }

    /// Extract a {"tool": ..., "args": {...}} call from a model reply, if present.
    static func parseToolCall(_ reply: String) -> (name: String, args: [String: Any])? {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text =
                text
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.hasPrefix("{"),
            let data = text.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let tool = obj["tool"] as? String
        else { return nil }
        return (tool, (obj["args"] as? [String: Any]) ?? [:])
    }

    /// Run the act/observe loop until the model produces a plain-text answer.
    static func runLoop(
        firstReply: String,
        priorMessages: [ChatMessage],
        systemPrompt: String?,
        provider: AIProvider?,
        modelName: String?,
        aiService: AIService,
        timeout: TimeInterval = 45
    ) async -> String {
        guard let provider else { return firstReply }

        // Background tasks share tools with the notch but none of its per-request state.
        let background = AgentRunScope.isBackground
        if !background {
            AgentRunContext.record(
                systemPrompt: systemPrompt, provider: provider, modelName: modelName, aiService: aiService)
            // A confirmation must come from a later request than the one that asked for it.
            AgentPendingAction.beginRun()
            AgentCardStore.clear()
            AgentAutoClose.beginRun()
        }
        defer { if !background { AgentProgress.set(nil) } }
        // The task that was paused before this request is being resumed by it; a task this
        // run pauses must survive to the next one.
        let resumedTask = background ? nil : AgentPausedTask.peek()?.id
        defer { if !background { AgentPausedTask.clear(resumed: resumedTask) } }

        var messages = priorMessages
        var reply = firstReply
        var steps = 0
        var executed: [String] = []
        var lastResult: [String: Any] = [:]

        while !Task.isCancelled, let call = parseToolCall(reply), steps < maxSteps {
            steps += 1
            if !background { AgentProgress.set(AgentProgress.label(forTool: call.name)) }
            let result = await AgentTools.execute(name: call.name, args: call.args)
            AgentAutoClose.record(tool: call.name, result: result)
            executed.append(call.name)
            lastResult = result
            if !background, let card = AgentCard.from(tool: call.name, result: result) { AgentCardStore.add(card) }

            // Resent on every remaining step: an uncapped page dump or file read would blow
            // the provider's limit on the next call and end the run with a failed request.
            let resultJSON = clipResult(
                (try? JSONSerialization.data(withJSONObject: result))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"error\":\"unserializable result\"}")

            let toolResultMessage =
                "TOOL_RESULT \(call.name): \(resultJSON)\n"
                + "If the task needs another tool, reply with the next tool-call JSON only. "
                + "Otherwise reply with one short plain-text sentence saying what was done."
            messages.append(.assistant(reply))
            messages.append(.user(toolResultMessage))

            if !background { AgentProgress.set("Thinking…") }
            do {
                reply = try await aiService.completeChat(
                    provider: provider,
                    modelName: modelName,
                    messages: messages,
                    systemPrompt: systemPrompt,
                    timeout: timeout
                )
                // An empty answer mid-task would end the run after its first step ("open
                // WhatsApp" done, the message never typed). Ask once more, saying it was empty.
                if reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !Task.isCancelled {
                    reply = try await aiService.completeChat(
                        provider: provider,
                        modelName: modelName,
                        messages: Array(messages.dropLast()) + [.user(toolResultMessage + "\n" + emptyReplyNudge)],
                        systemPrompt: systemPrompt,
                        timeout: timeout
                    )
                }
            } catch {
                let done = executed.joined(separator: ", ")
                return "Ran \(done), but the follow-up model call failed: \(error.localizedDescription)"
            }
        }

        if parseToolCall(reply) != nil {
            return "Agent stopped after \(maxSteps) steps (ran: \(executed.joined(separator: ", ")))."
        }
        if reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !executed.isEmpty {
            return emptyReplyFallback(executed: executed, lastResult: lastResult)
        }
        return reply
    }

    /// Some models (gpt-oss on Groq) answer a TOOL_RESULT with nothing at all. Rather than
    /// "empty reply", say what the tools did — above all a block or a pending confirmation,
    /// which the user otherwise never hears about.
    static func emptyReplyFallback(executed: [String], lastResult: [String: Any]) -> String {
        if let error = lastResult["error"] as? String { return error }
        if let confirm = lastResult["confirm_required"] as? String { return confirm }
        return "Done (ran \(executed.joined(separator: ", ")))."
    }
}
