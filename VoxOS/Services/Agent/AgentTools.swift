import AppKit
import Foundation

/// Runs AppleScript on the main thread (NSAppleScript is not thread-safe).
enum AgentAppleScript {
    @MainActor
    static func run(_ source: String) -> AgentResult {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return ["error": "could not parse AppleScript"]
        }
        let result = script.executeAndReturnError(&error)
        if let error {
            return ["error": (error["NSAppleScriptErrorMessage"] as? String) ?? "AppleScript error"]
        }
        return ["result": result.stringValue ?? "ok"]
    }

    /// Runs the script in an `osascript` child, off the main thread, for scripts that can take
    /// seconds (a Notes body scan): NSAppleScript would hold the main thread for the duration,
    /// and a stalled main thread is what makes the keyboard tap time out.
    static func runDetached(_ source: String, timeout: TimeInterval = 60) async -> [String: Any] {
        let run = DetachedAppleScriptRun()
        // Cancelling the calling task kills `osascript` rather than leaving it running to the timeout.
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

    func execute(_ source: String, timeout: TimeInterval) -> [String: Any] {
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
            return ["error": "could not start osascript: \(error.localizedDescription)"]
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
            return ["error": "AppleScript timed out after \(Int(timeout)) s"]
        case .cancelled:
            return ["error": "AppleScript was cancelled"]
        case nil:
            break
        }

        let result = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = String(decoding: errorData.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 {
            return ["error": message.isEmpty ? "AppleScript failed (\(process.terminationStatus))" : message]
        }
        return ["result": result.isEmpty ? "ok" : result]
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

/// Voice-agent tools. Ported/adapted from cursor-voice (MIT) NativeConnectors + FileOps.
/// All connectors are draft-safe: mail composes a draft, nothing auto-sends.
/// A tool's result: JSON-shaped values only, so it can come back from the main actor.
typealias AgentResult = [String: any Sendable]

enum AgentJSON {
    /// The model's arguments as Sendable values, so tool code can read them on the main actor.
    /// They come from JSON: strings, numbers and booleans (NSNumber), arrays and objects.
    static func sendable(_ object: [String: Any]) -> AgentResult {
        object.mapValues(sendable(value:))
    }

    static func sendable(value: Any) -> any Sendable {
        switch value {
        case let string as String: return string
        // Numbers and booleans stay NSNumber, as JSON gives them, so `as? Int`/`as? Bool` read alike.
        case let number as NSNumber: return number
        case let array as [Any]: return array.map(sendable(value:))
        case let object as [String: Any]: return sendable(object)
        case is NSNull: return NSNull()
        default: return String(describing: value)
        }
    }
}

enum AgentTools {
    static let browserBundleIdentifiers: [String: String] = [
        "chrome": "com.google.Chrome",
        "google chrome": "com.google.Chrome",
        "safari": "com.apple.Safari",
        "firefox": "org.mozilla.firefox",
        "arc": "company.thebrowser.Browser",
        "brave": "com.brave.Browser",
        "edge": "com.microsoft.edgemac",
    ]

    /// App-integration tools. Called through `execute` (see AgentTools+Computer.swift),
    /// which applies the control-mode gate and routes computer-control tools first.
    static func executeBuiltin(name: String, args rawArgs: [String: Any]) async -> [String: Any] {
        let args = AgentJSON.sendable(rawArgs)
        @Sendable func s(_ key: String) -> String { (args[key] as? String) ?? "" }
        @Sendable func i(_ key: String, _ def: Int) -> Int {
            if let v = args[key] as? Int { return v }
            // Model-supplied numbers are untrusted: Int(1e300) traps.
            if let v = args[key] as? Double, v.isFinite, abs(v) < 1e9 { return Int(v) }
            return Int(s(key)) ?? def
        }
        @Sendable func b(_ key: String) -> Bool {
            if let v = args[key] as? Bool { return v }
            if let v = args[key] as? Int { return v != 0 }
            return ["true", "yes", "1"].contains(s(key).lowercased())
        }

        switch name {
        case "get_datetime":
            let now = Date()
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let dayFormatter = DateFormatter()
            dayFormatter.dateFormat = "EEEE"
            let displayFormatter = DateFormatter()
            displayFormatter.dateFormat = "h:mm a"
            return [
                "now": formatter.string(from: now),
                "weekday": dayFormatter.string(from: now),
                "display_time": displayFormatter.string(from: now),
                "timezone": TimeZone.current.identifier,
            ]

        case "calendar_add_event":
            return await MainActor.run(resultType: AgentResult.self) {
                calendarAddEvent(
                    title: s("title"), start: s("start"),
                    durationMinutes: i("duration_minutes", 60),
                    notes: s("notes"), calendar: s("calendar"))
            }

        case "calendar_today":
            return await calendarToday()

        case "reminders_add":
            return await MainActor.run(resultType: AgentResult.self) {
                remindersAdd(text: s("text"), due: s("due"), list: s("list"))
            }

        case "notes_create":
            return await MainActor.run(resultType: AgentResult.self) { notesCreate(title: s("title"), body: s("body")) }

        case "mail_compose":
            if b("send") {
                guard !s("to").isEmpty else { return ["error": "to is required to send"] }
                AgentPendingAction.set(
                    name: "mail_send_confirmed",
                    args: ["to": s("to"), "subject": s("subject"), "body": s("body")])
                return [
                    "confirm_required":
                        "Ready to send an email via Mail to \(s("to")) — subject \"\(s("subject"))\". Read the body to the user if short, then ask them to say 'confirm' to send or 'cancel'."
                ]
            }
            return await MainActor.run(resultType: AgentResult.self) {
                mailCompose(to: s("to"), subject: s("subject"), body: s("body"))
            }

        case "find_files":
            return findFiles(query: s("query"), dir: s("dir"))

        case "open_app":
            let appName = s("name")
            guard !appName.isEmpty else { return ["error": "name is required"] }
            return await MainActor.run(resultType: AgentResult.self) { AgentWindows.openApp(name: appName) }

        case "obsidian_note":
            let name = s("name")
            let content = s("content")
            guard !name.isEmpty || !content.isEmpty else { return ["error": "name or content is required"] }
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppLinks.open(
                    AgentAppLinks.obsidianURL(vault: s("vault"), name: name, content: content, append: b("append")),
                    appName: "Obsidian",
                    success: b("append") ? "appended to the Obsidian note \(name)" : "created the Obsidian note \(name)"
                )
            }

        case "open_in_editor":
            let path = s("path")
            guard !path.isEmpty else { return ["error": "path is required"] }
            let editor = s("editor").isEmpty ? "vscode" : s("editor")
            let line = args["line"] as? Int
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppLinks.open(
                    AgentAppLinks.editorURL(path: path, editor: editor, line: line),
                    appName: editor.lowercased() == "cursor" ? "Cursor" : "VS Code",
                    success: "opened \(path) in \(editor)")
            }

        case "maps_search":
            let query = s("query")
            guard !query.isEmpty else { return ["error": "query is required"] }
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppLinks.open(
                    AgentAppLinks.mapsSearchURL(query: query), appName: "Maps", success: "searching Maps for \(query)")
            }

        case "maps_directions":
            let to = s("to")
            guard !to.isEmpty else { return ["error": "to is required"] }
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppLinks.open(
                    AgentAppLinks.mapsDirectionsURL(to: to, from: s("from"), mode: s("mode")),
                    appName: "Maps", success: "opened directions to \(to) in Maps")
            }

        case "timer_start":
            let minutes = (args["minutes"] as? Double) ?? (args["minutes"] as? Int).map(Double.init) ?? 0
            guard minutes > 0, minutes <= 24 * 60 else { return ["error": "minutes must be between 0 and 1440"] }
            let label = s("label")
            return await MainActor.run(resultType: AgentResult.self) {
                NotchTimers.shared.startCountdown(minutes: minutes, label: label)
                let length = NotchTimers.clock(minutes * 60)
                return ["result": "timer running in the notch: \(length)\(label.isEmpty ? "" : " for \(label)")"]
            }
        case "pomodoro_start":
            return await MainActor.run(resultType: AgentResult.self) {
                NotchTimers.shared.startPomodoro()
                return ["result": "pomodoro started: 25 minutes of focus, shown in the notch"]
            }
        case "timer_cancel":
            return await MainActor.run(resultType: AgentResult.self) {
                let hadOne = NotchTimers.shared.running != nil
                NotchTimers.shared.cancel()
                return ["result": hadOne ? "timer cancelled" : "no timer was running"]
            }
        case "timer_status":
            return await MainActor.run(resultType: AgentResult.self) {
                guard let running = NotchTimers.shared.running else { return ["result": "no timer running"] }
                let left = NotchTimers.clock(running.remaining(at: Date()))
                return ["result": "\(running.label.isEmpty ? "timer" : running.label): \(left) left"]
            }
        case "nudge_add":
            let atRaw = s("at")
            let due = atRaw.isEmpty ? nil : AgentNudges.parseDue(atRaw)
            if !atRaw.isEmpty, due == nil { return ["error": "at must be YYYY-MM-DD HH:MM"] }
            let whenApp = s("when_app")
            return await MainActor.run(resultType: AgentResult.self) {
                switch AgentNudges.shared.add(text: s("text"), appName: whenApp.isEmpty ? nil : whenApp, due: due) {
                case .success(let nudge):
                    var parts: [String] = []
                    if let app = nudge.appName { parts.append("when \(app) opens") }
                    if !atRaw.isEmpty { parts.append("at \(atRaw)") }
                    return ["result": "will nudge \(parts.joined(separator: " and ")): \(nudge.text)"]
                case .failure(let error):
                    return ["error": error.message]
                }
            }

        case "nudge_list":
            return await MainActor.run(resultType: AgentResult.self) { AgentNudges.shared.toolList() }

        case "nudge_done":
            let query = s("id").isEmpty ? s("text") : s("id")
            guard !query.isEmpty else { return ["error": "id or text is required"] }
            return await MainActor.run(resultType: AgentResult.self) {
                AgentNudges.shared.complete(matching: query).map { ["result": "done: \($0.text)"] }
                    ?? ["error": "no nudge matches \(query)"]
            }

        case "ask_assistant":
            let prompt = s("prompt")
            guard !prompt.isEmpty else { return ["error": "prompt is required"] }
            let assistant = s("assistant").isEmpty ? "chatgpt" : s("assistant")
            guard let url = AgentAppLinks.assistantURL(assistant, prompt: prompt) else {
                return ["error": "assistant must be chatgpt or claude"]
            }
            return await MainActor.run(resultType: AgentResult.self) {
                NSWorkspace.shared.open(url)
                    ? ["result": "opened \(assistant) with the question asked; the answer appears in the browser"]
                    : ["error": "could not open the browser"]
            }

        case "messenger_open":
            guard let url = AgentAppLinks.messengerURL(to: s("to")) else {
                return ["error": "to must be a Messenger username (letters, numbers, dots)"]
            }
            let text = s("text")
            return await MainActor.run(resultType: AgentResult.self) {
                if !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                guard NSWorkspace.shared.open(url) else { return ["error": "could not open Messenger"] }
                return [
                    "result": text.isEmpty
                        ? "opened the Messenger chat"
                        : "opened the Messenger chat; the message is on the clipboard — the user pastes and sends it"
                ]
            }

        case "telegram_send":
            let text = s("text")
            guard !text.isEmpty else { return ["error": "text is required"] }
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppLinks.open(
                    AgentAppLinks.telegramURL(to: s("to"), text: text),
                    appName: "Telegram", success: "opened Telegram with the message prefilled — the user presses Send")
            }

        case "open_url":
            guard let url = URL(string: s("url")),
                let scheme = url.scheme?.lowercased(),
                ["http", "https", "mailto", "tel", "facetime", "maps", "x-apple.systempreferences"].contains(scheme)
            else {
                return [
                    "error":
                        "invalid url: supported schemes are http, https, mailto, tel, facetime, maps, x-apple.systempreferences"
                ]
            }
            let browserName = s("browser")
            return await MainActor.run(resultType: AgentResult.self) {
                guard !browserName.isEmpty,
                    let bundleID = Self.browserBundleIdentifiers[browserName.lowercased()],
                    let browserURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                else {
                    if browserName.isEmpty {
                        NSWorkspace.shared.open(url)
                        return ["result": "opened \(url.absoluteString)"]
                    }
                    NSWorkspace.shared.open(url)
                    return [
                        "result":
                            "opened \(url.absoluteString) (couldn't find \(browserName) installed, used default browser instead)"
                    ]
                }

                NSWorkspace.shared.open(
                    [url], withApplicationAt: browserURL, configuration: NSWorkspace.OpenConfiguration())
                return ["result": "opened \(url.absoluteString) in \(browserName)"]
            }

        case "type_text":
            let text = s("text")
            guard !text.isEmpty else { return ["error": "text is required"] }
            // A just-opened app often shows a file picker or an empty window, not a text field
            // (TextEdit opens to its Open panel). Pasting there "succeeds" and the model reports
            // text that was never typed, so say what has focus instead.
            if let target = await MainActor.run(body: { AgentAXTree.focusedTarget() }),
                !AgentAXTree.acceptsTyping(role: target.role)
            {
                let app = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "the app" }
                let window = target.windowTitle.isEmpty ? "" : " in the window “\(target.windowTitle)”"
                return [
                    "error":
                        "not typed: in \(app) the focus is on a \(target.role)\(window), not a text field. Put the cursor in a text field or document first — for a new document press hotkey cmd+n, or click the field — then call type_text again."
                ]
            }
            let pasteTask = await MainActor.run { CursorPaster.startPasteAtCursor(text) }
            let pasted = await pasteTask.value.didPostPasteCommand
            let frontApp = await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.localizedName ?? "the front app"
            }
            return pasted
                ? ["result": "typed text at the cursor in \(frontApp)"]
                : [
                    "error":
                        "could not paste at the cursor (no text field focused, or Accessibility permission missing)"
                ]

        case "clipboard_write":
            let text = s("text")
            return await MainActor.run(resultType: AgentResult.self) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                return ["result": "copied to clipboard"]
            }

        case "calendar_upcoming":
            return await calendarUpcoming(days: i("days", 7))

        case "reminders_list":
            return await remindersList(list: s("list"))

        case "web_search":
            let query = s("query")
            guard !query.isEmpty else { return ["error": "query is required"] }
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            guard let url = URL(string: "https://www.google.com/search?q=\(encoded)") else {
                return ["error": "could not build search URL"]
            }
            return await MainActor.run(resultType: AgentResult.self) {
                NSWorkspace.shared.open(url)
                return ["result": "opened web search for: \(query)"]
            }

        case "whatsapp_send":
            let text = s("text")
            guard !text.isEmpty else { return ["error": "text is required"] }
            let phone = s("phone").filter { $0.isNumber }
            let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            let urlString =
                phone.isEmpty
                ? "whatsapp://send?text=\(encoded)"
                : "whatsapp://send?phone=\(phone)&text=\(encoded)"
            guard let url = URL(string: urlString) else { return ["error": "could not build WhatsApp URL"] }
            return await MainActor.run(resultType: AgentResult.self) {
                if NSWorkspace.shared.open(url) {
                    return ["result": "opened WhatsApp with the message prefilled — press Send to send it"]
                }
                let webURL = URL(string: "https://web.whatsapp.com/send?phone=\(phone)&text=\(encoded)")!
                NSWorkspace.shared.open(webURL)
                return ["result": "WhatsApp app not found; opened WhatsApp Web with the message prefilled"]
            }

        case "gmail_compose":
            if b("send") {
                guard !s("to").isEmpty else { return ["error": "to is required to send"] }
                AgentPendingAction.set(
                    name: "gmail_send_confirmed",
                    args: ["to": s("to"), "subject": s("subject"), "body": s("body")])
                return [
                    "confirm_required":
                        "Ready to send a Gmail message to \(s("to")) — subject \"\(s("subject"))\". Ask the user to say 'confirm' to send or 'cancel'."
                ]
            }
            var params: [String] = ["view=cm", "fs=1"]
            func q(_ v: String) -> String {
                v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
            }
            if !s("to").isEmpty { params.append("to=\(q(s("to")))") }
            if !s("subject").isEmpty { params.append("su=\(q(s("subject")))") }
            if !s("body").isEmpty { params.append("body=\(q(s("body")))") }
            guard let url = URL(string: "https://mail.google.com/mail/?" + params.joined(separator: "&")) else {
                return ["error": "could not build Gmail URL"]
            }
            return await MainActor.run(resultType: AgentResult.self) {
                NSWorkspace.shared.open(url)
                return ["result": "opened a Gmail draft in the browser — review and press Send"]
            }

        case "gmail_search":
            let query = s("query")
            guard !query.isEmpty else { return ["error": "query is required"] }
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            guard let url = URL(string: "https://mail.google.com/mail/u/0/#search/\(encoded)") else {
                return ["error": "could not build Gmail search URL"]
            }
            return await MainActor.run(resultType: AgentResult.self) {
                NSWorkspace.shared.open(url)
                return ["result": "opened Gmail search for: \(query)"]
            }

        case "linear_create_issue":
            return await linearCreateIssue(
                title: s("title"), description: s("description"), team: s("team"))

        case "linear_save_token":
            let token = s("token")
            guard !token.isEmpty else { return ["error": "token is required"] }
            KeychainService.shared.save(token, forKey: DefaultsKeys.agentLinearAPIToken)
            return ["result": "Linear API token saved"]

        case "system_volume":
            let level = max(0, min(100, i("level", 50)))
            return await MainActor.run(resultType: AgentResult.self) {
                AgentAppleScript.run("set volume output volume \(level)")
            }

        case "lock_screen":
            return await MainActor.run(resultType: AgentResult.self) {
                let task = Process()
                task.launchPath = "/usr/bin/pmset"
                task.arguments = ["displaysleepnow"]
                do { try task.run() } catch { return ["error": "could not run pmset: \(error.localizedDescription)"] }
                return ["result": "locking screen"]
            }

        case "take_screenshot":
            return await MainActor.run(resultType: AgentResult.self) { takeScreenshot() }

        case "slack_send":
            let to = s("to")
            let text = s("text")
            guard !to.isEmpty, !text.isEmpty else { return ["error": "to and text are required"] }
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tinyspeck.slackmacgap") != nil
            else {
                return ["error": "Slack app is not installed"]
            }
            if b("send") {
                AgentPendingAction.set(name: "slack_send_confirmed", args: ["to": to, "text": text])
                return [
                    "confirm_required":
                        "Ready to send on Slack to \(to): \"\(text)\". Ask the user to say 'confirm' to send or 'cancel'."
                ]
            }
            return await MainActor.run(resultType: AgentResult.self) { slackSend(to: to, text: text) }

        case "contacts_find":
            return await MainActor.run(resultType: AgentResult.self) { contactsFind(name: s("name")) }

        case "messages_send":
            let to = s("to")
            let text = s("text")
            guard !to.isEmpty, !text.isEmpty else { return ["error": "to and text are required"] }
            AgentPendingAction.set(name: "messages_send_confirmed", args: ["to": to, "text": text])
            return [
                "confirm_required":
                    "Ready to iMessage \(to): \"\(text)\". Ask the user to say 'confirm' to send or 'cancel'."
            ]

        case "remember":
            return AgentMemory.remember(key: s("key"), value: s("value"))

        case "recall":
            return AgentMemory.recall(key: s("key"))

        case "location_now":
            return await AgentLocation.current()

        case "media_key":
            return await MainActor.run(resultType: AgentResult.self) { mediaKey(action: s("action")) }

        case "music_now_playing":
            return await MainActor.run(resultType: AgentResult.self) { AgentMusic.nowPlaying() }

        case "music_play":
            return await MainActor.run(resultType: AgentResult.self) {
                AgentMusic.play(query: s("query"), app: s("app"))
            }

        case "music_control":
            let value: Int? = args["value"] == nil ? nil : i("value", -1)
            return await MainActor.run(resultType: AgentResult.self) {
                AgentMusic.control(action: s("action"), value: value, app: s("app"))
            }

        case "notes_search":
            let limit = i("limit", AgentNotes.maxResults)
            return await AgentNotes.search(query: s("query"), limit: limit)

        case "notes_read":
            return await AgentNotes.read(title: s("title"))

        case "reveal_in_finder":
            return await MainActor.run(resultType: AgentResult.self) { AgentFiles.reveal(path: s("path")) }

        case "weather_now":
            return await AgentWeather.current()

        case "day_summary":
            return await MainActor.run(resultType: AgentResult.self) { AgentDaySummary.today() }

        case "coding_sessions":
            return AgentCodingSessions.listTool()

        case "resume_coding_session":
            return await MainActor.run(resultType: AgentResult.self) { AgentCodingSessions.resume(id: s("id")) }

        case "messages_recent":
            // A chat.db scan can take seconds; SQLite needs no main thread.
            let contact = s("contact")
            let limit = i("limit", 20)
            return await Task.detached(priority: .userInitiated) {
                AgentJSON.sendable(AgentMessages.recent(contact: contact, limit: limit))
            }.value

        default:
            return ["error": "unknown tool: \(name)", "hint": "reply with a plain-text answer if no tool fits"]
        }
    }

    // MARK: - AppleScript date helper (locale-safe field-by-field dates)

    private static func dateSetters(_ varName: String, from string: String) -> String? {
        let parts = string.split(whereSeparator: { " -:T".contains($0) }).map(String.init)
        guard parts.count >= 5,
            let y = Int(parts[0]), let mo = Int(parts[1]), let d = Int(parts[2]),
            let h = Int(parts[3]), let mi = Int(parts[4])
        else { return nil }
        return """
            set \(varName) to current date
            set day of \(varName) to 1
            set year of \(varName) to \(y)
            set month of \(varName) to \(mo)
            set day of \(varName) to \(d)
            set hours of \(varName) to \(h)
            set minutes of \(varName) to \(mi)
            set seconds of \(varName) to 0
            """
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Calendar

    @MainActor
    private static func calendarAddEvent(
        title: String, start: String, durationMinutes: Int, notes: String, calendar: String
    ) -> AgentResult {
        guard let startSetter = dateSetters("startDate", from: start) else {
            return ["error": "start must be 'YYYY-MM-DD HH:MM' (24-hour)"]
        }
        let calClause =
            calendar.isEmpty ? "first calendar whose writable is true" : "calendar \"\(esc(calendar))\""
        let script = """
            tell application "Calendar"
              \(startSetter)
              set endDate to startDate + (\(max(1, durationMinutes)) * minutes)
              tell (\(calClause))
                make new event with properties {summary:"\(esc(title))", start date:startDate, end date:endDate, description:"\(esc(notes))"}
              end tell
              return "ok"
            end tell
            """
        return AgentAppleScript.run(script)
    }

    private static func calendarToday() async -> [String: Any] {
        let script = """
            set output to ""
            set startOfDay to current date
            set hours of startOfDay to 0
            set minutes of startOfDay to 0
            set seconds of startOfDay to 0
            set endOfDay to startOfDay + (1 * days)
            tell application "Calendar"
              repeat with c in calendars
                repeat with e in (every event of c whose start date ≥ startOfDay and start date < endOfDay)
                  set output to output & (summary of e) & " — " & (time string of (start date of e)) & linefeed
                end repeat
              end repeat
            end tell
            if output is "" then return "No events today."
            return output
            """
        return await AgentAppleScript.runDetached(script)
    }

    // MARK: - Reminders

    @MainActor
    private static func remindersAdd(text: String, due: String, list: String) -> AgentResult {
        guard !text.isEmpty else { return ["error": "text is required"] }
        let listClause = list.isEmpty ? "default list" : "list \"\(esc(list))\""
        var props = "name:\"\(esc(text))\""
        var dueSetter = ""
        if !due.isEmpty, let setter = dateSetters("dueDate", from: due) {
            dueSetter = setter
            props += ", due date:dueDate"
        }
        let script = """
            tell application "Reminders"
              \(dueSetter)
              tell \(listClause)
                make new reminder with properties {\(props)}
              end tell
              return "ok"
            end tell
            """
        return AgentAppleScript.run(script)
    }

    // MARK: - Notes

    @MainActor
    private static func notesCreate(title: String, body: String) -> AgentResult {
        let html =
            "<div><b>\(esc(title))</b></div><div>\(esc(body).replacingOccurrences(of: "\n", with: "</div><div>"))</div>"
        let script = """
            tell application "Notes"
              try
                make new note at folder "Notes" of account "iCloud" with properties {body:"\(html)"}
              on error
                make new note at folder "Notes" of default account with properties {body:"\(html)"}
              end try
              return "ok"
            end tell
            """
        return AgentAppleScript.run(script)
    }

    // MARK: - Mail (draft only — never auto-sends)

    @MainActor
    static func mailCompose(to: String, subject: String, body: String, send: Bool = false) -> AgentResult {
        let script = """
            tell application "Mail"
              set msg to make new outgoing message with properties {subject:"\(esc(subject))", content:"\(esc(body))", visible:\(send ? "false" : "true")}
              tell msg
                make new to recipient at end of to recipients with properties {address:"\(esc(to))"}
              end tell
              \(send ? "send msg\n  return \"sent\"" : "activate\n  return \"draft created\"")
            end tell
            """
        let result = AgentAppleScript.run(script)
        if send, result["error"] == nil {
            return ["result": "email sent to \(to) via Mail"]
        }
        return result
    }

    /// Gmail has no send API without OAuth, so: open the compose deep link, wait for the
    /// compose window to appear, then press its Send button through Accessibility
    /// (⌘Return as a fallback). Only ever runs after the user has confirmed by voice.
    static func gmailSend(to: String, subject: String, body: String) async -> [String: Any] {
        var params: [String] = ["view=cm", "fs=1"]
        func q(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v }
        if !to.isEmpty { params.append("to=\(q(to))") }
        if !subject.isEmpty { params.append("su=\(q(subject))") }
        if !body.isEmpty { params.append("body=\(q(body))") }
        guard let url = URL(string: "https://mail.google.com/mail/?" + params.joined(separator: "&")) else {
            return ["error": "could not build Gmail URL"]
        }
        _ = await MainActor.run { NSWorkspace.shared.open(url) }

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return ["error": "cancelled"] }
            // The compose window lives in a browser. If the user switched to Mail, Slack or
            // Messages meanwhile, their "Send" button must not be the one pressed.
            guard await MainActor.run(body: { browserIsFrontmost() }) else { continue }
            let elements = AgentAXTree.enumerateFrontmost(maxDepth: 30, maxElements: 600)
            // Gmail's button is titled "Send ‪(⌘Enter)‬" in most locales; match the prefix.
            if let sendButton = elements.first(where: {
                $0.role == "AXButton" && $0.title.lowercased().hasPrefix("send")
            }) {
                if AgentAXTree.tryPress(sendButton.element) {
                    return ["result": "email sent to \(to) via Gmail"]
                }
                AgentInputSynth.click(at: CGPoint(x: sendButton.frame.midX, y: sendButton.frame.midY))
                return ["result": "email sent to \(to) via Gmail (clicked Send)"]
            }
        }
        // Compose window never exposed a Send button (browser AX off, slow login…): try ⌘Return,
        // but only into a browser; in any other app it would send whatever is in front.
        if await MainActor.run(body: { browserIsFrontmost() }), AgentInputSynth.pressKey("return", modifiers: ["cmd"]) {
            return ["result": "pressed ⌘Return in the Gmail compose window; ask the user to check it went out"]
        }
        return ["error": "Gmail compose window did not appear; the draft is open in the browser for the user to send"]
    }

    @MainActor
    private static func browserIsFrontmost() -> Bool {
        guard let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return browserBundleIdentifiers.values.contains(bundle)
    }

    // MARK: - Files

    private static func findFiles(query: String, dir: String) -> [String: Any] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        let requestedPath = ((dir.isEmpty ? "~" : dir) as NSString).expandingTildeInPath
        let base = URL(fileURLWithPath: requestedPath).standardizedFileURL.path
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return ["error": "empty query"] }
        // Sandbox to the user's home folder so a manipulated query can't be used to browse
        // arbitrary system or other-user directories (e.g. "/etc", "/Users/someoneElse").
        guard base == home || base.hasPrefix(home + "/") else {
            return ["error": "directory must be within your home folder"]
        }
        guard fm.fileExists(atPath: base) else { return ["error": "directory not found: \(base)"] }

        var matches: [String] = []
        var scanned = 0
        if let en = fm.enumerator(
            at: URL(fileURLWithPath: base),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        {
            for case let url as URL in en {
                scanned += 1
                if scanned > 30_000 { break }
                if url.lastPathComponent.lowercased().contains(q) {
                    matches.append(url.path)
                    if matches.count >= 25 { break }
                }
            }
        }
        return ["count": matches.count, "matches": matches]
    }

    // MARK: - Calendar / Reminders read tools

    /// Walks every event of every calendar: seconds on a full calendar, so never on main.
    private static func calendarUpcoming(days: Int) async -> [String: Any] {
        let span = max(1, min(days, 31))
        let script = """
            set output to ""
            set startOfDay to current date
            set hours of startOfDay to 0
            set minutes of startOfDay to 0
            set seconds of startOfDay to 0
            set endWindow to startOfDay + (\(span) * days)
            tell application "Calendar"
              repeat with c in calendars
                repeat with e in (every event of c whose start date ≥ startOfDay and start date < endWindow)
                  set output to output & (short date string of (start date of e)) & " " & (time string of (start date of e)) & " — " & (summary of e) & linefeed
                end repeat
              end repeat
            end tell
            if output is "" then return "No events in the next \(span) days."
            return output
            """
        return await AgentAppleScript.runDetached(script)
    }

    private static func remindersList(list: String) async -> [String: Any] {
        let listClause = list.isEmpty ? "default list" : "list \"\(esc(list))\""
        let script = """
            set output to ""
            tell application "Reminders"
              repeat with r in (reminders of \(listClause) whose completed is false)
                set output to output & (name of r) & linefeed
              end repeat
            end tell
            if output is "" then return "No open reminders."
            return output
            """
        return await AgentAppleScript.runDetached(script)
    }
}

/// Holds an action that must be confirmed by voice before it executes.
enum AgentPendingAction {
    // Guarded by `lock`.
    nonisolated(unsafe) private static var pending:
        (name: String, args: [String: Any], run: UUID, createdAt: Date, bundleID: String?)?
    // Guarded by `lock`.
    nonisolated(unsafe) private static var currentRun = UUID()
    private static let lock = NSLock()
    /// A pending action older than this is discarded rather than confirmed.
    static let expiry: TimeInterval = 5 * 60

    /// Called at the start of every agent run so a confirmation cannot come from the same turn.
    static func beginRun() {
        lock.lock()
        defer { lock.unlock() }
        currentRun = UUID()
    }

    /// Remembers which app the action was aimed at when it was held, so a later "confirm"
    /// is checked against that app too — focus may have moved to another app in between.
    static func set(name: String, args: [String: Any]) {
        let bundleID = AgentControlMode.targetBundleID(forTool: name, args: args)
        lock.lock()
        defer { lock.unlock() }
        pending = (name, args, currentRun, Date(), bundleID)
    }

    /// Consumes the pending action only when it is eligible: created in an earlier run and
    /// not yet expired. A same-run attempt leaves it in place for the user's real answer.
    static func take() -> (name: String, args: [String: Any], bundleID: String?)? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = pending else { return nil }
        if Date().timeIntervalSince(value.createdAt) >= expiry {
            pending = nil
            return nil
        }
        guard value.run != currentRun else { return nil }
        pending = nil
        return (value.name, value.args, value.bundleID)
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        pending = nil
    }

    /// Non-consuming look for the UI: is something waiting for the user's "confirm"?
    static var isWaitingForConfirmation: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let value = pending else { return false }
        return Date().timeIntervalSince(value.createdAt) < expiry
    }
}

extension AgentTools {

    // MARK: - Linear (REST API; requires a personal API token saved via linear_save_token)

    static func linearCreateIssue(title: String, description: String, team: String) async -> [String: Any] {
        guard !title.isEmpty else { return ["error": "title is required"] }
        guard let token = KeychainService.shared.getString(forKey: DefaultsKeys.agentLinearAPIToken), !token.isEmpty
        else {
            return [
                "error":
                    "No Linear API token saved. Ask the user for a Linear personal API key (linear.app/settings/api) and call linear_save_token with it first."
            ]
        }

        var teamId = team
        if teamId.isEmpty {
            let teamsQuery = "{ teams(first: 1) { nodes { id name } } }"
            if let result = try? await linearGraphQL(query: teamsQuery, token: token),
                let data = result["data"] as? [String: Any],
                let teams = data["teams"] as? [String: Any],
                let nodes = teams["nodes"] as? [[String: Any]],
                let first = nodes.first,
                let id = first["id"] as? String
            {
                teamId = id
            } else {
                return ["error": "Could not resolve a Linear team. Specify a team name/ID."]
            }
        }

        let mutation = """
            mutation {
              issueCreate(input: { title: "\(escGraphQL(title))", description: "\(escGraphQL(description))", teamId: "\(teamId)" }) {
                success
                issue { identifier url }
              }
            }
            """
        guard let result = try? await linearGraphQL(query: mutation, token: token) else {
            return ["error": "Linear request failed"]
        }
        if let data = result["data"] as? [String: Any],
            let issueCreate = data["issueCreate"] as? [String: Any],
            let issue = issueCreate["issue"] as? [String: Any]
        {
            return ["result": "created \(issue["identifier"] ?? "issue")", "url": issue["url"] ?? ""]
        }
        return ["error": "Linear did not confirm issue creation", "response": result]
    }

    private static func escGraphQL(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func linearGraphQL(query: String, token: String) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: - System utilities

    @MainActor
    private static func takeScreenshot() -> AgentResult {
        let dir = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let path = dir.appendingPathComponent("VoxOS-Screenshot-\(Int(Date().timeIntervalSince1970)).png").path
        let task = Process()
        task.launchPath = "/usr/sbin/screencapture"
        task.arguments = ["-x", path]
        try? task.run()
        task.waitUntilExit()
        return FileManager.default.fileExists(atPath: path)
            ? ["result": "saved screenshot", "path": path]
            : ["error": "screenshot failed"]
    }

    // MARK: - Media control

    @MainActor
    static func mediaKey(action: String) -> AgentResult {
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return ["error": "action is required"] }
        guard PlaybackController.shared.performAgentMediaAction(normalized) else {
            return ["error": "unknown media action \(normalized); use play, pause, toggle, next, or previous"]
        }
        return ["result": "media \(normalized)"]
    }

    // MARK: - Slack (UI automation via System Events; draft-safe, user presses Return to send)

    @MainActor
    static func slackSend(to: String, text: String, send: Bool = false) -> AgentResult {
        let script = """
            tell application "Slack" to activate
            delay 0.6
            tell application "System Events"
              tell process "Slack"
                keystroke "k" using {command down}
                delay 0.4
                keystroke "\(esc(to))"
                delay 0.6
                key code 36
                delay 0.6
                keystroke "\(esc(text))"
                \(send ? "delay 0.3\n    key code 36" : "")
              end tell
            end tell
            return "ok"
            """
        let result = AgentAppleScript.run(script)
        if result["error"] == nil {
            return send
                ? ["result": "sent on Slack to \(to)"]
                : ["result": "opened Slack DM/channel for \(to) with the message typed — press Return to send"]
        }
        return result
    }

    // MARK: - Contacts (read-only lookup)

    @MainActor
    static func contactsFind(name: String) -> AgentResult {
        guard !name.isEmpty else { return ["error": "name is required"] }
        let script = """
            set output to ""
            tell application "Contacts"
              set matches to (every person whose name contains "\(esc(name))")
              repeat with p in matches
                set line_ to (name of p)
                repeat with ph in (phones of p)
                  set line_ to line_ & " | phone: " & (value of ph)
                end repeat
                repeat with em in (emails of p)
                  set line_ to line_ & " | email: " & (value of em)
                end repeat
                set output to output & line_ & linefeed
              end repeat
            end tell
            if output is "" then return "No contact found matching \(esc(name))."
            return output
            """
        return AgentAppleScript.run(script)
    }

    // MARK: - Messages (iMessage; executes only after voice confirmation)

    @MainActor
    static func messagesSend(to: String, text: String) -> AgentResult {
        let script = """
            tell application "Messages"
              set targetService to 1st account whose service type = iMessage
              set targetBuddy to participant "\(esc(to))" of targetService
              send "\(esc(text))" to targetBuddy
              return "sent"
            end tell
            """
        let result = AgentAppleScript.run(script)
        if result["error"] != nil {
            let fallback = """
                tell application "Messages"
                  send "\(esc(text))" to buddy "\(esc(to))" of (1st account whose service type = iMessage)
                  return "sent"
                end tell
                """
            return AgentAppleScript.run(fallback)
        }
        return result
    }
}

/// Tiny persistent key-value memory for the agent, stored next to VoxOS's data.
enum AgentMemory {
    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.achyuthkp.VoxOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("AgentMemory.json")
    }

    private static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
            let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return dict
    }

    private static func save(_ dict: [String: String]) {
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func remember(key: String, value: String) -> [String: Any] {
        guard !key.isEmpty else { return ["error": "key is required"] }
        var dict = load()
        dict[key.lowercased()] = value
        save(dict)
        return ["result": "remembered \(key)"]
    }

    /// Keys the agent has remembered.
    ///
    /// Keys only, never values: the point is to tell the agent what it can ask for, and dumping
    /// every stored value into every request would both bloat the prompt and send the user's
    /// saved facts to the model whether or not they are relevant.
    static func keys() -> [String] {
        load().keys.sorted()
    }

    /// The runtime-prompt line listing what is remembered, or nil when there is nothing.
    ///
    /// Capped on both count and characters because this is re-sent on every agent step, and a
    /// user with a large memory would otherwise pay for all of it on every request — the same
    /// rate-limit pressure the tool catalogue is kept lean for. Truncation is stated rather than
    /// silent, so the agent knows recall can reach keys it cannot see.
    static func promptLine(from keys: [String], limit: Int = 25, maxLength: Int = 400) -> String? {
        guard !keys.isEmpty else { return nil }

        var shown: [String] = []
        var length = 0
        for key in keys.prefix(limit) {
            let cost = key.count + 2
            if length + cost > maxLength { break }
            shown.append(key)
            length += cost
        }
        guard !shown.isEmpty else { return nil }

        let suffix = shown.count < keys.count ? ", and \(keys.count - shown.count) more" : ""
        return "- remembered (call recall with one of these keys): " + shown.joined(separator: ", ") + suffix
    }

    static func recall(key: String) -> [String: Any] {
        let dict = load()
        guard !key.isEmpty else {
            return ["keys": Array(dict.keys).sorted()]
        }
        let q = key.lowercased()
        if let exact = dict[q] { return ["value": exact] }
        let fuzzy = dict.filter { $0.key.contains(q) }
        if fuzzy.isEmpty { return ["result": "nothing remembered for \(key)"] }
        return ["matches": fuzzy]
    }
}
