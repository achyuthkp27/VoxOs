import CoreLocation
import Foundation

/// One-shot current-location lookup for the `location_now` agent tool.
enum AgentLocation {
    @MainActor
    static func current() async -> AgentResult {
        let fetcher = LocationFetcher()
        return await fetcher.fetch()
    }
}

@MainActor
// CLLocationManager calls its delegate on the thread that created it: here, the main actor.
private final class LocationFetcher: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<AgentResult, Never>?

    func fetch() async -> AgentResult {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.delegate = self
            // An unanswered permission dialog (or one macOS never shows) must not hang the agent turn.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                self?.finish([
                    "error": "location request timed out (permission prompt unanswered or Location Services off)"
                ])
            }

            switch manager.authorizationStatus {
            case .denied, .restricted:
                finish([
                    "error": "Location access is denied. Enable it in System Settings > Privacy > Location Services."
                ])
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            default:
                manager.requestLocation()
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .denied, .restricted:
            finish(["error": "Location access is denied. Enable it in System Settings > Privacy > Location Services."])
        case .notDetermined:
            break  // still waiting on the user's response to the permission prompt
        default:
            // Covers .authorizedAlways, .authorized, and .authorizedWhenInUse — omitting any of
            // these here would leave the continuation waiting forever for a location update
            // that requestLocation() was never called to produce.
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            await self.resolve(location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.finish(["error": "Could not determine location: \(error.localizedDescription)"])
        }
    }

    private func resolve(_ location: CLLocation) async {
        let coordinate = location.coordinate
        var result: AgentResult = [
            "latitude": coordinate.latitude,
            "longitude": coordinate.longitude,
        ]

        if let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first {
            let parts = [placemark.locality, placemark.administrativeArea, placemark.country]
                .compactMap { $0 }
            if !parts.isEmpty {
                result["place"] = parts.joined(separator: ", ")
            }
        }

        finish(result)
    }

    private func finish(_ result: AgentResult) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: result)
    }
}
