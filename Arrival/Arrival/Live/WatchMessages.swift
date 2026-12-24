//
//  WatchMessages.swift
//  Arrival
//

import ArrivalLive
import Foundation

// What the phone and the watch tell each other. The app and ArrivalWatch both include this file, and the two can be different
// versions for a while, so anything new here has to be optional.

/// The trip someone is on, with everything to follow it without the phone.
struct WatchTrip: Codable, Equatable {
    /// When it was started, which tells it apart from other trips.
    let id: Int
    var plan: LiveTripPlan
    var trains: [LiveTrain?]
    /// The train that goes by where the phone is, and until when that is better than what the server says. Nil from an older version, or without
    /// a location.
    struct Located: Codable, Equatable {
        let leg: Int
        let until: Int
    }
    var located: Located? = nil
    
    func status(at now: Int) -> LiveTripStatus {
        return self.plan.status(trains: self.trains, at: now)
    }
    /// The same trip with newer predictions, for trains in the same order.
    func updated(with latest: [LiveTrain?], at now: Int) -> WatchTrip {
        guard latest.count == self.plan.legs.count else {
            return self
        }
        var trip = self
        var trains = self.plan.updating(self.trains, with: latest)
        if let located = self.located, now < located.until, self.trains.indices.contains(located.leg), let known = self.trains[located.leg] {
            trains[located.leg] = latest[located.leg].map({ known.keepingTimes(with: $0) }) ?? known
        }
        trip.trains = self.plan.remembering(trains, at: now)
        return trip
    }
}

/// Something that the phone told someone about their trip.
struct WatchNotice: Codable, Equatable {
    let title: String
    let body: String
    let time: Double
}

struct WatchStation: Codable, Equatable, Identifiable {
    /// Such as "ROCK".
    let id: String
    let name: String
    let place: LivePlace
}

/// How things are on the phone.
struct WatchState: Codable, Equatable {
    /// When this was put together, so that an older one never replaces a newer one.
    let made: Double
    var trip: WatchTrip?
    var notice: WatchNotice?
    var stations: [WatchStation]
    /// The station that the phone is at or shows.
    var station: String?
    /// The kind of copy the phone's app is, which the server wants to know.
    var channel: UsageChannel?
    
    func isNewer(than other: WatchState?) -> Bool {
        return other.map({ self.made > $0.made }) ?? true
    }
}

/// Says whether someone got on a train.
struct WatchAnswer: Codable, Equatable {
    let trip: Int
    /// The train it is about, by its place in the trip and BART's number for it.
    let leg: Int
    let train: String
    let isOnTrain: Bool
    let time: Double
    
    /// It can take a while to get to the phone, and the trip may have moved on.
    private static let lasts: Double = 10 * 60
    func isStillGood(for trip: WatchTrip, at now: Double) -> Bool {
        let status = trip.status(at: Int(now))
        return self.trip == trip.id && status.phase != .arrived && status.leg == self.leg && trip.plan.legs[self.leg].trip == self.train && now - self.time < Self.lasts
    }
}

enum WatchRequest: Codable, Equatable {
    case state
    case board(station: String)
    case answer(WatchAnswer)
    case end(trip: Int)
}

struct WatchReply: Codable, Equatable {
    var state: WatchState? = nil
    var board: LiveStationBoard? = nil
}

/// Watch Connectivity only takes dictionaries.
enum WatchCoding {
    private static let key = "arrival"
    static func pack(_ value: some Encodable) -> [String: Any] {
        return (try? JSONEncoder().encode(value)).map({ [Self.key: $0] }) ?? [:]
    }
    static func unpack<Value: Decodable>(_ type: Value.Type, from message: [String: Any]) -> Value? {
        return (message[Self.key] as? Data).flatMap({ try? JSONDecoder().decode(type, from: $0) })
    }
}
