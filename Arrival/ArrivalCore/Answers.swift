//
//  Answers.swift
//  ArrivalCore
//

import Foundation
import CoreLocation
import ArrivalGTFS
import ArrivalLive

// Answers questions outside the app's own screens, such as ones asked with Siri.

/// What people call BART's lines. Its schedule names them "Yellow-S" and so on.
public enum BARTLine: String, CaseIterable, Sendable {
    case yellow, orange, green, red, blue, beige
    public init?(_ route: Route) {
        guard let name = route.routeShortName?.lowercased(), let line = Self.allCases.first(where: { name.hasPrefix($0.rawValue) }) else {
            return nil
        }
        self = line
    }
}

/// A train leaving a station.
public struct Departure: Identifiable, Sendable {
    /// Made of the stop and the day, because BART uses the same trips every day.
    public let id: String
    public let stationId: String
    public let destination: String
    public let routeColor: String?
    /// Including any delay.
    public let time: Date
    /// Whether BART is predicting it right now, rather than it only being in the schedule.
    public let isLive: Bool
    /// Nil for a bus bridge.
    public var line: BARTLine? = nil
    /// How much of `time` is a delay.
    public var delay: TimeInterval = 0
    public var direction: TrainDirection? = nil
}

/// A way to get from one station to another.
public struct Journey: Identifiable, Sendable {
    public var id: Date { self.departs }
    public let from: String
    public let to: String
    public let departs: Date
    public let arrives: Date
    /// Where the first train goes.
    public let destination: String
    public let routeColor: String?
    /// The stations to change trains at.
    public let changes: [String]
    public let isLive: Bool
    /// How much of `departs` and `arrives` is a delay.
    public var departureDelay: TimeInterval = 0
    public var arrivalDelay: TimeInterval = 0
}

public enum AnswerError: Error {
    /// There is no schedule on this device, and it couldn't be downloaded.
    case noSchedule
}

/// Why the schedule on this device has no trains for a time.
public enum ScheduleProblem: Equatable {
    /// It is over, and the new one couldn't be downloaded.
    case ended(Date)
    /// It is over, and BART doesn't have a new one yet.
    case notReplaced(Date)
    /// It is still good, but doesn't go that far ahead.
    case tooFarAhead(Date)
}

public extension ArrivalDataManager {
    /// Finds out why there are no trains. If the schedule is over, this tries to get the new one first, but doesn't keep
    /// anyone waiting if that is slow.
    /// - Parameter time: when there should be trains.
    /// - Returns: nil if the schedule isn't the reason, or isn't anymore. Then it is worth looking again.
    func scheduleProblem(at time: Date, now: Date = .now, atMost seconds: TimeInterval = 10) async -> ScheduleProblem? {
        guard let saved = await self.scheduleSummary()?.status else {
            return nil
        }
        let current = saved.current, last = saved.next ?? current
        guard current.hasEnded(at: now) || last.hasEnded(at: max(time, now)) else {
            return nil
        }
        guard current.hasEnded(at: now) else {
            return .tooFarAhead(last.lastDay)
        }
        let started = Date.now
        let update = Task {
            _ = try? await self.checkForUpdates(force: true, onStage: {_ in})
        }
        await Self.wait(for: update, atMost: seconds)
        guard let status = await self.scheduleSummary()?.status, status.current.hasEnded(at: now) else {
            return nil
        }
        // Only when BART really answered
        return (status.lastChecked ?? .distantPast) >= started ? .notReplaced(status.current.lastDay) : .ended(status.current.lastDay)
    }
    /// Gets stations ready, and trains as soon as they are asked for. The app doesn't have to be open, or have been
    /// opened before.
    func prepare(near location: CLLocation? = nil) async throws {
        _ = await self.loadBoard(for: { StationOrder.start($0, near: location) })
        let loading = Task {
            await self.loadData()
        }
        if (self.stations.all.isEmpty) {
            await loading.value
        }
        if (self.stations.all.isEmpty) {
            _ = try? await self.checkForUpdates(onStage: {_ in})
        }
        guard !self.stations.all.isEmpty else {
            throw AnswerError.noSchedule
        }
    }
    /// Gets BART's predictions, but doesn't keep anyone waiting if that is slow. The schedule is still there.
    func prepareRealtime(atMost seconds: TimeInterval = 4) async {
        await self.useSavedRealtime()
        let update = Task {
            await self.updateRealtime()
        }
        await Self.wait(for: update, atMost: seconds)
    }
    /// Waits for something to finish, but not for long. It goes on after that.
    private static func wait(for update: Task<Void, Never>, atMost seconds: TimeInterval) async {
        let first = FirstOnly()
        await withCheckedContinuation({(continuation: CheckedContinuation<Void, Never>) in
            Task {
                await update.value
                if (first.isFirst()) {
                    continuation.resume()
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if (first.isFirst()) {
                    continuation.resume()
                }
            }
        })
    }
    
    /// The next trains at a station.
    /// - Parameter toward: only trains that also stop here afterwards.
    /// - Parameter direction: only trains in this direction.
    /// - Parameter line: only trains on this line.
    func departures(from station: Stop, toward: Stop? = nil, direction: TrainDirection? = nil, line: BARTLine? = nil, at date: Date = .now) async -> [Departure] {
        var departures: [Departure] = []
        for arrival in await self.trains(from: station, at: date) {
            guard case .train(let train) = arrival.type, direction == nil || train.trainDirection == direction, line == nil || BARTLine(train.route) == line else {
                continue
            }
            if let toward = toward {
                let isOnTheWay = await self.stopTimes(for: train.stopTime.tripId).contains(where: { $0.stopId == toward.stopId && $0.stopSequence > train.stopTime.stopSequence })
                guard isOnTheWay else {
                    continue
                }
            }
            departures.append(self.departure(of: train))
        }
        return departures.sorted(by: { $0.time < $1.time })
    }
    private func departure(of train: Train) -> Departure {
        let day = train.stopTime.serviceDay ?? .now
        return Departure(id: Self.departureId(train.stopTime.id, on: day), stationId: train.stopTime.stopId, destination: train.direction, routeColor: train.route.routeColor, time: Date(bartTime: train.stopTime.departureTime, on: day) + (train.stopTime.departureDelay ?? 0), isLive: train.stopTime.departureDelay != nil && self.isRealtimeLive, line: BARTLine(train.route), delay: train.stopTime.departureDelay ?? 0, direction: train.trainDirection)
    }
    
    static func departureId(_ stopTimeId: String, on day: Date) -> String {
        return "\(stopTimeId)|\(Int(day.timeIntervalSince1970))"
    }
    private static func parts(of departureId: String) -> (stopTimeId: String, day: Date)? {
        guard let separator = departureId.lastIndex(of: "|"), let day = TimeInterval(departureId[departureId.index(after: separator)...]) else {
            return nil
        }
        return (String(departureId[..<separator]), Date(timeIntervalSince1970: day))
    }
    /// Finds a train again by its `Departure.id`.
    func departure(id: String) async -> Departure? {
        guard let (stopTimeId, day) = Self.parts(of: id) else {
            return nil
        }
        await self.loadTrains(on: day)
        guard let stopTime = await self.stopTime(by: stopTimeId), let trip = await self.trip(tripId: stopTime.tripId), let route = await self.route(id: trip.routeId) else {
            return nil
        }
        let delay = self.expectedDelay(of: stopTimeId, trip: stopTime.tripId, on: day)
        return Departure(id: id, stationId: stopTime.stopId, destination: trip.destination, routeColor: route.routeColor, time: Date(bartTime: stopTime.departureTime, on: day) + (delay?.departure ?? 0), isLive: delay != nil && self.isRealtimeLive, line: BARTLine(route), delay: delay?.departure ?? 0)
    }
    /// When a train gets to a station, or nil if it doesn't stop there after the station it was found at.
    func arrival(ofDeparture id: String, at station: Stop) async -> Date? {
        guard let (stopTimeId, day) = Self.parts(of: id) else {
            return nil
        }
        await self.loadTrains(on: day)
        guard let start = await self.stopTime(by: stopTimeId), let stop = await self.stopTimes(for: start.tripId).first(where: { $0.stopId == station.stopId && $0.stopSequence > start.stopSequence }) else {
            return nil
        }
        // A delay lasts until BART says otherwise
        let delay = self.expectedDelay(of: stop.id, trip: stop.tripId, on: day)?.arrival ?? self.delay(of: stopTimeId, on: day)?.departure ?? 0
        return Date(bartTime: stop.arrivalTime, on: day) + delay
    }
    
    /// Ways to make a trip, best first.
    func journeys(from: Stop, to: Stop, time: TripTime, count: Int = 5) async -> [Journey] {
        var journeys: [Journey] = []
        for arrival in await self.tripPlans(from: from, to: to, time: time, count: count) {
            guard case .tripPlan(let plan) = arrival.type, let first = plan.connections.first, let last = plan.connections.last, first.expectedStartTime.timeIntervalSinceNow > -30 else {
                continue
            }
            let changes = plan.steps.compactMap({step -> String? in
                guard case .tranfer(let transfer) = step else {
                    return nil
                }
                return self.stations.byStopID(transfer.station)?.shortName
            })
            journeys.append(Journey(from: from.shortName, to: to.shortName, departs: first.expectedStartTime, arrives: last.expectedEndTime, destination: await self.trip(tripId: first.tripId)?.destination ?? "", routeColor: self.routeColor(id: first.routeId), changes: changes, isLive: self.delay(of: first.startStopTimeId, on: first.serviceDay) != nil && self.isRealtimeLive, departureDelay: first.startDelay, arrivalDelay: last.endDelay))
        }
        // To arrive by a time, the one that leaves last means the least waiting around
        return time.type == .arrive ? journeys.reversed() : journeys
    }
}

/// Lets only the first of several tasks do something.
private final class FirstOnly: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false
    func isFirst() -> Bool {
        return self.lock.withLock {
            defer { self.isDone = true }
            return !self.isDone
        }
    }
}

/// Puts answers into words, short enough to listen to.
public enum SpokenAnswer {
    /// Why there are no trains, for when that is because of the schedule.
    public static func problem(_ problem: ScheduleProblem) -> String {
        switch problem {
        case .ended(let day):
            return "The BART schedule on this device ended \(Self.format(day, "MMMM d")), and I couldn't download the new one. Check your connection and try again."
        case .notReplaced(let day):
            return "The BART schedule on this device ended \(Self.format(day, "MMMM d")), and BART doesn't have a new one yet."
        case .tooFarAhead(let day):
            return "The BART schedule on this device only goes through \(Self.format(day, "MMMM d"))."
        }
    }
    /// - Parameter direction: what was asked for, along with the line. Said again, so that it's clear what this is about.
    public static func departures(_ departures: [Departure], from station: String, toward: String? = nil, direction: TrainDirection? = nil, line: BARTLine? = nil, now: Date = .now) -> String {
        let next = departures.prefix(3)
        // For example "southbound yellow line train"
        let train = [direction.map({ $0 == .north ? "northbound" : "southbound" }), line.map({ "\($0.rawValue) line" }), "train"].compactMap({ $0 }).joined(separator: " ")
        guard let first = next.first else {
            return toward.map({ "There are no direct \(train)s from \(station) to \($0) coming up." }) ?? "There are no \(train)s from \(station) coming up."
        }
        var answer: String
        if let toward = toward {
            answer = "The next \(train) from \(station) to \(toward) leaves \(Self.when(first.time, now: now))"
            if (next.count > 1) {
                answer += ", then \(Self.list(next.dropFirst().map({ Self.when($0.time, now: now) })))"
            }
        } else {
            answer = "The next \(train) from \(station) is to \(first.destination), leaving \(Self.when(first.time, now: now))"
            if (next.count > 1) {
                answer += ". After that, \(Self.list(next.dropFirst().map({ "\($0.destination) \(Self.when($0.time, now: now))" })))"
            }
        }
        answer += "."
        if (!next.contains(where: { $0.isLive })) {
            answer += " That's from the schedule, not live."
        }
        return answer
    }
    public static func journey(_ journey: Journey?, from: String, to: String, now: Date = .now) -> String {
        guard let journey = journey else {
            return "I couldn't find a trip from \(from) to \(to) for that time."
        }
        let leaves = journey.departs.timeIntervalSince(now) < 60 ? "now" : Self.time(journey.departs, now: now)
        var answer = "Leave \(from) \(leaves) on the \(journey.destination) train to get to \(to) \(Self.time(journey.arrives, now: journey.departs))."
        if (!journey.changes.isEmpty) {
            answer += " Change trains at \(Self.list(journey.changes))."
        }
        return answer
    }
    /// How a trip that someone is on is going: what to do next, and when they get there.
    public static func trip(_ plan: LiveTripPlan, _ status: LiveTripStatus, now: Date = .now) -> String {
        func date(_ time: Int) -> Date {
            return Date(timeIntervalSince1970: TimeInterval(time))
        }
        let leg = plan.legs[status.leg]
        guard status.phase != .arrived else {
            return "You're at \(plan.to.name)."
        }
        var answer: String
        switch status.problem {
        case .canceled:
            answer = "A train on your trip was canceled. "
        case .skipped:
            answer = "A train on your trip is skipping a stop you need. "
        case .missed:
            answer = "You may miss your next train. "
        case nil:
            answer = ""
        }
        if (status.phase == .riding) {
            let change = status.connection.map({ " and change to the \($0.destination) train\($0.isSamePlatform == true ? " on the same platform" : $0.platform.map({ " on platform \($0)" }) ?? "")" }) ?? ""
            if (status.stopsLeft <= 1) {
                answer += "Your next stop is \(leg.to.name). Get off there\(change)."
            } else {
                answer += "Your next stop is \(status.nextStop ?? leg.to.name). Get off at \(leg.to.name) in \(status.stopsLeft) stops\(change)."
            }
        } else {
            answer += "\(status.phase == .changing ? "Change to" : "Take") the \(leg.destination) train at \(leg.from.name)\(status.platform.map({ ", platform \($0)" }) ?? ""), leaving \(Self.when(date(status.departs), now: now))."
        }
        return answer + " You get to \(plan.to.name) \(Self.time(date(status.finishes), now: now))."
    }
    public static func arrival(_ date: Date?, of destination: String, at station: String, now: Date = .now) -> String {
        guard let date = date else {
            return "The \(destination) train doesn't stop at \(station) after this."
        }
        return "The \(destination) train gets to \(station) \(Self.time(date, now: now))."
    }
    /// - Parameter isCurrent: false when BART couldn't be reached and these are from earlier.
    public static func alerts(_ alerts: [BARTAlert], isCurrent: Bool = true) -> String {
        let start = isCurrent ? "" : "I couldn't check for new alerts. Earlier, "
        guard !alerts.isEmpty else {
            return isCurrent ? "BART isn't reporting any delays." : start + "BART wasn't reporting any delays."
        }
        let texts = alerts.map({ $0.text }).joined(separator: " ")
        if (alerts.count == 1) {
            return isCurrent ? texts : start + "BART said: " + texts
        }
        return start + "BART \(isCurrent ? "has" : "had") \(alerts.count) alerts. " + texts
    }
    
    /// For example "now", "in 5 minutes" or "at 5:12 AM".
    static func when(_ date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval >= 60 else {
            return "now"
        }
        // The same limit as on the train cards
        guard interval < 100 * 60 else {
            return Self.time(date, now: now)
        }
        let minutes = Int(interval / 60)
        return "in \(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }
    /// For example "at 5:12 AM", or "on Wednesday at 5:12 AM" if that isn't the same day.
    private static func time(_ date: Date, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.timeZone
        let time = "at \(Self.format(date, "h:mm a"))"
        return calendar.isDate(date, inSameDayAs: now) ? time : "on \(Self.format(date, "EEEE")) \(time)"
    }
    /// Every time in Arrival is BART's own.
    private static let timeZone = TimeZone(identifier: "America/Los_Angeles")!
    private static func format(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Self.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
    private static func list(_ items: [String]) -> String {
        guard items.count > 1, let last = items.last else {
            return items.first ?? ""
        }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }
}
