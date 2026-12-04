import Foundation
import os

enum LocalCLITemplate: String, CaseIterable, Identifiable {
    case pi
    case claude
    case codex
    case copilot

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pi: return "Pi"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .copilot: return "Copilot"
        }
    }

    var commandTemplate: String {
        switch self {
        case .pi:
            return "pi -ne -ns -p --no-tools --system-prompt \"$VOXOS_SYSTEM_PROMPT\" \"$VOXOS_USER_PROMPT\""
        case .claude:
            // Haiku, and none of the user's MCP servers, settings, hooks, skills or tools:
            // each request is a fresh Claude Code process, and loading those took it from
            // ~3 s to ~5.5 s for a one-line cleanup. `--tools ""` must stay last: it is
            // variadic and would swallow anything after it, including the prompt.
            return
                "claude -p \"$VOXOS_FULL_PROMPT\" --model haiku --strict-mcp-config --setting-sources \"\" --disable-slash-commands --no-session-persistence --tools \"\""
        case .codex:
            return
                "TMPFILE=$(mktemp) && codex exec --skip-git-repo-check --output-last-message \"$TMPFILE\" \"$VOXOS_FULL_PROMPT\" > /dev/null 2>&1 && cat \"$TMPFILE\" && rm \"$TMPFILE\""
        case .copilot:
            return "copilot -p \"$VOXOS_FULL_PROMPT\" -s --no-ask-user --available-tools=__none__ 2>/dev/null"
        }
    }
}

@MainActor
final class LocalCLIService {
    nonisolated static let commandTemplateKey = "localCLICommandTemplate"
    nonisolated static let selectedTemplateKey = "localCLISelectedTemplate"
    nonisolated static let timeoutSecondsKey = "localCLITimeoutSeconds"
    nonisolated static let defaultTimeoutSeconds: Double = 45

    var commandTemplate: String {
        didSet {
            UserDefaults.standard.set(commandTemplate, forKey: Self.commandTemplateKey)
        }
    }

    var selectedTemplate: LocalCLITemplate {
        didSet {
            UserDefaults.standard.set(selectedTemplate.rawValue, forKey: Self.selectedTemplateKey)
        }
    }

    var timeoutSeconds: Double {
        didSet {
            let clamped = max(5, timeoutSeconds)
            if clamped != timeoutSeconds {
                timeoutSeconds = clamped
                return
            }
            UserDefaults.standard.set(timeoutSeconds, forKey: Self.timeoutSecondsKey)
        }
    }

    var isConfigured: Bool {
        !commandTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init() {
        let savedTemplateRaw = UserDefaults.standard.string(forKey: Self.selectedTemplateKey) ?? ""
        selectedTemplate = LocalCLITemplate(rawValue: savedTemplateRaw) ?? .pi

        let savedCommand = UserDefaults.standard.string(forKey: Self.commandTemplateKey) ?? ""
        // A command saved from an older template is upgraded; one the user edited is kept.
        commandTemplate = Self.upgradedTemplates[savedCommand] ?? savedCommand
        if commandTemplate != savedCommand {
            UserDefaults.standard.set(commandTemplate, forKey: Self.commandTemplateKey)
        }

        let savedTimeout = UserDefaults.standard.double(forKey: Self.timeoutSecondsKey)
        timeoutSeconds = savedTimeout > 0 ? savedTimeout : Self.defaultTimeoutSeconds
    }

    /// Old template text → current template text.
    nonisolated static let upgradedTemplates: [String: String] = [
        "claude -p \"$VOXOS_FULL_PROMPT\"": LocalCLITemplate.claude.commandTemplate
    ]

    func loadTemplate(_ template: LocalCLITemplate) {
        selectedTemplate = template
        commandTemplate = template.commandTemplate
    }

    func enhance(systemPrompt: String, userPrompt: String) async throws -> String {
        guard isConfigured else {
            throw LocalCLIError.commandNotConfigured
        }

        let fullPrompt = Self.makeFullPrompt(systemPrompt: systemPrompt, userPrompt: userPrompt)
        // A pre-started Claude answers in ~1.2 s instead of ~3 s. If it fails, this request runs
        // the command the normal way; the spare is replaced either way.
        if LocalCLIWarmClaude.isEligible(command: commandTemplate),
            let warm = try? await LocalCLIWarmClaude.shared.complete(prompt: fullPrompt, timeout: timeoutSeconds)
        {
            return warm
        }
        return try await Self.executeCommand(
            commandTemplate: commandTemplate,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            fullPrompt: fullPrompt,
            timeout: timeoutSeconds
        )
    }

    nonisolated static func makeFullPrompt(systemPrompt: String, userPrompt: String) -> String {
        """
        # System Message
        <SYSTEM_MESSAGE>
        \(systemPrompt)
        </SYSTEM_MESSAGE>

        # User Message Payload
        <USER_MESSAGE_PAYLOAD>
        \(userPrompt)
        </USER_MESSAGE_PAYLOAD>
        """
    }

    nonisolated static func executeCommand(
        commandTemplate: String,
        systemPrompt: String,
        userPrompt: String,
        fullPrompt: String,
        timeout: Double
    ) async throws -> String {
        // Writing the prompt to a command that has exited raises SIGPIPE, which ends the app
        // unless it is ignored.
        MCPConnection.ignoreSIGPIPE()
        // The running command, so a cancelled request (the user closed the panel, the Agent was
        // stopped) ends it instead of leaving it to the timeout.
        let running = OSAllocatedUnfairLock<(process: Process?, cancelled: Bool)>(initialState: (nil, false))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    process.arguments = ["-lc", commandTemplate]

                    var environment = ProcessInfo.processInfo.environment
                    environment["PATH"] = ShellCommandEnvironment.preferredPATH(fallback: environment["PATH"])
                    environment["VOXOS_SYSTEM_PROMPT"] = systemPrompt
                    environment["VOXOS_USER_PROMPT"] = userPrompt
                    environment["VOXOS_FULL_PROMPT"] = fullPrompt
                    process.environment = environment

                    let inputPipe = Pipe()
                    let outputPipe = Pipe()
                    let errorPipe = Pipe()
                    process.standardInput = inputPipe
                    process.standardOutput = outputPipe
                    process.standardError = errorPipe

                    // Set before launch: a command that exits at once (not found, a typo)
                    // could otherwise finish before the handler exists and be waited on
                    // until the timeout.
                    let semaphore = DispatchSemaphore(value: 0)
                    process.terminationHandler = { _ in
                        semaphore.signal()
                    }

                    let alreadyCancelled = running.withLock { state -> Bool in
                        state.process = process
                        return state.cancelled
                    }
                    if alreadyCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: LocalCLIError.executionFailed(error.localizedDescription))
                        return
                    }

                    // Drain both pipes as the child writes. Reading only after exit deadlocks any
                    // command that emits more than a pipe buffer (~64 KB): it blocks on a full
                    // pipe, never exits, and gets reported as a timeout.
                    let collected = OSAllocatedUnfairLock(initialState: (stdout: Data(), stderr: Data()))
                    outputPipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        guard !chunk.isEmpty else { return }
                        collected.withLock { $0.stdout.append(chunk) }
                    }
                    errorPipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        guard !chunk.isEmpty else { return }
                        collected.withLock { $0.stderr.append(chunk) }
                    }

                    // On its own queue: a prompt over the pipe's ~64 KB to a command that never
                    // reads stdin (claude -p "$VOXOS_FULL_PROMPT") blocked here, before the
                    // timeout below had started. A failed write (the command exited) is fine.
                    let input = inputPipe.fileHandleForWriting
                    let inputData = Data(fullPrompt.utf8)
                    DispatchQueue.global(qos: .utility).async {
                        try? input.write(contentsOf: inputData)
                        try? input.close()
                    }

                    let waitResult = semaphore.wait(timeout: .now() + timeout)
                    if waitResult == .timedOut {
                        if process.isRunning {
                            process.terminate()
                            _ = semaphore.wait(timeout: .now() + 2)
                        }
                        outputPipe.fileHandleForReading.readabilityHandler = nil
                        errorPipe.fileHandleForReading.readabilityHandler = nil
                        continuation.resume(throwing: LocalCLIError.timeout(seconds: timeout))
                        return
                    }

                    outputPipe.fileHandleForReading.readabilityHandler = nil
                    errorPipe.fileHandleForReading.readabilityHandler = nil
                    if running.withLock({ $0.cancelled }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let (stdoutData, stderrData) = collected.withLock { output in
                        output.stdout.append(outputPipe.fileHandleForReading.readDataToEndOfFile())
                        output.stderr.append(errorPipe.fileHandleForReading.readDataToEndOfFile())
                        return (output.stdout, output.stderr)
                    }

                    let stdout = Self.cleanOutput(String(data: stdoutData, encoding: .utf8) ?? "")
                    let stderr = Self.cleanOutput(String(data: stderrData, encoding: .utf8) ?? "")

                    if process.terminationStatus != 0 {
                        let looksLikeCommandNotFound =
                            process.terminationStatus == 127 || stderr.lowercased().contains("command not found")
                        if looksLikeCommandNotFound {
                            continuation.resume(
                                throwing: LocalCLIError.commandNotFound(stderr.isEmpty ? commandTemplate : stderr))
                        } else {
                            continuation.resume(
                                throwing: LocalCLIError.nonZeroExit(
                                    status: Int(process.terminationStatus), stderr: stderr))
                        }
                        return
                    }

                    guard !stdout.isEmpty else {
                        continuation.resume(throwing: LocalCLIError.emptyOutput)
                        return
                    }

                    continuation.resume(returning: stdout)
                }
            }
        } onCancel: {
            let process = running.withLock { state -> Process? in
                state.cancelled = true
                return state.process
            }
            if let process, process.isRunning { process.terminate() }
        }
    }

    nonisolated private static func cleanOutput(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum LocalCLIError: Error, LocalizedError {
    case commandNotConfigured
    case commandNotFound(String)
    case timeout(seconds: Double)
    case nonZeroExit(status: Int, stderr: String)
    case emptyOutput
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .commandNotConfigured:
            return String(localized: "Local CLI command is not configured. Load a template or enter a command first.")
        case .commandNotFound(let details):
            return String(
                format: String(
                    localized:
                        "Local CLI command was not found. Use an absolute path or fix your shell PATH. Details: %@"),
                details)
        case .timeout(let seconds):
            return String(format: String(localized: "Local CLI command timed out after %lld seconds."), Int64(seconds))
        case .nonZeroExit(let status, let stderr):
            if stderr.isEmpty {
                return String(format: String(localized: "Local CLI command failed with exit code %lld."), Int64(status))
            }
            return String(
                format: String(localized: "Local CLI command failed with exit code %lld: %@"), Int64(status), stderr)
        case .emptyOutput:
            return String(localized: "Local CLI command returned empty output.")
        case .executionFailed(let message):
            return String(format: String(localized: "Failed to execute Local CLI command: %@"), message)
        }
    }
}
