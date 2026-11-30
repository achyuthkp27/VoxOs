import AppKit
import SwiftUI
import VoxOSCore

struct LocalEnhancementServiceManagementView: View {
    @EnvironmentObject private var aiService: AIService

    @State private var isOllamaExpanded = false
    @State private var isLocalCLIExpanded = false
    @State private var ollamaBaseURL =
        UserDefaults.standard.string(forKey: DefaultsKeys.ollamaBaseURL) ?? "http://localhost:11434"
    @State private var selectedOllamaModel =
        UserDefaults.standard.string(forKey: DefaultsKeys.ollamaSelectedModel) ?? "mistral"
    @State private var ollamaUserRefreshError: String?
    @State private var isShowingOllamaSetup = false
    @State private var localCLICommandTemplate = ""
    @State private var localCLITimeoutSeconds = LocalCLIService.defaultTimeoutSeconds
    @State private var isSyncingLocalCLIState = false

    private var isLocalCLIConfigured: Bool {
        !localCLICommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Rows only: the AI Models page puts them in the Language models group, under VoxOS Refine.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                LocalProviderDisclosureRow(
                    title: Text(verbatim: "Ollama"),
                    subtitle: ollamaModelNames.isEmpty ? Text("Local server") : Text(localModelCountLabel),
                    systemImage: "server.rack",
                    statusTitle: ollamaStatusTitle,
                    isConnected: aiService.connectedProviders.contains(.ollama),
                    isExpanded: $isOllamaExpanded
                ) {
                    ollamaConfiguration
                }

                ModelListDivider()

                LocalProviderDisclosureRow(
                    title: Text("CLI Provider"),
                    subtitle: Text("Claude, Codex, scripts, or any command"),
                    systemImage: "terminal",
                    statusTitle: isLocalCLIConfigured ? Text("Configured") : Text("Not configured"),
                    isConnected: isLocalCLIConfigured,
                    isExpanded: $isLocalCLIExpanded
                ) {
                    localCLIConfiguration
                }
            }
        }
        .onAppear {
            selectedOllamaModel = aiService.selectedModel(for: .ollama)
            syncLocalCLIStateFromService()
        }
    }

    private var ollamaModelNames: [String] {
        aiService.availableModels(for: .ollama)
    }

    private var localModelCountLabel: String {
        let count = ollamaModelNames.count
        return String(localized: "\(count) models")
    }

    private var ollamaStatusTitle: Text {
        if aiService.isOllamaRefreshing {
            return Text("Checking")
        }

        if !aiService.connectedProviders.contains(.ollama) {
            return Text("Disconnected")
        }

        return ollamaModelNames.isEmpty ? Text("No models") : Text(localModelCountLabel)
    }

    private var ollamaActionTitle: LocalizedStringKey {
        aiService.connectedProviders.contains(.ollama) ? "Refresh" : "Connect"
    }

    private var ollamaConfiguration: some View {
        LocalProviderExpandedContent {
            LocalProviderFormRow(title: "Server") {
                HStack(spacing: 8) {
                    TextField("", text: $ollamaBaseURL, prompt: Text(verbatim: "http://localhost:11434"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                        .disabled(aiService.isOllamaRefreshing)
                        .onChange(of: ollamaBaseURL) { _, _ in
                            ollamaUserRefreshError = nil
                        }

                    Button {
                        ollamaUserRefreshError = nil
                        aiService.updateOllamaBaseURL(ollamaBaseURL)
                        checkOllamaConnectionFromUserAction()
                    } label: {
                        if aiService.isOllamaRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(ollamaActionTitle)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(aiService.isOllamaRefreshing)
                }
            }

            if let ollamaUserRefreshError {
                Text(ollamaUserRefreshError)
                    .font(.app(.caption))
                    .foregroundStyle(AppTheme.Status.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, LocalProviderMetrics.labelWidth + 12)
            }

            if !ollamaModelNames.isEmpty {
                Divider()
                    .padding(.leading, LocalProviderMetrics.labelWidth + 12)

                LocalProviderFormRow(title: "Model") {
                    Picker("Model", selection: $selectedOllamaModel) {
                        ForEach(ollamaModelNames, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 320, alignment: .leading)
                    .onChange(of: selectedOllamaModel) { _, newValue in
                        aiService.updateSelectedOllamaModel(newValue)
                        aiService.selectModel(newValue, for: .ollama)
                    }
                }
            }

            Divider()
                .padding(.leading, LocalProviderMetrics.labelWidth + 12)

            LocalProviderFormRow(title: "Manage") {
                Button("Set Up Ollama…") {
                    isShowingOllamaSetup = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .sheet(isPresented: $isShowingOllamaSetup) {
            selectedOllamaModel = aiService.selectedModel(for: .ollama)
            ollamaBaseURL = UserDefaults.standard.string(forKey: DefaultsKeys.ollamaBaseURL) ?? ollamaBaseURL
        } content: {
            OllamaSetupView()
                .environmentObject(aiService)
        }
    }

    private var localCLIConfiguration: some View {
        LocalProviderExpandedContent {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Command")
                        .font(.app(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Menu {
                        ForEach(LocalCLITemplate.allCases) { template in
                            Button(template.displayName) {
                                aiService.loadLocalCLITemplate(template)
                                syncLocalCLIStateFromService()
                            }
                        }
                    } label: {
                        Label("Template", systemImage: "doc.on.doc")
                            .font(.app(size: 12, weight: .medium))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextEditor(text: $localCLICommandTemplate)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 88)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppTheme.Border.control.opacity(0.4), lineWidth: 1)
                    )
                    .onChange(of: localCLICommandTemplate) { _, newValue in
                        guard !isSyncingLocalCLIState else { return }
                        aiService.updateLocalCLICommandTemplate(newValue)
                    }
            }

            Divider()
                .padding(.leading, LocalProviderMetrics.labelWidth + 12)

            LocalProviderFormRow(title: "Timeout") {
                Picker("Timeout", selection: $localCLITimeoutSeconds) {
                    Text("15s").tag(15.0)
                    Text("30s").tag(30.0)
                    Text("45s").tag(45.0)
                    Text("60s").tag(60.0)
                    Text("90s").tag(90.0)
                    Text("120s").tag(120.0)
                    Text("180s").tag(180.0)
                    Text("300s").tag(300.0)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 110, alignment: .leading)
                .onChange(of: localCLITimeoutSeconds) { _, newValue in
                    aiService.updateLocalCLITimeoutSeconds(newValue)
                }
            }

            Text("Variables: VOXOS_SYSTEM_PROMPT, VOXOS_USER_PROMPT, VOXOS_FULL_PROMPT")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func checkOllamaConnectionFromUserAction() {
        Task { @MainActor in
            let result = await aiService.refreshOllamaAvailability()
            let models = result.models.map(\.name)

            ollamaUserRefreshError = result.errorMessage

            if !models.contains(selectedOllamaModel), let firstModel = models.first {
                selectedOllamaModel = firstModel
                aiService.selectModel(firstModel, for: .ollama)
            }
        }
    }

    private func syncLocalCLIStateFromService() {
        isSyncingLocalCLIState = true
        localCLICommandTemplate = aiService.localCLICommandTemplate
        localCLITimeoutSeconds = aiService.localCLITimeoutSeconds
        DispatchQueue.main.async {
            isSyncingLocalCLIState = false
        }
    }
}

private enum LocalProviderMetrics {
    static let labelWidth: CGFloat = 72
}

private struct LocalProviderDisclosureRow<Content: View>: View {
    let title: Text
    let subtitle: Text
    let systemImage: String
    let statusTitle: Text
    let isConnected: Bool
    @Binding var isExpanded: Bool
    let content: () -> Content

    init(
        title: Text,
        subtitle: Text,
        systemImage: String,
        statusTitle: Text,
        isConnected: Bool,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.statusTitle = statusTitle
        self.isConnected = isConnected
        self._isExpanded = isExpanded
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.smooth(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: ModelRowMetrics.spacing) {
                    ModelIconTile(systemName: systemImage)

                    VStack(alignment: .leading, spacing: 3) {
                        title
                            .font(.app(size: 13, weight: .semibold))
                            .foregroundStyle(AppTheme.Text.primary)

                        subtitle
                            .font(.app(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.Text.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(isConnected ? AppTheme.Status.success : AppTheme.Text.muted)
                            .frame(width: 6, height: 6)
                        statusTitle
                            .font(.app(size: 11, weight: .medium))
                            .foregroundStyle(isConnected ? AppTheme.Status.success : AppTheme.Text.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(isConnected ? AppTheme.Status.success.opacity(0.12) : AppTheme.Surface.control)
                    )

                    Image(systemName: "chevron.right")
                        .font(.app(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Text.muted)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
                .padding(.horizontal, ModelRowMetrics.horizontalPadding)
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)

            if isExpanded {
                ModelListDivider()

                content()
                    .padding(.leading, ModelRowMetrics.textInset)
                    .padding(.trailing, ModelRowMetrics.horizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
    }
}

private struct LocalProviderExpandedContent<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LocalProviderFormRow<Content: View>: View {
    let title: LocalizedStringKey
    let content: () -> Content

    init(title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: LocalProviderMetrics.labelWidth, alignment: .leading)

            content()

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
