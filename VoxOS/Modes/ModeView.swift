import SwiftData
import SwiftUI
import VoxOSCore

extension View {
    func placeholder<Content: View>(
        when shouldShow: Bool,
        alignment: Alignment = .center,
        @ViewBuilder placeholder: () -> Content
    ) -> some View {

        ZStack(alignment: alignment) {
            placeholder().opacity(shouldShow ? 1 : 0)
            self
        }
    }
}

enum ConfigurationMode: Hashable {
    case add
    case edit(ModeConfig)

    var isAdding: Bool {
        if case .add = self { return true }
        return false
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .add:
            hasher.combine(0)
        case .edit(let config):
            hasher.combine(1)
            hasher.combine(config.id)
        }
    }

    static func == (lhs: ConfigurationMode, rhs: ConfigurationMode) -> Bool {
        switch (lhs, rhs) {
        case (.add, .add):
            return true
        case (.edit(let lhsConfig), .edit(let rhsConfig)):
            return lhsConfig.id == rhsConfig.id
        default:
            return false
        }
    }
}

enum ConfigurationType {
    case application
    case website
}

struct ModeView: View {
    @StateObject private var modeManager = ModeManager.shared
    @StateObject private var modeWarmupStore = ModeFormWarmupStore.shared
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @State private var activePanel: PanelType?
    @State private var panelID = UUID()
    /// Set by the editor inside the panel. Closing the panel from outside it (click-away, Escape,
    /// the X button) is owned here, so this is where a discard has to be confirmed.
    @State private var panelHasUnsavedChanges = false
    @State private var isShowingDiscardConfirmation = false

    private enum PanelType {
        case configuration(ConfigurationMode)
        case settings
    }

    private var isPanelOpen: Bool {
        activePanel != nil
    }

    private var headerControls: some View {
        HStack(spacing: 8) {
            if !StarterModeFactory.isInstalled(kind: .agent) {
                addAgentModeButton
            }
            addModeButton
            settingsButton
        }
    }

    private var addAgentModeButton: some View {
        AppIconButton(
            systemName: "wand.and.stars",
            help: "Add the Agent mode, fully wired up with a working AI provider and a Control+Option shortcut"
        ) {
            StarterModeFactory.quickInstallAgent(snapshot: modeWarmupStore.snapshot)
        }
    }

    private var addModeButton: some View {
        Button {
            openPanel(mode: .add)
        } label: {
            Label("Add mode", systemImage: "plus")
                .font(.app(size: 13, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .help("Add a new mode")
    }

    private var settingsButton: some View {
        AppIconButton(
            systemName: "gearshape.fill",
            help: "Modes Settings"
        ) {
            openSettingsPanel()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AppScreenHeader(
                title: "Modes",
                infoMessage: "Modes help you set up VoxOS for different writing tasks, workflows, and scenarios.",
                infoURL: "https://github.com/achyuthkp27/VoxOs#readme"
            ) {
                headerControls
            }

            Group {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 0) {
                            if modeManager.configurations.isEmpty {
                                VStack(spacing: 24) {
                                    Spacer()
                                        .frame(height: geometry.size.height * 0.2)

                                    VStack(spacing: 16) {
                                        Image(systemName: "square.grid.2x2.fill")
                                            .font(.app(size: 48, weight: .regular))
                                            .foregroundColor(.secondary.opacity(0.6))

                                        VStack(spacing: 8) {
                                            Text("Create your first mode")
                                                .font(.app(size: 20, weight: .medium))
                                                .foregroundColor(.primary)

                                            Text(
                                                "Set how VoxOS transcribes and formats your speech, then start dictating in any app."
                                            )
                                            .font(.app(size: 13, weight: .regular))
                                            .foregroundColor(.secondary)
                                            .multilineTextAlignment(.center)
                                            .lineSpacing(2)
                                        }
                                    }

                                    Spacer()
                                }
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: geometry.size.height)
                            } else {
                                VStack(spacing: 0) {
                                    ModeConfigurationsGrid(
                                        modeManager: modeManager,
                                        onEditConfig: { config in
                                            openPanel(mode: .edit(config))
                                        }
                                    )
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 20)

                                    Spacer()
                                        .frame(height: 40)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sidePanel(
            isPresented: .init(
                get: { isPanelOpen },
                set: { if !$0 { requestClosePanel() } }
            ), dismissOnExitCommand: false
        ) {
            switch activePanel {
            case .configuration(let mode)?:
                ModeConfigEditorView(
                    mode: mode,
                    modeManager: modeManager,
                    hasUnsavedChanges: $panelHasUnsavedChanges,
                    onDismiss: requestClosePanel
                )
                .environmentObject(modeWarmupStore)
                .id(panelID)
            case .settings?:
                ModeSettingsPanelView(modeManager: modeManager, onDismiss: closePanel)
            case nil:
                EmptyView()
            }
        }
        .confirmationDialog(
            "Discard Changes?",
            isPresented: $isShowingDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                closePanel()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("This mode has unsaved changes.")
        }
        .onAppear {
            modeWarmupStore.configure(
                aiService: aiService,
                enhancementService: enhancementService,
                transcriptionModelManager: transcriptionModelManager
            )
        }
    }

    private func openPanel(mode: ConfigurationMode) {
        panelID = UUID()
        activePanel = .configuration(mode)
    }

    private func requestClosePanel() {
        if panelHasUnsavedChanges {
            isShowingDiscardConfirmation = true
        } else {
            closePanel()
        }
    }

    private func closePanel() {
        panelHasUnsavedChanges = false
        activePanel = nil
    }

    private func openSettingsPanel() {
        activePanel = .settings
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.app(size: 14, weight: .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
    }
}
