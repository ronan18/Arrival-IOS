//
//  LiveAttributes.swift
//  Arrival
//

#if !os(macOS)
import ActivityKit
#endif
import ArrivalLive
import Foundation

// What Live Activities show. The app starts them and the ArrivalWidgets extension draws them, so both include this file.
// The server names these by hand, so renaming anything here breaks updates.

#if !os(macOS)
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
#endif

/// Where tapping a Live Activity or a widget goes.
enum LiveLink {
    static let trip = URL(string: "arrival://trip")!
    static func station(_ id: String, to: String?) -> URL {
        return self.station(id, to: to, tapped: [])
    }
    /// - Parameter tapped: what to count when it's opened.
    static func station(_ id: String, to: String?, tapped: [UsageFeature]) -> URL {
        let query = (to.map({ ["to=\($0)"] }) ?? []) + tapped.map({ "tapped=\($0.rawValue)" })
        return URL(string: "arrival://station/\(id)" + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))) ?? URL(string: "arrival://station")!
    }
    /// The widget that a link is from, and whether it was for a guess.
    static func tapped(_ link: URL) -> [UsageFeature] {
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.filter({ $0.name == "tapped" }).compactMap({ $0.value.flatMap(UsageFeature.init(rawValue:)) }).filter(\.isWidget)
    }
}
