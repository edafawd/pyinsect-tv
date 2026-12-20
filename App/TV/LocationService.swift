import CoreLocation
import Foundation

/// The Apple TV's location (from Wi-Fi, so rough), for the site's "rough area" and "Is EAB near you?".
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: [(BridgeResponse) -> Void] = []
    private var timer: Timer?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var permissionState: String {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return "granted"
        case .denied, .restricted: return "denied"
        default: return "prompt"
        }
    }

    func locate(timeout: TimeInterval, done: @escaping (BridgeResponse) -> Void) {
        if permissionState == "denied" {
            return done(.json(["error": "Location is off for Pyinsect", "code": 1]))
        }
        waiting.append(done)
        guard waiting.count == 1 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(timeout, 3), repeats: false) { [weak self] _ in
            self?.answer(.json(["error": "Timed out", "code": 3]))
        }
        if permissionState == "prompt" {
            manager.requestWhenInUseAuthorization()
        } else {
            manager.requestLocation()
        }
    }

    private func answer(_ response: BridgeResponse) {
        timer?.invalidate()
        timer = nil
        let list = waiting
        waiting.removeAll()
        list.forEach { $0(response) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard !waiting.isEmpty else { return }
        switch permissionState {
        case "granted": manager.requestLocation()
        case "denied": answer(.json(["error": "Location is off for Pyinsect", "code": 1]))
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let place = locations.last else { return }
        answer(.json(["lat": place.coordinate.latitude, "lon": place.coordinate.longitude,
                      "accuracy": place.horizontalAccuracy]))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        answer(.json(["error": error.localizedDescription, "code": 2]))
    }
}
