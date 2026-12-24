//
//  LocationService.swift
//  Arrival
//

import Foundation
import CoreLocation

enum LocationAccess {
    case notAsked
    /// Turned off for Arrival, or for the whole device.
    case denied
    case allowed
}

/// Gets the current location when it is asked for, rather than following it all the time.
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onUpdate: (CLLocation) -> () = {_ in}
    var onFailure: () -> () = {}
    var onAccessChange: (LocationAccess) -> () = {_ in}
    
    override init() {
        super.init()
        self.manager.delegate = self
        self.manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    
    /// Where the device was last known to be, available right away.
    var lastKnown: CLLocation? {
        return self.manager.location
    }
    
    var access: LocationAccess {
        switch self.manager.authorizationStatus {
        case .authorizedAlways:
            return .allowed
        #if !os(macOS)
        case .authorizedWhenInUse:
            return .allowed
        #endif
        case .notDetermined:
            return .notAsked
        default:
            return .denied
        }
    }
    /// How many times in a row the location couldn't be found
    private var failures = 0
    private var waiting: [CheckedContinuation<CLLocation?, Never>] = []
    
    /// Where the device is, for when there is no screen to update later. Nil if that isn't allowed or takes too long.
    func current(atMost seconds: TimeInterval = 5) async -> CLLocation? {
        guard self.access == .allowed else {
            return nil
        }
        if let lastKnown = self.lastKnown, lastKnown.timestamp.timeIntervalSinceNow > -2 * 60 {
            return lastKnown
        }
        return await withCheckedContinuation({continuation in
            self.waiting.append(continuation)
            self.refresh()
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                self.finish(nil)
            }
        })
    }
    private func finish(_ location: CLLocation?) {
        let waiting = self.waiting
        self.waiting = []
        waiting.forEach({ $0.resume(returning: location) })
    }
    /// Gets the location if that is allowed. Never asks for permission.
    func refresh() {
        if (self.access == .allowed) {
            self.manager.requestLocation()
        }
    }
    /// Has iOS ask for permission, which it only does once.
    func askPermission() {
        self.manager.requestWhenInUseAuthorization()
    }
    
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.onAccessChange(self.access)
            self.refresh()
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            return
        }
        Task { @MainActor in
            self.failures = 0
            self.finish(location)
            self.onUpdate(location)
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("error getting location", error)
        Task { @MainActor in
            // It often works a moment later, such as right after access was allowed
            guard self.failures >= 2 || self.access != .allowed else {
                self.failures += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.refresh()
                return
            }
            self.failures = 0
            self.finish(nil)
            self.onFailure()
        }
    }
}
