import Foundation
import Testing

@testable import VoxOS

/// The Local CLI provider runs a real command. These run real child processes to check that
/// a large prompt, a silent command and a cancelled request end promptly instead of hanging
/// the request or ending the app.
@Suite
struct LocalCLIProcessTests {
    /// Larger than a pipe's buffer, so a command that never reads stdin used to block the write.
    private let bigPrompt = String(repeating: "x", count: 300_000)

    private func run(_ command: String, prompt: String, timeout: Double) async throws -> String {
        try await LocalCLIService.executeCommand(
            commandTemplate: command, systemPrompt: "", userPrompt: prompt, fullPrompt: prompt, timeout: timeout)
    }

    @Test func aBigPromptToACommandThatIgnoresStdinStillAnswers() async throws {
        let start = Date()
        let output = try await run("echo answered", prompt: bigPrompt, timeout: 20)
        #expect(output == "answered")
        #expect(Date().timeIntervalSince(start) < 15)
    }

    @Test func aBigPromptIsReadWhenTheCommandReadsStdin() async throws {
        let output = try await run("wc -c | tr -d ' '", prompt: bigPrompt, timeout: 20)
        #expect(Int(output) == bigPrompt.utf8.count)
    }

    @Test func aSilentCommandTimesOut() async {
        let start = Date()
        await #expect(throws: LocalCLIError.self) {
            _ = try await run("sleep 30", prompt: bigPrompt, timeout: 1)
        }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func cancellingEndsTheCommand() async {
        let start = Date()
        let task = Task { try await run("sleep 30", prompt: "hi", timeout: 60) }
        try? await Task.sleep(for: .milliseconds(500))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(Date().timeIntervalSince(start) < 10)
    }
}

/// Hosted tests run inside the launched app, so its launch-time signal setup is in force.
@Suite
struct ProcessSignalTests {
    @Test func sigpipeIsIgnoredFromLaunch() {
        var action = sigaction()
        #expect(sigaction(SIGPIPE, nil, &action) == 0)
        #expect(unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self))
    }
}
