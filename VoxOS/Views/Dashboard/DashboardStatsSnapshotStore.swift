import Foundation
import os

final class DashboardStatsSnapshotStore: @unchecked Sendable {
    static let shared = DashboardStatsSnapshotStore()

    struct CachedSnapshot: Sendable {
        let metadata: Metadata
        let summary: DashboardStatsSummary
    }

    struct Metadata: Codable, Sendable {
        let version: Int
        let generatedAt: Date
        let metricCount: Int
        let localeIdentifier: String
        let timeZoneIdentifier: String

        var matchesCurrentEnvironment: Bool {
            version == DashboardStatsSnapshotStore.currentVersion && localeIdentifier == Locale.current.identifier
                && timeZoneIdentifier == TimeZone.current.identifier
        }

        func wasGeneratedInCurrentDashboardDay(
            now: Date = Date(),
            calendar: Calendar = DashboardPeriodWindows.dashboardCalendar()
        ) -> Bool {
            calendar.isDate(generatedAt, inSameDayAs: now)
        }
    }

    private struct Snapshot: Codable, Sendable {
        let metadata: Metadata
        let summary: DashboardStatsSummary
    }

    // 2: adds the week's mode shares; older snapshots are reloaded so the prism is not empty.
    // 3: adds sixty days of daily activity and the thirty-day mode shares for the Dashboard.
    private static let currentVersion = 3
    private static let staleDefaultsKey = "dashboardStatsSnapshotStale"
    private let logger = Logger(subsystem: "com.achyuthkp.voxos", category: "DashboardStatsSnapshotStore")
    private let fileManager: FileManager
    private let userDefaults: UserDefaults
    private let snapshotURL: URL
    private let saveQueue = DispatchQueue(
        label: "com.achyuthkp.voxos.dashboardStatsSnapshotStore", qos: .utility)

    private init(fileManager: FileManager = .default, userDefaults: UserDefaults = .standard) {
        self.fileManager = fileManager
        self.userDefaults = userDefaults
        let appSupportRoot =
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        let appSupportURL =
            appSupportRoot
            .appendingPathComponent("com.achyuthkp.VoxOS", isDirectory: true)
        self.snapshotURL = appSupportURL.appendingPathComponent("dashboard-stats-snapshot.json")
    }

    func loadSnapshot() -> CachedSnapshot? {
        guard fileManager.fileExists(atPath: snapshotURL.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: snapshotURL)
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            let cachedSnapshot = CachedSnapshot(metadata: snapshot.metadata, summary: snapshot.summary)

            guard cachedSnapshot.metadata.matchesCurrentEnvironment else {
                return nil
            }
            return cachedSnapshot
        } catch {
            logger.error("Failed to load dashboard stats snapshot: \(error, privacy: .public)")
            return nil
        }
    }

    func saveSummary(_ summary: DashboardStatsSummary) -> Metadata {
        let snapshotURL = snapshotURL
        let logger = logger
        // UserDefaults is thread-safe; the save below runs off the main thread.
        nonisolated(unsafe) let userDefaults = userDefaults
        let metadata = Metadata(
            version: Self.currentVersion,
            generatedAt: Date(),
            metricCount: summary.totalCount,
            localeIdentifier: Locale.current.identifier,
            timeZoneIdentifier: TimeZone.current.identifier
        )
        let snapshot = Snapshot(
            metadata: metadata,
            summary: summary
        )

        // Cleared here, before the write is queued, not after it lands: a `markStale()` for a
        // transcription recorded while the write waited on the utility queue was wiped by the
        // late clear, and the dashboard then trusted a snapshot that was already behind.
        userDefaults.removeObject(forKey: Self.staleDefaultsKey)

        saveQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: snapshotURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: snapshotURL, options: [.atomic])
            } catch {
                logger.error("Failed to save dashboard stats snapshot: \(error, privacy: .public)")
                // Nothing on disk reflects this summary, so whatever is there is stale again.
                userDefaults.set(true, forKey: Self.staleDefaultsKey)
            }
        }

        return metadata
    }

    func markStale() {
        userDefaults.set(true, forKey: Self.staleDefaultsKey)
    }

    func isMarkedStale() -> Bool {
        userDefaults.bool(forKey: Self.staleDefaultsKey)
    }
}
