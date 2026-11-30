import AVFoundation
import OSLog
import SwiftData
import SwiftUI
import VoxOSCore

private let logger = Logger(subsystem: "com.achyuthkp.voxos", category: "AudioPlayerView")

extension TimeInterval {
    func formatTiming() -> String {
        if self < 1 {
            return String(format: "%.0fms", self * 1000)
        }
        if self < 60 {
            return String(format: "%.1fs", self)
        }
        let minutes = Int(self) / 60
        let seconds = self.truncatingRemainder(dividingBy: 60)
        return String(format: "%dm %.0fs", minutes, seconds)
    }
}

class WaveformGenerator {
    // NSCache is safe to use from any thread.
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSArray>()

    static func generateWaveformSamples(from url: URL, sampleCount: Int = 200) async -> [Float] {
        let cacheKey = url.absoluteString as NSString

        if let cachedSamples = cache.object(forKey: cacheKey) as? [Float] {
            return cachedSamples
        }
        guard let audioFile = try? AVAudioFile(forReading: url) else { return [] }
        let format = audioFile.processingFormat
        let frameCount = UInt32(audioFile.length)
        let stride = max(1, Int(frameCount) / sampleCount)
        let bufferSize = min(UInt32(4096), frameCount)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: bufferSize) else { return [] }

        do {
            var maxValues = [Float](repeating: 0.0, count: sampleCount)
            var sampleIndex = 0
            var framePosition: AVAudioFramePosition = 0

            while sampleIndex < sampleCount && framePosition < AVAudioFramePosition(frameCount) {
                audioFile.framePosition = framePosition
                try audioFile.read(into: buffer)

                if let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                    maxValues[sampleIndex] = abs(channelData[0])
                    sampleIndex += 1
                }

                framePosition += AVAudioFramePosition(stride)
            }

            let normalizedSamples: [Float]
            if let maxSample = maxValues.max(), maxSample > 0 {
                normalizedSamples = maxValues.map { $0 / maxSample }
            } else {
                normalizedSamples = maxValues
            }

            cache.setObject(normalizedSamples as NSArray, forKey: cacheKey)
            return normalizedSamples
        } catch {
            logger.error("Error reading audio file: \(error, privacy: .public)")
            return []
        }
    }
}

// NSObject only so it can be the player's delegate: `audioPlayerDidFinishPlaying` is the one
// reliable end-of-playback signal. The 10 Hz timer compared `currentTime >= duration`, but the
// player rewinds `currentTime` to 0 when it stops, so the tick after the end could miss it and
// leave the button on "pause" with the timer still running.
class AudioPlayerManager: NSObject, ObservableObject, AVAudioPlayerDelegate {
    // Used on the main actor; deinit reads them once nothing else holds self.
    nonisolated(unsafe) private var audioPlayer: AVAudioPlayer?
    nonisolated(unsafe) private var timer: Timer?
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var waveformSamples: [Float] = []
    @Published var isLoadingWaveform = false
    @Published var playbackRate: Float = {
        let saved = UserDefaults.standard.float(forKey: DefaultsKeys.audioPlaybackRate)
        return saved > 0 ? saved : 1.0
    }()
    {
        didSet { UserDefaults.standard.set(playbackRate, forKey: DefaultsKeys.audioPlaybackRate) }
    }

    /// The file last loaded, so playback can reload it if the player was released meanwhile.
    private var loadedURL: URL?

    func loadAudio(from url: URL) {
        loadedURL = url
        do {
            audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer?.delegate = self
            audioPlayer?.enableRate = true
            audioPlayer?.prepareToPlay()
            duration = audioPlayer?.duration ?? 0
            isLoadingWaveform = true

            Task {
                let samples = await WaveformGenerator.generateWaveformSamples(from: url)
                await MainActor.run {
                    self.waveformSamples = samples
                    self.isLoadingWaveform = false
                }
            }
        } catch {
            logger.error("Error loading audio: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The view can disappear and reappear without being rebuilt (a resizing history row did),
    /// and `cleanup()` releases the player on disappear; playing then did nothing at all while
    /// the button showed "playing". Reload first, and only report playing when it really started.
    func play() {
        if audioPlayer == nil, let loadedURL { loadAudio(from: loadedURL) }
        guard let audioPlayer else {
            logger.error("Playback not started: no audio loaded")
            return
        }
        audioPlayer.rate = playbackRate
        guard audioPlayer.play() else {
            logger.error("Playback not started: AVAudioPlayer refused to play")
            isPlaying = false
            return
        }
        isPlaying = true
        startTimer()
    }

    func cyclePlaybackRate() {
        switch playbackRate {
        case 1.0: playbackRate = 1.5
        case 1.5: playbackRate = 2.0
        default: playbackRate = 1.0
        }
        audioPlayer?.rate = playbackRate
    }

    func pause() {
        audioPlayer?.pause()
        isPlaying = false
        stopTimer()
    }

    func seek(to time: TimeInterval) {
        audioPlayer?.currentTime = time
        currentTime = time
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // Delegate callbacks arrive on the main thread, but the published state is only ever
        // touched from there, so hop explicitly rather than rely on it.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopTimer()
            self.isPlaying = false
            self.seek(to: 0)
        }
    }

    /// Progress only; the end of playback is reported by the delegate above.
    private func startTimer() {
        // Added to the main run loop below, so it fires on the main actor.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.currentTime = self.audioPlayer?.currentTime ?? 0
            }
        }
        // `.common`, not the default mode: a scheduled timer stops firing while the user
        // scrolls, which froze the playhead and the time label mid-playback.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    func cleanup() {
        stopTimer()
        audioPlayer?.stop()
        audioPlayer = nil
    }

    deinit {
        timer?.invalidate()
        audioPlayer?.stop()
    }
}

private func formatTime(_ time: TimeInterval) -> String {
    let minutes = Int(time) / 60
    let seconds = Int(time) % 60
    return String(format: "%d:%02d", minutes, seconds)
}

struct WaveformView: View {
    let samples: [Float]
    let currentTime: TimeInterval
    let duration: TimeInterval
    let isLoading: Bool
    var onSeek: (Double) -> Void
    @State private var isHovering = false
    @State private var hoverLocation: CGFloat = 0

    /// Fraction of the clip played; guarded so a 0-second clip does not produce NaN.
    private var playedProgress: CGFloat {
        guard duration > 0 else { return 0 }
        return min(max(CGFloat(currentTime / duration), 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if isLoading {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading...")
                            .font(.app(size: 10, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Two static bar layers, the played one revealed by a mask: the 10 Hz
                    // playhead tick then only moves a rectangle. Each layer is an equatable view
                    // that does not read `currentTime`, so a tick skips rebuilding its bars.
                    ZStack(alignment: .leading) {
                        barsLayer(isPlayed: false, width: geometry.size.width)

                        barsLayer(isPlayed: true, width: geometry.size.width)
                            .mask(alignment: .leading) {
                                // As tall as the whole waveform rather than the bar stack, so a
                                // bar grown by the hover scale is not clipped back to the unplayed
                                // colour at its tips.
                                Rectangle()
                                    .frame(width: geometry.size.width * playedProgress, height: geometry.size.height)
                            }
                    }
                    .opacity(0.6)
                    .frame(maxHeight: .infinity)
                    .padding(.horizontal, 2)

                    if isHovering {
                        Text(formatTime(duration * Double(hoverLocation / geometry.size.width)))
                            .font(.app(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundColor(Color(nsColor: .windowBackgroundColor))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.Waveform.hoverBubble))
                            .offset(x: max(0, min(hoverLocation - 25, geometry.size.width - 50)))
                            .offset(y: -26)

                        Rectangle()
                            .fill(AppTheme.Waveform.hoverMarker)
                            .frame(width: 2)
                            .frame(maxHeight: .infinity)
                            .offset(x: hoverLocation)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isLoading {
                            hoverLocation = value.location.x
                            let fraction = min(max(Double(value.location.x / geometry.size.width), 0), 1)
                            onSeek(fraction * duration)
                        }
                    }
            )
            .onHover { hovering in
                if !isLoading {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isHovering = hovering
                    }
                }
            }
            .onContinuousHover { phase in
                if !isLoading {
                    if case .active(let location) = phase {
                        hoverLocation = location.x
                    }
                }
            }
        }
        .frame(height: 32)
    }

    private func barsLayer(isPlayed: Bool, width: CGFloat) -> some View {
        WaveformBarsLayer(
            samples: samples,
            isPlayed: isPlayed,
            width: width,
            isHovering: isHovering,
            hoverProgress: width > 0 ? hoverLocation / width : 0
        )
        .equatable()
    }
}

/// One colour layer of bars. Equatable on its inputs, none of which is the playback time, so
/// SwiftUI skips its body on a playhead tick and rebuilds it only when the samples, the size or
/// the hover change.
private struct WaveformBarsLayer: View, Equatable {
    let samples: [Float]
    let isPlayed: Bool
    let width: CGFloat
    let isHovering: Bool
    let hoverProgress: CGFloat

    var body: some View {
        HStack(spacing: 0.5) {
            ForEach(Array(samples.enumerated()), id: \.offset) { index, sample in
                WaveformBar(
                    index: index,
                    sample: sample,
                    isPlayed: isPlayed,
                    totalBars: samples.count,
                    geometryWidth: width,
                    isHovering: isHovering,
                    hoverProgress: hoverProgress
                )
            }
        }
    }
}

struct WaveformBar: View {
    let index: Int
    let sample: Float
    let isPlayed: Bool
    let totalBars: Int
    let geometryWidth: CGFloat
    let isHovering: Bool
    let hoverProgress: CGFloat

    private var isNearHover: Bool {
        let barPosition = (CGFloat(index) + 0.5) * geometryWidth / CGFloat(max(totalBars, 1))
        let hoverPosition = hoverProgress * geometryWidth
        return abs(barPosition - hoverPosition) < 20
    }

    var body: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [
                        isPlayed ? AppTheme.Waveform.playedLower : AppTheme.Waveform.unplayedLower,
                        isPlayed ? AppTheme.Waveform.playedUpper : AppTheme.Waveform.unplayedUpper,
                    ],
                    startPoint: .bottom,
                    endPoint: .top
                )
            )
            .frame(
                width: max((geometryWidth / CGFloat(totalBars)) - 0.5, 1),
                height: max(CGFloat(sample) * 24, 2)
            )
            .scaleEffect(y: isHovering && isNearHover ? 1.15 : 1.0)
            .animation(.interpolatingSpring(stiffness: 300, damping: 15), value: isHovering && isNearHover)
    }
}

// MARK: - Reusable Components

private struct CircleIconButton: View {
    let icon: String
    let action: () -> Void
    var fill: Color = AppTheme.Surface.subtle
    var iconFont: Font = .app(size: 14, weight: .semibold)

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: 32, height: 32)
                .overlay(
                    Image(systemName: icon)
                        .font(iconFont)
                        .foregroundStyle(.primary)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct AsyncCircleButton: View {
    let defaultIcon: String
    let isLoading: Bool
    let showSuccess: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(AppTheme.Surface.subtle)
                .frame(width: 32, height: 32)
                .overlay(
                    Group {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else if showSuccess {
                            Image(systemName: "checkmark")
                                .font(.app(size: 13, weight: .semibold))
                                .foregroundStyle(AppTheme.Status.success)
                        } else {
                            Image(systemName: defaultIcon)
                                .font(.app(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Operation Feedback

private enum OperationFeedback: Equatable {
    case retranscribeSuccess
    case reEnhanceSuccess
}

// MARK: - AudioPlayerView

struct AudioPlayerView: View {
    let url: URL
    let transcription: Transcription?
    var onInfoTap: (() -> Void)?
    @StateObject private var playerManager = AudioPlayerManager()
    @State private var isHovering = false
    @State private var isRetranscribing = false
    @State private var isReEnhancing = false
    @State private var operationFeedback: OperationFeedback?
    @State private var showModePopover = false
    @State private var showPromptPopover = false
    @EnvironmentObject private var engine: VoxOSEngine
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @ObservedObject private var modeManager = ModeManager.shared
    @Environment(\.modelContext) private var modelContext

    private var isOperationInProgress: Bool {
        isRetranscribing || isReEnhancing
    }

    private var currentEnhancementConfiguration: EnhancementRuntimeConfiguration? {
        guard let aiService = enhancementService.getAIService() else { return nil }
        return ModeRuntimeResolver.currentEnhancementConfiguration(
            mode: selectedMode,
            enhancementService: enhancementService,
            aiService: aiService
        )
    }

    private var transcriptionService: AudioTranscriptionService {
        AudioTranscriptionService(modelContext: modelContext, engine: engine)
    }

    private var selectedMode: ModeConfig? {
        modeManager.currentEffectiveConfiguration
    }

    var body: some View {
        VStack(spacing: 8) {
            WaveformView(
                samples: playerManager.waveformSamples,
                currentTime: playerManager.currentTime,
                duration: playerManager.duration,
                isLoading: playerManager.isLoadingWaveform,
                onSeek: { playerManager.seek(to: $0) }
            )
            .padding(.horizontal, 10)

            HStack(spacing: 8) {
                Text(formatTime(playerManager.currentTime))
                    .font(.app(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                Spacer()

                HStack(spacing: 8) {
                    CircleIconButton(icon: "folder", action: showInFinder)
                        .help("Show in Finder")

                    Button(action: { playerManager.cyclePlaybackRate() }) {
                        Circle()
                            .fill(
                                playerManager.playbackRate == 1.0
                                    ? AppTheme.Surface.subtle : AppTheme.Surface.controlActive
                            )
                            .frame(width: 32, height: 32)
                            .overlay(
                                Text(
                                    playerManager.playbackRate == 1.0
                                        ? "1×" : playerManager.playbackRate == 1.5 ? "1.5×" : "2×"
                                )
                                .font(.app(size: 11, weight: .semibold))
                                .foregroundStyle(.primary)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Playback speed")

                    modeSelectorButton

                    CircleIconButton(
                        icon: playerManager.isPlaying ? "pause.fill" : "play.fill",
                        action: { playerManager.isPlaying ? playerManager.pause() : playerManager.play() }
                    )
                    .scaleEffect(isHovering ? 1.05 : 1.0)
                    .onHover { hovering in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            isHovering = hovering
                        }
                    }

                    AsyncCircleButton(
                        defaultIcon: "arrow.clockwise",
                        isLoading: isRetranscribing,
                        showSuccess: operationFeedback == .retranscribeSuccess,
                        action: retranscribeAudio
                    )
                    .disabled(isOperationInProgress)
                    .help("Retranscribe this audio")

                    if transcription != nil {
                        AsyncCircleButton(
                            defaultIcon: "wand.and.stars",
                            isLoading: isReEnhancing,
                            showSuccess: operationFeedback == .reEnhanceSuccess,
                            action: { showPromptPopover.toggle() }
                        )
                        .disabled(isOperationInProgress)
                        .help("Re-enhance with selected prompt")
                        .popover(isPresented: $showPromptPopover, arrowEdge: .bottom) {
                            promptSelectionPopover
                        }
                    }

                    if let onInfoTap {
                        CircleIconButton(icon: "info.circle", action: onInfoTap)
                            .help("View details")
                    }
                }

                Spacer()

                Text(formatTime(playerManager.duration))
                    .font(.app(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        // Keyed on the file, not on appearing: a reused view showing another dictation must
        // load that dictation's recording, not keep playing the previous one.
        .task(id: url) {
            playerManager.cleanup()
            playerManager.loadAudio(from: url)
        }
        .onDisappear {
            playerManager.cleanup()
        }
    }

    private func showInFinder() {
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
    }

    private var modeSelectorButton: some View {
        Button {
            showModePopover.toggle()
        } label: {
            Circle()
                .fill(selectedMode == nil ? AppTheme.Surface.subtle : AppTheme.Surface.controlActive)
                .frame(width: 32, height: 32)
                .overlay {
                    if let selectedMode {
                        ModeIconView(icon: selectedMode.icon, size: selectedMode.icon.kind == .emoji ? 14 : 12)
                    } else {
                        Image(systemName: "square.grid.2x2")
                            .font(.app(size: 13, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.6))
                    }
                }
        }
        .buttonStyle(.plain)
        .opacity(selectedMode == nil ? 0.4 : 1.0)
        .help(selectedMode.map { "Mode: \($0.name)" } ?? "Select mode")
        .popover(isPresented: $showModePopover, arrowEdge: .bottom) {
            ModePopover(selectedModeId: selectedMode?.id) { mode in
                selectMode(mode)
            }
        }
    }

    private func selectMode(_ mode: ModeConfig) {
        modeManager.setActiveConfiguration(mode)
        showModePopover = false
    }

    private var promptSelectionPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Select Prompt")
                .font(.app(.headline))
                .foregroundColor(AppTheme.Text.primary)
                .padding(.horizontal)
                .padding(.top, 8)

            Divider()
                .background(AppTheme.Border.subtle)

            ScrollView {
                let prompts = enhancementService.allPrompts
                let customPromptsUnavailable =
                    currentEnhancementConfiguration?.provider == .voxOSRefine
                VStack(alignment: .leading, spacing: 4) {
                    if customPromptsUnavailable {
                        Text(
                            "Custom prompts aren't available with VoxOS Refine. Select a Mode that uses another AI provider."
                        )
                        .foregroundColor(AppTheme.Text.secondary)
                        .font(.app(size: 12, weight: .regular))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }

                    if prompts.isEmpty {
                        Text("No Prompts Available")
                            .foregroundColor(AppTheme.Text.primary)
                            .font(.app(size: 13, weight: .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    } else {
                        ForEach(prompts) { prompt in
                            EnhancementPromptRow(
                                prompt: prompt,
                                isSelected: currentEnhancementConfiguration?.prompt?.id == prompt.id,
                                isDisabled: customPromptsUnavailable,
                                action: {
                                    selectPromptForReEnhancement(prompt)
                                }
                            )
                            .disabled(customPromptsUnavailable)
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .frame(width: 220)
        .frame(maxHeight: 340)
        .padding(.vertical, 8)
        .background(AppTheme.Surface.window)
        .popoverAppAppearance()
    }

    private func selectPromptForReEnhancement(_ prompt: CustomPrompt) {
        showPromptPopover = false
        reEnhanceOnly(prompt: prompt)
    }

    private func showSuccessFeedback(_ feedback: OperationFeedback, title: String) {
        operationFeedback = feedback
        NotificationManager.shared.showNotification(title: title, type: .success, duration: 1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if operationFeedback == feedback {
                withAnimation { operationFeedback = nil }
            }
        }
    }

    private func showErrorNotification(_ title: String) {
        NotificationManager.shared.showNotification(title: title, type: .error, duration: 3.0)
    }

    private func reEnhanceOnly(prompt selectedPrompt: CustomPrompt) {
        guard let transcription = transcription else { return }

        guard let baseEnhancementConfiguration = currentEnhancementConfiguration else {
            showErrorNotification(String(localized: "AI Enhancement is not enabled or configured"))
            return
        }

        let enhancementConfiguration = baseEnhancementConfiguration.replacingPrompt(selectedPrompt)

        isReEnhancing = true
        operationFeedback = nil

        Task {
            do {
                let enhancementResult = try await enhancementService.enhance(
                    transcription.text,
                    configuration: enhancementConfiguration
                )
                await MainActor.run {
                    transcription.enhancedText = enhancementResult.text
                    transcription.aiEnhancementModelName =
                        enhancementConfiguration.modelName ?? enhancementConfiguration.provider?.defaultModel
                    transcription.promptName = enhancementResult.promptName
                    transcription.enhancementDuration = enhancementResult.duration
                    transcription.aiRequestSystemMessage = enhancementResult.systemMessage
                    transcription.aiRequestUserMessage = enhancementResult.userMessage

                    isReEnhancing = false
                    do {
                        try modelContext.save()
                        showSuccessFeedback(.reEnhanceSuccess, title: String(localized: "Re-enhancement successful"))
                    } catch {
                        // Claiming success here discarded the user's re-enhancement: the new
                        // text only existed in memory and was gone on the next load.
                        logger.error("Could not save re-enhanced transcription: \(error, privacy: .public)")
                        showErrorNotification(
                            String(localized: "Re-enhancement could not be saved"))
                    }
                }
            } catch {
                let errorDescription = EnhancementFailureFormatter.description(for: error)
                let failureMessage = EnhancementFailureFormatter.reEnhancementMessage(
                    description: errorDescription
                )
                await MainActor.run {
                    isReEnhancing = false
                    showErrorNotification(failureMessage)
                }
            }
        }
    }

    private func retranscribeAudio() {
        guard let selectedMode else {
            showErrorNotification(String(localized: "No mode selected"))
            return
        }

        guard
            let transcriptionConfiguration = ModeRuntimeResolver.transcriptionConfiguration(
                mode: selectedMode,
                transcriptionModelManager: engine.transcriptionModelManager
            )
        else {
            showErrorNotification(String(localized: "No transcription model selected"))
            return
        }

        isRetranscribing = true
        operationFeedback = nil

        Task {
            do {
                let result = try await transcriptionService.retranscribeAudio(
                    from: url,
                    using: transcriptionConfiguration.model,
                    mode: selectedMode,
                    updating: transcription
                )
                await MainActor.run {
                    isRetranscribing = false
                    if let enhancementFailure = result.enhancementFailure {
                        NotificationManager.shared.showNotification(
                            title: EnhancementFailureFormatter.transcriptionSavedMessage(
                                description: enhancementFailure
                            ),
                            type: .warning
                        )
                    } else {
                        showSuccessFeedback(
                            .retranscribeSuccess,
                            title: String(localized: "Retranscription successful")
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    isRetranscribing = false
                    showErrorNotification(
                        error.localizedDescription.isEmpty
                            ? String(localized: "Retranscription failed") : error.localizedDescription)
                }
            }
        }
    }
}
