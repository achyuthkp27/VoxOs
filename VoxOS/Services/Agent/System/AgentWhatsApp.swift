import AppKit
import Foundation

/// WhatsApp through its link scheme: the chat opens with the message typed in. Sending for real
/// is a second step, taken only after the user confirmed it on a later request, and only when
/// WhatsApp is in front with that very message in its box — otherwise Return could land in
/// another chat or another app, and the message is left for the user to send.
enum AgentWhatsApp {
    static let bundleID = "net.whatsapp.WhatsApp"

    /// The app link that opens a chat with `text` typed in; no phone lets the user pick the chat.
    static func appURL(phone: String, text: String) -> URL? {
        var components = URLComponents()
        components.scheme = "whatsapp"
        components.host = "send"
        components.queryItems =
            (phone.isEmpty ? [] : [URLQueryItem(name: "phone", value: phone)])
            + [URLQueryItem(name: "text", value: text)]
        return components.url
    }

    static func webURL(phone: String, text: String) -> URL? {
        var components = URLComponents(string: "https://web.whatsapp.com/send")
        components?.queryItems =
            (phone.isEmpty ? [] : [URLQueryItem(name: "phone", value: phone)])
            + [URLQueryItem(name: "text", value: text)]
        return components?.url
    }

    /// Whether the message box shows the message: the same words, however WhatsApp wrapped
    /// or spaced them. An empty box, or one holding other text, is not it.
    static func composerHolds(_ value: String?, text: String) -> Bool {
        func squeezed(_ s: String) -> String {
            s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let box = squeezed(value ?? "")
        let message = squeezed(text)
        return !message.isEmpty && box == message
    }

    /// Opens the chat with the message typed in, for the user to send.
    @MainActor
    static func open(phone: String, text: String, name: String?) -> AgentResult {
        let who = name ?? (phone.isEmpty ? nil : "+\(phone)")
        if let url = appURL(phone: phone, text: text),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil,
            NSWorkspace.shared.open(url)
        {
            return [
                "result":
                    "opened WhatsApp\(who.map { " to \($0)" } ?? "") with the message typed — press Send to send it"
            ]
        }
        guard let web = webURL(phone: phone, text: text) else { return ["error": "could not build a WhatsApp link"] }
        NSWorkspace.shared.open(web)
        return ["result": "WhatsApp app not found; opened WhatsApp Web with the message typed"]
    }

    /// Opens the chat and presses Return, after checking the message is in WhatsApp's box.
    static func send(phone: String, text: String, name: String?) async -> AgentResult {
        let who = name ?? "+\(phone)"
        guard !phone.isEmpty else { return ["error": "a phone number is needed to send on WhatsApp"] }
        let opened = await MainActor.run { () -> Bool in
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil,
                let url = appURL(phone: phone, text: text)
            else { return false }
            return NSWorkspace.shared.open(url)
        }
        guard opened else {
            return ["error": "WhatsApp for Mac is not installed, so VoxOS cannot send for you. Nothing was sent."]
        }
        guard AgentInputSynth.isAccessibilityGranted else {
            return [
                "error":
                    "Opened the chat with the message typed, but VoxOS needs Accessibility access to press Send. Nothing was sent."
            ]
        }

        // The chat can take a few seconds to load, longer on a cold start.
        let typed = await poll(timeout: 10) {
            await MainActor.run {
                isFrontmost() && composerHolds(AgentAXTree.focusedElementValue(), text: text)
            }
        }
        guard typed else {
            return [
                "error":
                    "Opened WhatsApp to \(who), but could not see the message in its box, so Send was not pressed. Check WhatsApp and press Send yourself."
            ]
        }

        let pressed = await MainActor.run { isFrontmost() && AgentInputSynth.pressKey("return") }
        guard pressed else {
            return ["error": "WhatsApp lost focus before Send, so nothing was sent. The message is still typed in."]
        }
        let cleared = await poll(timeout: 3) {
            await MainActor.run { !composerHolds(AgentAXTree.focusedElementValue(), text: text) }
        }
        return cleared
            ? ["result": "sent on WhatsApp to \(who)"]
            : ["error": "Pressed Send in WhatsApp, but the message still shows in the box. Check the chat to \(who)."]
    }

    @MainActor
    private static func isFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
    }

    private static func poll(timeout: TimeInterval, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return await condition()
    }
}
