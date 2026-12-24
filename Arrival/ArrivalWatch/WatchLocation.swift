//
//  WatchLocation.swift
//  ArrivalWatch
//

import ArrivalLive
import CoreLocation

/// Finds out where the watch is, only when it is asked to.
@MainActor
final class WatchLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onPlace: (LivePlace) -> () = {_ in}
    
    override init() {
        super.init()
        self.manager.delegate = self
        self.manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    var isDenied: Bool {
        return [.denied, .restricted].contains(self.manager.authorizationStatus)
    }
    /// Asks for permission the first time.
    func refresh() {
        switch self.manager.authorizationStatus {
        case .notDetermined:
            self.manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            self.manager.requestLocation()
        default:
            return
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            // Never asks here, or it would do so as soon as the app opens
            if (self.manager.authorizationStatus != .notDetermined) {
                self.refresh()
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let place = locations.last.map({ LivePlace(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }) else {
            return
        }
        Task { @MainActor in
            self.onPlace(place)
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // The phone's station has to do, and it's tried again soon
        print("error getting location", error)
    }
}
