//
//  TripLocator.swift
//  Arrival
//

import ArrivalLive
import CoreLocation
import Foundation

/// Follows the location during a trip, also while the app isn't open. iOS shows that in the status bar.
/// It is only compared with where trains are, on this device, unless someone who tests Arrival turns on `RideSharing`.
@MainActor
final class TripLocator: NSObject, CLLocationManagerDelegate {
    /// The setting to turn this off.
    static let key = "followTripLocation"
    static var isOn: Bool {
        return UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }
    private let manager = CLLocationManager()
    private(set) var isRunning = false
    private(set) var spot: LiveSpot? = nil
    /// Gets every location, for `RideSharing`.
    var onSpots: ([LiveSpot]) -> () = {_ in}
    
    override init() {
        super.init()
        self.manager.delegate = self
        self.manager.activityType = .otherNavigation
        self.manager.pausesLocationUpdatesAutomatically = false
    }
    
    /// Only works while the app is open, but then carries on when it isn't. Never asks for permission.
    func start() {
        guard Self.isOn || RideSharing.isOn, [.authorizedWhenInUse, .authorizedAlways].contains(self.manager.authorizationStatus) else {
            self.stop()
            return
        }
        guard !self.isRunning else {
            return
        }
        self.isRunning = true
        self.manager.allowsBackgroundLocationUpdates = true
        self.manager.startUpdatingLocation()
    }
    func stop() {
        guard self.isRunning else {
            return
        }
        self.isRunning = false
        self.spot = nil
        self.manager.stopUpdatingLocation()
        self.manager.allowsBackgroundLocationUpdates = false
    }
    /// Being exact uses more battery, so that is only for when a train is about to leave or just did.
    func needsAccuracy(_ isNeeded: Bool) {
        let accuracy = isNeeded || RideSharing.isOn ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyKilometer
        if (self.manager.desiredAccuracy != accuracy) {
            self.manager.desiredAccuracy = accuracy
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let spots = locations.map({location in
            LiveSpot(place: LivePlace(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude), accuracy: location.horizontalAccuracy, time: Int(location.timestamp.timeIntervalSince1970))
        })
        Task { @MainActor in
            self.spot = self.isRunning && Self.isOn ? spots.last : nil
            if (self.isRunning) {
                self.onSpots(spots)
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // It keeps trying by itself
        print("error following location", error)
    }
}
