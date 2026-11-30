import Foundation
import SwiftUI
import VoxOSCore

struct AddIconButton: View {
    let helpText: LocalizedStringResource
    var size: CGFloat = 18
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus.circle.fill")
                .font(.app(size: size, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isDisabled ? .tertiary : .secondary)
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .disabled(isDisabled)
    }
}
