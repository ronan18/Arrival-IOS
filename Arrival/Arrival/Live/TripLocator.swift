//
//  TripLocator.swift
//  Arrival
//

import ArrivalLive
import CoreLocation
import Foundation
import UIKit

/// Follows the location during a trip, also while the app isn't open. iOS shows that in the status bar.
/// It is only compared with where trains are, on this device, except for what `RideSharing` sends about the train.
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
        guard Self.isOn, [.authorizedWhenInUse, .authorizedAlways].contains(self.manager.authorizationStatus) else {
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
    /// Being exact uses more battery, so that is only for when a train is about to leave or just did, and to see how it moves.
    /// - Parameter isRiding: whether someone is on a train.
    func needsAccuracy(_ isNeeded: Bool, isRiding: Bool) {
        self.isExact = isNeeded || (isRiding && RideSharing.isFollowing && !self.isBatteryLow)
        let accuracy = self.isExact ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyKilometer
        if (self.manager.desiredAccuracy != accuracy) {
            self.manager.desiredAccuracy = accuracy
        }
    }
    
    private(set) var isExact = false
    /// From 0 to 1. Nil while it's charging, or if it isn't known.
    var battery: Double? {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        return device.batteryState == .unplugged && device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
    }
    private var isBatteryLow: Bool {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        return ProcessInfo.processInfo.isLowPowerModeEnabled || (device.batteryState == .unplugged && device.batteryLevel >= 0 && device.batteryLevel < 0.2)
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let spots = locations.map({location in
            LiveSpot(place: LivePlace(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude), accuracy: location.horizontalAccuracy, time: Int(location.timestamp.timeIntervalSince1970), speed: location.speed >= 0 ? location.speed : nil)
        })
        Task { @MainActor in
            self.spot = self.isRunning ? spots.last : nil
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
