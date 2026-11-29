import Foundation

@MainActor
class FillerWordManager: ObservableObject {
    static let shared = FillerWordManager()

    nonisolated static let defaultFillerWords = [
        "uh", "um", "uhm", "umm", "uhh", "uhhh",
        "hmm", "hm", "mmm", "mm", "mh", "ehh",
    ]

    private let fillerWordsKey = FillerWordManager.storageKey
    nonisolated private static let storageKey = "FillerWords"

    /// The saved list, read from any thread (the transcription filter runs off the main actor).
    nonisolated static var savedWords: [String] {
        UserDefaults.standard.stringArray(forKey: storageKey) ?? defaultFillerWords
    }

    @Published var fillerWords: [String] {
        didSet {
            UserDefaults.standard.set(fillerWords, forKey: fillerWordsKey)
        }
    }

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: fillerWordsKey) {
            self.fillerWords = saved
        } else {
            self.fillerWords = Self.defaultFillerWords
        }
    }

    func addWord(_ word: String) -> Bool {
        let normalized = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        guard !fillerWords.contains(where: { $0.lowercased() == normalized }) else { return false }
        fillerWords.append(normalized)
        return true
    }

    func removeWord(_ word: String) {
        fillerWords.removeAll { $0.lowercased() == word.lowercased() }
    }

}
