import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An app chosen in a settings list: its icon and name, and a way to take it off the list.
struct ChosenAppRow: View {
    let bundleID: String
    let removeHelp: String
    let onRemove: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        HStack(spacing: 10) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 18, height: 18)
            }
            Text(verbatim: url.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(removeHelp)
            .accessibilityLabel(Text(verbatim: removeHelp))
        }
    }

    /// Asks for one or more apps from /Applications.
    static func chooseApps(prompt: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Apps")
        panel.prompt = prompt
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}
