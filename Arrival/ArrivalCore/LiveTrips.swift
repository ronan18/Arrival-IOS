//
//  LiveTrips.swift
//  ArrivalCore
//

import Foundation
import ArrivalGTFS
import ArrivalLive

// Turns trips and trains into what Live Activities and the server that updates them use.

/// A train to take instead of the planned one.
public struct TripChoice {
    public let run: LiveRun
    /// When it gets someone to where they're going.
    public let arrives: Date
    /// How late that is.
    public let delay: TimeInterval
    /// Where to change trains on the way.
    public let changes: [String]
}

public extension ArrivalDataManager {
    /// A trip with every stop on the way. Nil if it isn't in the schedule anymore.
    func livePlan(for trip: TripPlan) async -> LiveTripPlan? {
        var legs: [LiveTripPlan.Leg] = []
        var isConnector = false
        for step in trip.steps {
            switch step {
            case .tranfer(let transfer):
                isConnector = transfer.isConnector
            case .ride(let ride):
                guard let leg = await self.leg(trip: ride.trip, on: ride.serviceDay, from: ride.startStopTime, to: ride.endStopTime, isConnector: isConnector) else {
                    return nil
                }
                legs.append(leg)
                isConnector = false
            }
        }
        return LiveTripPlan(legs: await self.findingTimed(legs))
    }
    /// Marks the trains that BART schedules to meet the one before.
    private func findingTimed(_ legs: [LiveTripPlan.Leg]) async -> [LiveTripPlan.Leg] {
        var legs = legs
        for index in legs.indices.dropFirst() {
            legs[index].isTimed = await self.isTimed(from: legs[index - 1], to: legs[index])
        }
        return legs
    }
    /// BART lists 0 minutes to change between the lines that can meet. Not all of their trains do, so they have to be close too.
    private func isTimed(from before: LiveTripPlan.Leg, to next: LiveTripPlan.Leg) async -> Bool {
        guard (0...3 * 60).contains(next.from.departs - before.to.arrives), let schedule = await self.wholeSchedule(), let from = schedule.db.trips.byTripID(before.trip), let to = schedule.db.trips.byTripID(next.trip), let off = schedule.db.stopTimes.byTripID(before.trip)?.first(where: { $0.stopSequence == before.to.sequence })?.platformId, let on = schedule.db.stopTimes.byTripID(next.trip)?.first(where: { $0.stopSequence == next.from.sequence })?.platformId else {
            return false
        }
        return schedule.db.transfers.all.contains(where: { $0.minTransferTime == 0 && $0.transferType != .transferNotPossible && $0.fromPlatformId == off && $0.toPlatformId == on && $0.fromRouteID == from.routeId && $0.toRouteID == to.routeId })
    }
    /// A trip on one train, from a station to another one that it goes to. Nil if it doesn't, or was canceled.
    func tripPlan(aboard trip: String, on day: Date, from station: String, to destination: String) async -> TripPlan? {
        guard let day = Self.day(day.bartServiceDay), let schedule = await self.wholeSchedule(until: day), let connections = await schedule.findPath(aboard: trip, on: day, from: station, to: destination, realtime: self.recentRealtime, extraTimeToChange: self.extraTimeToChange), !connections.isEmpty, connections.allSatisfy({ $0.tripId == trip }) else {
            return nil
        }
        return TripPlan(connections: connections)
    }
    /// What BART is predicting for each train of a trip.
    func liveTrains(for plan: LiveTripPlan) -> [LiveTrain?] {
        return plan.legs.map({leg in
            let day = Date(timeIntervalSince1970: TimeInterval(leg.from.departs))
            guard let isCanceled = self.isCanceled(tripId: leg.trip, on: day) else {
                return nil
            }
            var stops: [String: LiveTrain.Stop] = [:]
            for (index, stop) in leg.stops.enumerated() {
                let id = leg.trip + stop.station + String(stop.sequence)
                // What BART says about Pittsburg/Bay Point is for the train that goes on from there. The one from Antioch has the same
                // trip, but can be late without it, so this goes by how late it is at the stop before. The server does the same
                if (index > 0 && index == leg.stops.count - 1 && !TripPlan.connectorStations.contains(stop.station) && TripPlan.connectorStations.contains(leg.stops[index - 1].station)) {
                    continue
                }
                if let delay = self.delay(of: id, on: day) {
                    // Where a train turns around, it arrives at the stop before this one. No other train has one at the same station
                    let arrival = self.delay(of: leg.trip + stop.station + String(stop.sequence - 1), on: day) ?? delay
                    stops[stop.station] = .init(arrives: stop.arrives + Int(arrival.arrival), departs: stop.departs + Int(delay.departure), isLive: self.isRealtimeLive, platform: self.platform(of: id).flatMap(LiveNames.platform))
                } else if (self.isSkipped(stopTimeId: id, on: day)) {
                    stops[stop.station] = .init(isSkipped: true)
                } else if (index == 0), let delay = self.expectedDelay(of: id, trip: leg.trip, on: day) {
                    // The stops after this one go by it, but the ones before aren't part of the trip
                    stops[stop.station] = .init(arrives: stop.arrives, departs: stop.departs, late: Int(delay.departure), isLive: self.isRealtimeLive)
                }
            }
            return LiveTrain(stops: stops, isCanceled: isCanceled, asOf: self.recentRealtime.map({ Int($0.day.timeIntervalSince1970) }))
        })
    }
    /// The same train without what phones on it say, neither someone's own nor other people's.
    func withoutRides(_ train: LiveTrain?, on leg: LiveTripPlan.Leg) -> LiveTrain? {
        let delays = self.withoutRides
        guard var train = train, !delays.isEmpty else {
            return train
        }
        for stop in leg.stops {
            let id = leg.trip + stop.station + String(stop.sequence)
            // One that it has left is remembered the way it was
            guard let delay = delays[id], let known = train.stops[stop.station], !known.hasLeft, !known.isSkipped, self.delay(of: id, on: Date(timeIntervalSince1970: TimeInterval(leg.from.departs))) != nil else {
                continue
            }
            let arrival = delays[leg.trip + stop.station + String(stop.sequence - 1)] ?? delay
            train.stops[stop.station]?.arrives = stop.arrives + Int(arrival.arrival)
            train.stops[stop.station]?.departs = stop.departs + Int(delay.departure)
        }
        return train
    }
    /// Where the stations are.
    var places: [String: LivePlace] {
        return Dictionary(self.stations.all.compactMap({station in
            guard let latitude = station.stopLat, let longitude = station.stopLon else {
                return nil
            }
            return (station.stopId, LivePlace(latitude: latitude, longitude: longitude))
        }), uniquingKeysWith: { first, _ in first })
    }
    /// Every train that recently left a station or will soon, from there to its last stop. Soonest first.
    func liveRuns(from station: String) async -> [LiveRun] {
        guard let stop = self.stations.byStopID(station), let schedule = await self.wholeSchedule(until: .now + 4 * 60 * 60) else {
            return []
        }
        var runs: [LiveRun] = []
        for stopTime in await schedule.arrivals(for: stop, at: .now - 20 * 60, realtime: self.recentRealtime) {
            let day = stopTime.serviceDay ?? .now
            guard let last = schedule.db.stopTimes.byTripID(stopTime.tripId)?.last, let leg = await self.leg(trip: stopTime.tripId, on: day, from: stopTime.id, to: last.id), let plan = LiveTripPlan(legs: [leg]) else {
                continue
            }
            runs.append(LiveRun(leg: leg, train: self.liveTrains(for: plan)[0]))
        }
        return runs
    }
    /// One train of a trip, with every stop on the way.
    private func leg(trip: String, on day: Date, from start: String, to end: String, isConnector: Bool = false) async -> LiveTripPlan.Leg? {
        let all = await self.stopTimes(for: trip).sorted(by: { $0.stopSequence < $1.stopSequence })
        guard let first = all.firstIndex(where: { $0.id == start }), let last = all.firstIndex(where: { $0.id == end }), first < last, let train = await self.trip(tripId: trip) else {
            return nil
        }
        let stops = TrainRules.mergingTurnArounds(all[first...last].map({stop in
            LiveTripPlan.Stop(station: stop.stopId, name: self.stations.byStopID(stop.stopId)?.shortName ?? stop.stopId, sequence: stop.stopSequence, arrives: Int(Date(bartTime: stop.arrivalTime, on: day).timeIntervalSince1970), departs: Int(Date(bartTime: stop.departureTime, on: day).timeIntervalSince1970), platform: LiveNames.platform(stop.platformId))
        }), station: { $0.station }, merge: { .init(station: $1.station, name: $1.name, sequence: $1.sequence, arrives: $0.arrives, departs: $1.departs, platform: $1.platform) })
        return .init(trip: trip, day: day.bartServiceDay, destination: train.destination, color: self.routeColor(id: train.routeId), isConnector: isConnector, stops: stops)
    }
    
    /// The rest of a trip, for someone who is waiting for its train number `index` and can't or didn't take it.
    /// - Parameter missed: the train they missed, which can look like it's still coming.
    func replan(_ plan: LiveTripPlan, waitingFor index: Int, missed: String? = nil) async -> LiveTripPlan? {
        guard let from = self.stations.byStopID(plan.legs[index].from.station), let to = self.stations.byStopID(plan.to.station) else {
            return nil
        }
        for case .tripPlan(let trip) in await self.tripPlans(from: from, to: to, time: TripTime(type: .now)).map(\.type) where trip.connections.first?.tripId != missed || missed == nil {
            return await self.replacing(plan, from: index, with: trip)
        }
        return nil
    }
    /// The rest of a trip from Pittsburg/Bay Point, for when the train from Antioch gets there too late for train number `index`.
    /// - Parameter arrives: when it gets there.
    func replan(_ plan: LiveTripPlan, afterShuttle index: Int, arrives: Date) async -> LiveTripPlan? {
        guard let from = self.stations.byStopID(plan.legs[index].from.station), let to = self.stations.byStopID(plan.to.station) else {
            return nil
        }
        for case .tripPlan(let trip) in await self.tripPlans(from: from, to: to, time: TripTime(type: .leave, time: arrives)).map(\.type) {
            guard let first = trip.connections.first, first.tripId != plan.legs[index].trip, first.expectedStartTime >= arrives else {
                continue
            }
            return await self.replacing(plan, from: index, with: trip)
        }
        return nil
    }
    /// The next way there after one of a trip's trains, for if someone doesn't get on that one.
    /// - Parameter departs: when that train leaves.
    func backup(for plan: LiveTripPlan, leg index: Int, departs: Date) async -> (departs: Date, arrives: Date)? {
        guard let from = self.stations.byStopID(plan.legs[index].from.station), let to = self.stations.byStopID(plan.to.station) else {
            return nil
        }
        for case .tripPlan(let trip) in await self.tripPlans(from: from, to: to, time: TripTime(type: .leave, time: departs)).map(\.type) {
            guard let first = trip.connections.first, let last = trip.connections.last, first.tripId != plan.legs[index].trip, first.expectedStartTime > departs else {
                continue
            }
            return (first.expectedStartTime, last.expectedEndTime)
        }
        return nil
    }
    /// The rest of a trip, for someone who is on or taking a train that may not be the planned one.
    /// - Parameter next: the first station where they can still get off.
    func replan(_ plan: LiveTripPlan, from index: Int, aboard trip: String, day: String, next: String? = nil) async -> LiveTripPlan? {
        guard let date = Self.day(day), let schedule = await self.wholeSchedule(until: date), let connections = await schedule.findPath(aboard: trip, on: date, from: plan.legs[index].from.station, next: next, to: plan.to.station, realtime: self.recentRealtime, extraTimeToChange: self.extraTimeToChange) else {
            return nil
        }
        return await self.replacing(plan, from: index, with: TripPlan(connections: connections))
    }
    /// The trains someone could be on or take instead, with the rest of the trip on each one. Leaves out the ones going the
    /// wrong way, which only get there by coming back through the same station, and the ones that got there already.
    func choices(for plan: LiveTripPlan, from index: Int) async -> [TripChoice] {
        let station = plan.legs[index].from.station, now = Int(Date.now.timeIntervalSince1970)
        let runs = await self.liveRuns(from: station)
        let found = await withTaskGroup(of: (Int, TripChoice)?.self, returning: [Int: TripChoice].self) {group in
            for (position, run) in runs.enumerated() {
                if let arrival = run.leg.stops.firstIndex(where: { $0.station == plan.to.station }), run.leg.visits(train: run.train, at: now)[arrival].hasLeft {
                    continue
                }
                group.addTask {
                    guard let way = await self.replan(plan, from: index, aboard: run.leg.trip, day: run.leg.day, next: run.nextStation(at: now)), !way.legs[(index + 1)...].contains(where: { $0.stops.contains(where: { $0.station == station }) }) else {
                        return nil
                    }
                    let arrives = way.status(trains: self.liveTrains(for: way), at: now).finishes
                    return (position, TripChoice(run: run, arrives: Date(timeIntervalSince1970: TimeInterval(arrives)), delay: TimeInterval(arrives - way.to.arrives), changes: way.legs[index...].dropLast().map(\.to.name)))
                }
            }
            return await group.reduce(into: [:], { found, next in
                if let (position, choice) = next {
                    found[position] = choice
                }
            })
        }
        return runs.indices.compactMap({ found[$0] })
    }
    private func replacing(_ plan: LiveTripPlan, from index: Int, with rest: TripPlan) async -> LiveTripPlan? {
        guard let rest = await self.livePlan(for: rest) else {
            return nil
        }
        return LiveTripPlan(legs: await self.findingTimed(Array(plan.legs[..<index]) + rest.legs))
    }
    /// Noon on a day of service that GTFS writes such as "20261225".
    private static func day(_ text: String) -> Date? {
        let days = DateFormatter()
        days.locale = Locale(identifier: "en_US_POSIX")
        days.timeZone = TimeZone(identifier: "America/Los_Angeles")
        days.dateFormat = "yyyyMMdd HH"
        return days.date(from: text + " 12")
    }
    
    /// The trains that trips to a station start with, as `LiveRequest` names them, soonest first.
    func firstTrains(from: Stop, to: Stop, time: TripTime) async -> [String] {
        // Enough for as long as the server follows a station. To arrive by a time, only the last few are any good
        let trips = await self.tripPlans(from: from, to: to, time: time, count: time.type == .arrive ? 5 : 30)
        var trains: [String] = []
        for case .tripPlan(let trip) in trips.map(\.type) {
            guard let first = trip.connections.first else {
                continue
            }
            let train = LiveRequest.Station.train(first.tripId, on: first.serviceDay.bartServiceDay)
            if (!trains.contains(train)) {
                trains.append(train)
            }
        }
        return trains
    }
    /// When some trains leave a station, without the ones that already have or won't come.
    func liveStation(_ station: Stop, trains: [String]) async -> LiveStationStatus {
        var departures: [LiveStationStatus.Train] = []
        for train in trains {
            let parts = train.split(separator: "_", maxSplits: 1).map(String.init)
            guard parts.count == 2, let day = Self.day(parts[0]) else {
                continue
            }
            await self.loadTrains(on: day)
            guard let trip = await self.trip(tripId: parts[1]), let stop = await self.stopTimes(for: trip.tripId).last(where: { $0.stopId == station.stopId }), self.isCanceled(tripId: trip.tripId, on: day) != true, !self.isSkipped(stopTimeId: stop.id, on: day) else {
                continue
            }
            let delay = self.expectedDelay(of: stop.id, trip: trip.tripId, on: day)
            let departs = Date(bartTime: stop.departureTime, on: day) + (delay?.departure ?? 0)
            if (departs.timeIntervalSinceNow > -30) {
                departures.append(.init(destination: trip.destination, color: self.routeColor(id: trip.routeId), departs: Int(departs.timeIntervalSince1970), isLive: delay != nil && self.isRealtimeLive, late: Int(delay?.departure ?? 0)))
            }
        }
        return LiveStationStatus(trains: departures)
    }
    /// The next trains at a station.
    func liveStation(_ station: Stop, direction: TrainDirection?) async -> LiveStationStatus {
        let departures = await self.departures(from: station, direction: direction)
        return LiveStationStatus(trains: departures.map({ .init(destination: $0.destination, color: $0.routeColor, departs: Int($0.time.timeIntervalSince1970), isLive: $0.isLive, late: Int($0.delay)) }))
    }
}
