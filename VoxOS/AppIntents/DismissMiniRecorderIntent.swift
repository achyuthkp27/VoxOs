import AppIntents
import AppKit
import Foundation

struct DismissMiniRecorderIntent: AppIntent {
    static let title: LocalizedStringResource = "Dismiss VoxOS Recorder"
    static let description = IntentDescription("Dismiss the VoxOS recorder and cancel any active recording.")

    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        NotificationCenter.default.post(name: .dismissRecorderPanel, object: nil)

        let dialog: IntentDialog = "VoxOS recorder dismissed"
        return .result(dialog: dialog)
    }
}
