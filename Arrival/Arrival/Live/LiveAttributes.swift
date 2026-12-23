//
//  LiveAttributes.swift
//  Arrival
//

import ActivityKit
import ArrivalLive
import Foundation

// What Live Activities show. The app starts them and the ArrivalWidgets extension draws them, so both include this file.
// The server names these by hand, so renaming anything here breaks updates.

/// A trip. Only what stays the same: the rest is in its status.
struct TripAttributes: ActivityAttributes, Hashable {
    typealias ContentState = LiveTripStatus
    struct Leg: Codable, Hashable {
        let destination: String
        let color: String?
        let from: String
        let to: String
    }
    let legs: [Leg]
    
    init(_ plan: LiveTripPlan) {
        self.legs = plan.legs.map({ Leg(destination: $0.destination, color: $0.color, from: $0.from.name, to: $0.to.name) })
    }
    var destination: String {
        return self.legs.last?.to ?? ""
    }
    func leg(of status: LiveTripStatus) -> Leg? {
        return self.legs.indices.contains(status.leg) ? self.legs[status.leg] : nil
    }
}

/// The next trains at a station.
struct StationAttributes: ActivityAttributes, Hashable {
    typealias ContentState = LiveStationStatus
    /// Such as "ROCK".
    let station: String
    let name: String
    let direction: LiveDirection?
    /// Where someone is going, if they chose that, and the trains their trips start with. Only those are shown.
    var to: String? = nil
    var toName: String? = nil
    var trains: [String]? = nil
    
    /// What it only shows some of the trains for, such as "Northbound" or "to Fruitvale".
    var filter: String? {
        if let name = self.toName {
            return "to \(name)"
        }
        return self.direction.map({ $0 == .north ? "Northbound" : "Southbound" })
    }
}

/// Where tapping a Live Activity goes.
enum LiveLink {
    static let trip = URL(string: "arrival://trip")!
    static func station(_ id: String, to: String?) -> URL {
        return URL(string: "arrival://station/\(id)" + (to.map({ "?to=\($0)" }) ?? "")) ?? URL(string: "arrival://station")!
    }
}
