import Foundation

/// AppleScript run in an `osascript` child, off the main thread, for scripts that can take seconds
/// (a Notes body scan): NSAppleScript would hold the main thread for the duration, and a stalled
/// main thread is what makes the keyboard tap time out.
public enum DetachedAppleScript {
    public struct Failure: Error, Equatable {
        public let message: String
    }

    /// What the script returned, or "ok" when that was nothing. Cancelling the calling task kills
    /// `osascript` rather than leaving it running to the timeout.
    public static func run(_ source: String, timeout: TimeInterval = 60) async -> Result<String, Failure> {
        let run = DetachedAppleScriptRun()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: run.execute(source, timeout: timeout))
                }
            }
        } onCancel: {
            run.terminate(reason: .cancelled)
        }
    }

    /// Text as it goes between the quotes of an AppleScript string.
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// One `osascript` child, shared between the reading queue, the timeout and task cancellation,
/// so each can stop the process and the result can say why it stopped.
private final class DetachedAppleScriptRun: @unchecked Sendable {
    enum StopReason {
        case timedOut
        case cancelled
    }

    private let process = Process()
    private let lock = NSLock()
    private var stopReason: StopReason?

    private var currentStopReason: StopReason? {
        lock.withLock { stopReason }
    }

    func terminate(reason: StopReason) {
        // A deadline that fires just as the script finishes must not turn its result into a timeout.
        if reason == .timedOut, !process.isRunning { return }
        lock.withLock {
            if stopReason == nil { stopReason = reason }
        }
        // `isRunning` is false before launch, so a cancel that arrives that early is applied
        // right after `run()` instead.
        if process.isRunning { process.terminate() }
    }

    func execute(_ source: String, timeout: TimeInterval) -> Result<String, DetachedAppleScript.Failure> {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return .failure(.init(message: "could not start osascript: \(error.localizedDescription)"))
        }
        if currentStopReason != nil, process.isRunning {
            process.terminate()
        }
        // The throwing write: if osascript exits before reading, the non-throwing one raises
        // an uncatchable ObjC exception and takes the app down.
        try? input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
        try? input.fileHandleForWriting.close()
        let deadline = DispatchWorkItem { [self] in terminate(reason: .timedOut) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

        // Both pipes are drained at the same time and to EOF before waiting. Reading stdout first
        // left stderr unread, so more than a pipe buffer (64 KB) of it blocked the child until the
        // timeout; not reading at all lets a large result fill the pipe so the child never exits.
        let errorData = PipeReadResult()
        let errorRead = DispatchGroup()
        errorRead.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorData.set(errors.fileHandleForReading.readDataToEndOfFile())
            errorRead.leave()
        }
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        errorRead.wait()
        process.waitUntilExit()
        deadline.cancel()

        switch currentStopReason {
        case .timedOut:
            return .failure(.init(message: "AppleScript timed out after \(Int(timeout)) s"))
        case .cancelled:
            return .failure(.init(message: "AppleScript was cancelled"))
        case nil:
            break
        }

        let result = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = String(decoding: errorData.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 {
            return .failure(
                .init(message: message.isEmpty ? "AppleScript failed (\(process.terminationStatus))" : message))
        }
        return .success(result.isEmpty ? "ok" : result)
    }
}

/// Holds the stderr bytes read on another queue until the reading thread hands them over.
private final class PipeReadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newValue: Data) {
        lock.withLock { data = newValue }
    }

    func get() -> Data {
        lock.withLock { data }
    }
}
