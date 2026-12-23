//
//  TravelTime.swift
//  ArrivalCore
//

import Foundation
import CoreLocation
import MapKit
import ArrivalGTFS

extension Stop {
    public var location: CLLocation? {
        guard let latitude = self.stopLat, let longitude = self.stopLon else {
            return nil
        }
        return CLLocation(latitude: latitude, longitude: longitude)
    }
    /// Distance in a straight line.
    public func miles(from location: CLLocation) -> Double? {
        return self.location.map({ $0.distance(from: location) / 1609.344 })
    }
}

public struct TravelTime: Equatable, Sendable {
    public enum Mode: String, Sendable {
        case walking
        case driving
    }
    public let mode: Mode
    public let duration: TimeInterval
}

/// Works out how long it takes to get to a station, with Apple Maps.
public actor TravelTimeService {
    public static let shared = TravelTimeService()
    
    /// Further than this, driving is assumed.
    static let walkingMiles = 1.2
    
    private struct Estimate {
        let time: TravelTime
        let origin: CLLocation
        let date: Date
    }
    // Maps limits how often it can be asked, so recent answers are kept
    private var estimates: [String: Estimate] = [:]
    
    /// - Returns: nil if there is no route or Maps can't be reached.
    public func time(to station: Stop, from origin: CLLocation) async -> TravelTime? {
        if let recent = self.estimates[station.stopId], recent.date.timeIntervalSinceNow > -5 * 60, recent.origin.distance(from: origin) < 150 {
            return recent.time
        }
        guard let destination = station.location, let miles = station.miles(from: origin) else {
            return nil
        }
        let mode: TravelTime.Mode = miles <= Self.walkingMiles ? .walking : .driving
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        request.transportType = mode == .walking ? .walking : .automobile
        guard let eta = try? await MKDirections(request: request).calculateETA() else {
            return nil
        }
        let time = TravelTime(mode: mode, duration: eta.expectedTravelTime)
        self.estimates[station.stopId] = Estimate(time: time, origin: origin, date: Date())
        return time
    }
}
