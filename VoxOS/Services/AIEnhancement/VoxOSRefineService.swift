import Combine
import Foundation
import OSLog

enum VoxOSRefineAvailability: Equatable {
    case available
    case unsupportedIntel
    case insufficientMemory
}

enum VoxOSRefineError: LocalizedError {
    case unavailable
    case modelNotDownloaded

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "VoxOS Refine requires an Apple silicon Mac with at least 16 GB of memory.")
        case .modelNotDownloaded:
            return String(localized: "VoxOS Refine is not downloaded.")
        }
    }
}

@MainActor
final class VoxOSRefineService: ObservableObject {
    static let shared = VoxOSRefineService()

    nonisolated static let providerName = "VoxOS Refine"
    nonisolated static let modelName = "VoxOS Refine V1"
    nonisolated static let systemPrompt = """
        Transform raw ASR input into polished text. Preserve the original meaning and tone. Handle punctuation, capitalization, and spoken formatting cues properly. Remove fillers, repetitions, false starts, and discarded self-corrections. Output only the final text.
        """
    nonisolated static let repositoryID = "beingpax/VoiceInk-Refine-V1"
    nonisolated static let pinnedRevision = "ad665418d3850e379e29236e66be3ddc0ac0bf04"
    nonisolated static let minimumMemoryBytes: UInt64 = 16 * 1_024 * 1_024 * 1_024
    nonisolated static var downloadSizeDescription: String {
        ByteCountFormatter.string(
            fromByteCount: VoxOSRefineModelDownloader.totalBytes,
            countStyle: .file
        )
    }

    @Published private(set) var isDownloaded = false
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadProgress = 0.0
    private(set) var downloadedBytes: Int64 = 0
    private(set) var totalDownloadBytes = VoxOSRefineModelDownloader.totalBytes
    private(set) var isFinalizingDownload = false
    @Published private(set) var downloadError: String?

    let availability: VoxOSRefineAvailability

    var isAvailableInModes: Bool {
        availability == .available && isDownloaded
    }

    var downloadedModelURL: URL? {
        isDownloaded ? snapshotURL : nil
    }

    var unavailableDescription: String? {
        switch availability {
        case .available:
            return nil
        case .unsupportedIntel:
            return String(localized: "Available on Apple silicon Macs with at least 16 GB of memory.")
        case .insufficientMemory:
            return String(localized: "Requires at least 16 GB of memory.")
        }
    }

    private let logger = Logger(
        subsystem: "com.achyuthkp.voxos",
        category: "VoxOSRefineService"
    )
    private let modelRootDirectory: URL
    private let inferenceClient = VoxOSRefineXPCClient()
    private var downloadTask: Task<Void, Never>?

    private init(
        architectureIsAppleSilicon: Bool = SystemArchitecture.isAppleSilicon,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        if !architectureIsAppleSilicon {
            availability = .unsupportedIntel
        } else if physicalMemory < Self.minimumMemoryBytes {
            availability = .insufficientMemory
        } else {
            availability = .available
        }

        let appSupportDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        modelRootDirectory =
            appSupportDirectory
            .appendingPathComponent("com.achyuthkp.VoxOS")
            .appendingPathComponent("VoxOSRefine")

        refreshDownloadedState()
    }

    @MainActor
    func startDownload() {
        guard availability == .available, !isDownloaded, downloadTask == nil else {
            return
        }

        downloadTask = Task { [weak self] in
            await self?.downloadModel()
        }
    }

    @MainActor
    func cancelDownload() {
        downloadTask?.cancel()
    }

    @MainActor
    func deleteModel() async {
        cancelDownload()
        await inferenceClient.shutdown()

        do {
            if FileManager.default.fileExists(atPath: modelRootDirectory.path) {
                try FileManager.default.removeItem(at: modelRootDirectory)
            }
            downloadProgress = 0
            downloadedBytes = 0
            isFinalizingDownload = false
            downloadError = nil
            refreshDownloadedState()
            NotificationCenter.default.post(name: .AppSettingsDidChange, object: nil)
        } catch {
            downloadError = error.localizedDescription
            logger.error("Failed to delete VoxOS Refine: \(error.localizedDescription, privacy: .public)")
        }
    }

    func enhance(transcript: String) async throws -> String {
        guard availability == .available else {
            throw VoxOSRefineError.unavailable
        }
        guard isDownloaded, let snapshotURL else {
            throw VoxOSRefineError.modelNotDownloaded
        }

        return try await inferenceClient.enhance(
            transcript: transcript,
            modelDirectory: snapshotURL,
            systemPrompt: Self.systemPrompt
        )
    }

    func unloadPreparedModelIfNeeded() async {
        await inferenceClient.shutdownPreparedModelIfNeeded()
    }

    func keepPreparedModelWarmForRecording() async {
        await inferenceClient.keepPreparedModelWarmForRecording()
    }

    func prepareForRecording() async {
        guard availability == .available, isDownloaded, let snapshotURL else {
            return
        }

        do {
            try await inferenceClient.prepare(
                modelDirectory: snapshotURL,
                systemPrompt: Self.systemPrompt
            )
        } catch is CancellationError {
        } catch {
            logger.error(
                "Background model preparation failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    @MainActor
    private func downloadModel() async {
        downloadProgress = 0
        downloadedBytes = 0
        totalDownloadBytes = VoxOSRefineModelDownloader.totalBytes
        isFinalizingDownload = false
        downloadError = nil
        isDownloading = true

        defer {
            isDownloading = false
            isFinalizingDownload = false
            downloadTask = nil
        }

        #if arch(arm64)
            let downloader = VoxOSRefineModelDownloader(
                repositoryID: Self.repositoryID,
                revision: Self.pinnedRevision,
                modelRootDirectory: modelRootDirectory
            )
            let progressTask = Task { @MainActor [weak self, downloader] in
                while !Task.isCancelled {
                    self?.applyDownloadProgress(downloader.progress)
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            defer {
                progressTask.cancel()
            }

            do {
                let downloadOperation = Task.detached(priority: .utility) {
                    try await downloader.download()
                }
                defer {
                    downloadOperation.cancel()
                }

                try await withTaskCancellationHandler {
                    try await downloadOperation.value
                } onCancel: {
                    downloadOperation.cancel()
                }
                try Task.checkCancellation()
                applyDownloadProgress(downloader.progress)
                refreshDownloadedState()
                downloadProgress = isDownloaded ? 1 : 0
                NotificationCenter.default.post(name: .AppSettingsDidChange, object: nil)
            } catch is CancellationError {
                downloadError = nil
            } catch {
                downloadError = error.localizedDescription
                logger.error("Failed to download VoxOS Refine: \(error.localizedDescription, privacy: .public)")
            }
        #else
            downloadError = VoxOSRefineError.unavailable.localizedDescription
        #endif
    }

    private var snapshotURL: URL? {
        #if arch(arm64)
            return VoxOSRefineModelDownloader.snapshotDirectory(
                in: modelRootDirectory,
                repositoryID: Self.repositoryID,
                revision: Self.pinnedRevision
            )
        #else
            return nil
        #endif
    }

    private func refreshDownloadedState() {
        guard let snapshotURL else {
            isDownloaded = false
            return
        }

        switch VoxOSRefineModelDownloader.snapshotStatus(at: snapshotURL) {
        case .verified:
            isDownloaded = true
        case .incomplete:
            isDownloaded = false
        case .needsVerification:
            // Sizes match, so treat the model as present (as the old size-only check did) while
            // the 1 GB hash runs off the main thread; a failed hash flips it back to not downloaded
            // instead of letting a corrupt or tampered snapshot load.
            isDownloaded = true
            Task.detached(priority: .utility) { [weak self] in
                do {
                    try VoxOSRefineModelDownloader.verifySnapshot(at: snapshotURL)
                } catch {
                    await self?.snapshotFailedVerification(error.localizedDescription)
                }
            }
        }
    }

    private func snapshotFailedVerification(_ message: String) {
        logger.error("VoxOS Refine snapshot failed integrity verification: \(message, privacy: .public)")
        isDownloaded = false
    }

    @MainActor
    private func applyDownloadProgress(
        _ progress: VoxOSRefineDownloadProgress
    ) {
        downloadedBytes = progress.downloadedBytes
        totalDownloadBytes = progress.totalBytes
        isFinalizingDownload = progress.isFinalizing
        downloadProgress =
            progress.totalBytes > 0
            ? min(1, Double(progress.downloadedBytes) / Double(progress.totalBytes))
            : 0
    }
}
