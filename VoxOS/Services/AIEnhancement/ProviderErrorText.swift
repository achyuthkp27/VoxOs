import Foundation

/// The sentence inside an AI provider's error body, so the user reads "Add usage credits…"
/// rather than "Invalid response" or a wall of JSON.
enum ProviderErrorText {
    /// Longest error text shown; a provider can return a whole HTML page.
    static let maxLength = 300

    /// `{"error": "…"}` (Ollama), `{"error": {"message": "…"}}` (OpenAI-style) or
    /// `{"message": "…"}`; any other body as trimmed text, capped.
    static func readable(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let text = object["error"] as? String { return capped(text) }
            if let error = object["error"] as? [String: Any], let text = error["message"] as? String {
                return capped(text)
            }
            if let text = object["message"] as? String { return capped(text) }
        }
        return capped(trimmed)
    }

    private static func capped(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > maxLength ? String(clean.prefix(maxLength)) + "…" : clean
    }
}
