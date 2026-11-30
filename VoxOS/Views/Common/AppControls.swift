import Foundation
import SwiftUI
import VoxOSCore

struct AppIconButton: View {
    let systemName: String
    let help: LocalizedStringResource
    var size: CGFloat = 40
    var iconSize: CGFloat = 18
    var cornerRadius: CGFloat = AppTheme.Radius.pill
    var isDisabled = false
    let action: () -> Void

    init(
        systemName: String,
        help: LocalizedStringResource,
        size: CGFloat = 40,
        iconSize: CGFloat = 18,
        cornerRadius: CGFloat = AppTheme.Radius.pill,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.help = help
        self.size = size
        self.iconSize = iconSize
        self.cornerRadius = cornerRadius
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.app(size: iconSize, weight: .medium))
                .foregroundColor(isDisabled ? .secondary.opacity(0.45) : .primary.opacity(0.7))
                .frame(width: size, height: size)
                .background(
                    AppCardBackground(isSelected: false, cornerRadius: cornerRadius)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct AppPanelHeader: View {
    let title: LocalizedStringKey
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.app(.headline))
                .fontWeight(.semibold)
                .foregroundColor(.primary)

            Spacer()

            AppIconButton(
                systemName: "xmark",
                help: "Close",
                size: 28,
                iconSize: 14,
                cornerRadius: AppTheme.Radius.control,
                action: onClose
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .overlay(Divider().opacity(0.5), alignment: .bottom)
        .zIndex(1)
    }
}

struct AppScreenHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var infoMessage: LocalizedStringKey?
    var infoURL: String?
    /// One plain line under the title saying what the page is for.
    var subtitle: LocalizedStringKey? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.appDisplay(size: 28, weight: .light))
                        .tracking(-0.3)
                        .foregroundColor(.primary)

                    if let infoMessage {
                        if let infoURL {
                            InfoTip(infoMessage, learnMoreURL: infoURL)
                        } else {
                            InfoTip(infoMessage)
                        }
                    }
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.app(size: 13))
                        .foregroundStyle(AppTheme.Text.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            trailing()
        }
        .frame(minHeight: 40)
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }
}

extension AppScreenHeader where Trailing == EmptyView {
    init(
        title: LocalizedStringKey, infoMessage: LocalizedStringKey? = nil, infoURL: String? = nil,
        subtitle: LocalizedStringKey? = nil
    ) {
        self.title = title
        self.infoMessage = infoMessage
        self.infoURL = infoURL
        self.subtitle = subtitle
        self.trailing = { EmptyView() }
    }
}
