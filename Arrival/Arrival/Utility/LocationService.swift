//
//  LocationService.swift
//  Arrival
//

import Foundation
import CoreLocation

/// Gets the current location when it is asked for, rather than following it all the time.
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onUpdate: (CLLocation) -> () = {_ in}
    
    override init() {
        super.init()
        self.manager.delegate = self
        self.manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    
    /// Where the device was last known to be, available right away.
    var lastKnown: CLLocation? {
        return self.manager.location
    }
    
    /// - Parameter askPermission: whether to ask for access if that hasn't been done yet.
    func refresh(askPermission: Bool) {
        switch self.manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            self.manager.requestLocation()
        case .notDetermined:
            if (askPermission) {
                self.manager.requestWhenInUseAuthorization()
            }
        default:
            return
        }
    }
    
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refresh(askPermission: false)
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            return
        }
        Task { @MainActor in
            self.onUpdate(location)
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("error getting location", error)
    }
}
