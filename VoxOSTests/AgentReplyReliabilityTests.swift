import Foundation
import Testing

@testable import VoxOS

/// What the user reads when the Agent's model fails: the provider's own sentence and the
/// model's name, never "Invalid response" or a blank panel.
@Suite
struct AgentReplyReliabilityTests {
    @Test func providerErrorBodiesBecomeTheirSentence() {
        #expect(
            ProviderErrorText.readable(#"{"error":"Add usage credits or subscribe"}"#)
                == "Add usage credits or subscribe")
        #expect(
            ProviderErrorText.readable(#"{"error":{"message":"Invalid API key","type":"auth"}}"#) == "Invalid API key")
        #expect(ProviderErrorText.readable(#"{"message":"model is loading"}"#) == "model is loading")
        #expect(ProviderErrorText.readable("  Bad Gateway \n") == "Bad Gateway")
        let long = ProviderErrorText.readable(String(repeating: "x", count: 1_000))
        #expect(long.count == ProviderErrorText.maxLength + 1)
    }

    @Test func emptyAgentReplyNamesTheModel() {
        let message = AIEnhancementService.emptyAgentReplyMessage(provider: .groq, modelName: "openai/gpt-oss-120b")
        #expect(message.hasPrefix("Groq openai/gpt-oss-120b sent back an empty reply"))
    }

    /// A dictation may retry a timeout; the Agent goes to the fallback model instead of
    /// waiting another 45 s on a model that did not answer.
    @Test func agentTimeoutsAreNotRetriedOnTheSameModel() {
        #expect(AIEnhancementService.retriesTimeout(userSetting: true, isAgentConversation: false))
        #expect(!AIEnhancementService.retriesTimeout(userSetting: true, isAgentConversation: true))
        #expect(!AIEnhancementService.retriesTimeout(userSetting: false, isAgentConversation: false))
    }
}
