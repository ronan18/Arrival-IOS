//
//  WidgetSnapshot.swift
//  Arrival
//

import Foundation

/// What iOS knows each widget by. Changing one takes it off people's Home Screens.
enum WidgetKind {
    static let nextTrip = "NextTrip"
    static let tripsAhead = "TripsAhead"
    static let station = "Station"
}

/// Everything the Home Screen and Lock Screen widgets show, worked out ahead of time.
///
/// Widgets get too little memory to load the schedule, so the app leaves this for them. Both include this file.
struct WidgetSnapshot: Codable, Equatable {
    /// A time in the schedule, and how late it was expected to be when this was made.
    struct Time: Codable, Equatable {
        let scheduled: Date
        let delay: TimeInterval
        let isLive: Bool
    }
    struct Journey: Codable, Equatable {
        let departs: Time
        let arrives: Time
        /// Where the first train goes.
        let destination: String
        let color: String?
        let changes: [String]
    }
    /// A trip someone is likely to take.
    struct Trip: Codable, Equatable {
        /// Such as "ROCK".
        let from: String
        let to: String
        let fromName: String
        let toName: String
        /// When they usually leave.
        let usual: Date
        let chance: Double
        /// Whether it is a guess at the way back from another trip.
        var isReturn = false
        /// While it is about time for this trip, it's the one to show.
        let starts: Date
        let ends: Date
        let journeys: [Journey]
    }
    struct Train: Codable, Equatable {
        let destination: String
        let color: String?
        let departs: Time
        /// Such as "Northbound".
        let direction: String?
    }
    struct Station: Codable, Equatable {
        let id: String
        let name: String
        /// Such as "Northbound", if only those trains should be shown. The other ones are here too.
        var direction: String?
        let trains: [Train]
    }
    
    let made: Date
    var trips: [Trip] = []
    var station: Station? = nil
    /// What BART's alerts say.
    var alerts: [String] = []
    
    // MARK: What to show at a time
    
    /// A delay is usually still about the same a while later. After that, the schedule is a better guess.
    private static let delaysLast: TimeInterval = 30 * 60
    private static let liveLasts: TimeInterval = 5 * 60
    private static let alertsLast: TimeInterval = 90 * 60
    
    func time(_ time: Time, at date: Date) -> Date {
        return self.late(time, at: date).map({ time.scheduled + $0 }) ?? time.scheduled
    }
    /// The delay, or nil if it isn't known anymore.
    func late(_ time: Time, at date: Date) -> TimeInterval? {
        return date.timeIntervalSince(self.made) < Self.delaysLast ? time.delay : nil
    }
    func isLive(_ time: Time, at date: Date) -> Bool {
        return time.isLive && date.timeIntervalSince(self.made) < Self.liveLasts
    }
    func alerts(at date: Date) -> [String] {
        return date.timeIntervalSince(self.made) < Self.alertsLast ? self.alerts : []
    }
    func journeys(of trip: Trip, at date: Date) -> [Journey] {
        return trip.journeys.filter({ self.time($0.departs, at: date) > date })
    }
    func trains(at date: Date) -> [Train] {
        let direction = self.station?.direction
        return (self.station?.trains ?? []).filter({ (direction == nil || $0.direction == direction) && self.time($0.departs, at: date) > date }).sorted(by: { self.time($0.departs, at: date) < self.time($1.departs, at: date) })
    }
    /// The trips that are still ahead, with the one to recommend first: the likeliest around now, or else the next one.
    func trips(at date: Date) -> [Trip] {
        var ahead = self.trips.filter({ $0.ends > date && !self.journeys(of: $0, at: date).isEmpty })
        let now = ahead.filter({ $0.starts <= date })
        if let best = now.max(by: { ($0.chance, $1.usual) < ($1.chance, $0.usual) }), let index = ahead.firstIndex(of: best) {
            ahead.insert(ahead.remove(at: index), at: 0)
        }
        return ahead
    }
    /// The journeys that make sense for a trip: the next ones once it's time, or else the ones around when they usually leave.
    func suggested(for trip: Trip, at date: Date) -> [Journey] {
        let left = self.journeys(of: trip, at: date)
        let around = left.filter({ self.time($0.departs, at: date) >= trip.usual - 5 * 60 })
        return trip.starts > date && !around.isEmpty ? around : left
    }
    
    /// When what widgets show changes, starting with `date`.
    func changes(from date: Date, atMost count: Int = 80) -> [Date] {
        let departures = (self.trips.flatMap({ $0.journeys.map(\.departs) }) + (self.station?.trains ?? []).map(\.departs)).flatMap({ [$0.scheduled, $0.scheduled + $0.delay] })
        // A countdown starts an hour before, and ends with "now"
        var times = departures.flatMap({ [$0 - 60 * 60, $0 - 60, $0] })
        times += self.trips.flatMap({ [$0.starts, $0.ends] })
        times += [Self.liveLasts, Self.delaysLast, Self.alertsLast].map({ self.made + $0 })
        // Then "Tomorrow" is today
        times += (1...4).compactMap({ Self.calendar.date(byAdding: .day, value: $0, to: Self.calendar.startOfDay(for: date)) })
        let minutes = Set(times.filter({ $0 > date }).map({ ($0.timeIntervalSince1970 / 60).rounded(.up) * 60 }))
        return [date] + minutes.sorted().prefix(count).map({ Date(timeIntervalSince1970: $0) })
    }
    
    // MARK: Words
    
    /// Every time in Arrival is BART's own.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()
    /// Such as "Tomorrow" or "Friday", or nil for today.
    static func day(of time: Date, at date: Date) -> String? {
        let days = Self.calendar.dateComponents([.day], from: Self.calendar.startOfDay(for: date), to: Self.calendar.startOfDay(for: time)).day ?? 0
        switch days {
        case ...0:
            return nil
        case 1:
            return "Tomorrow"
        default:
            return Self.weekday(time, .wide)
        }
    }
    /// Such as "Fri", or nil for today. For where there is hardly any room.
    static func shortDay(of time: Date, at date: Date) -> String? {
        return Self.day(of: time, at: date).map({_ in Self.weekday(time, .abbreviated) })
    }
    private static func weekday(_ time: Date, _ width: Date.FormatStyle.Symbol.Weekday) -> String {
        var style = Date.FormatStyle.dateTime.weekday(width)
        style.locale = Locale(identifier: "en_US")
        style.timeZone = Self.calendar.timeZone
        return time.formatted(style)
    }
    
    // MARK: Where it is kept
    
    /// Each station also has one with only its trains, so that someone can pick any of them without opening the app.
    private static func file(station: String?) -> URL? {
        return WidgetStations.directory?.appendingPathComponent(station.map({ "station-\($0).json" }) ?? "trips.json")
    }
    /// Nil if the app hasn't made one yet.
    static func saved(station: String? = nil) -> WidgetSnapshot? {
        return Self.file(station: station).flatMap({ try? Data(contentsOf: $0) }).flatMap({ try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) })
    }
    func save(station: String? = nil) throws {
        try WidgetStations.write(self, to: Self.file(station: station))
    }
}
