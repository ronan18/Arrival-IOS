//
//  WidgetMaker.swift
//  Arrival
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import WidgetKit

/// Works out what widgets show: the trips someone usually takes, with trains for them, before they need them.
///
/// The iPhone app and the Mac app both include this file.
@MainActor
enum WidgetMaker {
    /// Enough for today and tomorrow, or a weekend.
    private static let mostTrips = 8
    /// How old the trains of stations that nobody picked can get. They are only there in case someone does.
    private static let othersLast: TimeInterval = 2 * 60 * 60
    
    /// Leaves the trains of the stations that were picked, and now and then of every other one.
    static func saveStations(all: Bool) async throws {
        let manager = ArrivalDataManager.shared
        let stations = manager.stations.all
        guard !stations.isEmpty else {
            return
        }
        let chosen = Set(await self.widgets().compactMap(\.chosenStation))
        let isOld = (WidgetStations.saved()?.made.timeIntervalSinceNow ?? -.infinity) < -self.othersLast
        for station in stations where all || isOld || chosen.contains(station.stopId) {
            try WidgetSnapshot(made: .now, station: await self.board(of: station)).save(station: station.stopId)
        }
        if (all || isOld) {
            // Last, so that this is done again if it couldn't finish
            try WidgetStations(made: .now, stations: stations.map({ .init(id: $0.stopId, name: $0.shortName, otherNames: $0.otherNames) })).save()
        }
    }
    /// What someone has on their Home Screen, Lock Screen or desktop.
    static func widgets() async -> [WidgetInfo] {
        return await withCheckedContinuation({continuation in
            WidgetCenter.shared.getCurrentConfigurations({ continuation.resume(returning: (try? $0.get()) ?? []) })
        })
    }
    
    // MARK: Making it
    
    /// - Parameters:
    ///   - closest: the closest station, if that is known.
    ///   - last: the station someone looked at last, if there is nothing better to go by.
    static func snapshot(closest: Stop?, last: Stop?) async -> WidgetSnapshot {
        let manager = ArrivalDataManager.shared
        var snapshot = WidgetSnapshot(made: .now)
        let forecasts = await SuggestionService.shared.forecast(from: .now)
        for forecast in forecasts where forecast.ends > .now {
            guard snapshot.trips.count < self.mostTrips else {
                break
            }
            if let trip = await self.trip(for: forecast) {
                snapshot.trips.append(trip)
            }
        }
        snapshot.station = await self.station(for: snapshot.trips.first, closest: closest, last: last)
        snapshot.alerts = (await manager.rt.savedAlerts() ?? []).map({ $0.title ?? $0.text })
        return snapshot
    }
    private static func trip(for forecast: TripForecast) async -> WidgetSnapshot.Trip? {
        let manager = ArrivalDataManager.shared
        guard let from = manager.stations.byStopID(forecast.from), let to = manager.stations.byStopID(forecast.to) else {
            return nil
        }
        var journeys: [WidgetSnapshot.Journey] = []
        var start = max(.now, forecast.time - 20 * 60)
        // Where trains are frequent, one search doesn't get far
        for _ in 0..<3 {
            let found = await manager.journeys(from: from, to: to, time: TripTime(type: .leave, time: start), count: 8)
            journeys += found.map({
                .init(departs: .init(scheduled: $0.departs - $0.departureDelay, delay: $0.departureDelay, isLive: $0.isLive), arrives: .init(scheduled: $0.arrives - $0.arrivalDelay, delay: $0.arrivalDelay, isLive: $0.isLive), destination: $0.destination, color: $0.routeColor, changes: $0.changes)
            })
            guard let last = found.map(\.departs).max(), last < forecast.ends else {
                break
            }
            start = last + 60
        }
        guard !journeys.isEmpty else {
            return nil
        }
        return .init(from: from.stopId, to: to.stopId, fromName: from.shortName, toName: to.shortName, usual: forecast.time, chance: forecast.chance, isReturn: forecast.isReturn, starts: forecast.starts, ends: forecast.ends, journeys: journeys)
    }
    /// The station to show trains for: where the next trip starts if that is soon, or else the closest one.
    private static func station(for trip: WidgetSnapshot.Trip?, closest: Stop?, last: Stop?) async -> WidgetSnapshot.Station? {
        let manager = ArrivalDataManager.shared
        let next = trip.flatMap({ manager.stations.byStopID($0.from) })
        let isSoon = trip.map({ $0.usual.timeIntervalSinceNow < 3 * 60 * 60 }) ?? false
        guard let station = (isSoon ? next : nil) ?? closest ?? next ?? last else {
            return nil
        }
        return await self.board(of: station)
    }
    private static func board(of station: Stop) async -> WidgetSnapshot.Station {
        let manager = ArrivalDataManager.shared
        let direction = await SuggestionService.shared.likelyDirection(from: station.stopId)
        var trains: [Departure] = []
        var start = Date.now
        while trains.count < 120, start.timeIntervalSinceNow < 4 * 60 * 60 {
            let found = await manager.departures(from: station, at: start)
            guard let last = found.last else {
                break
            }
            trains += found
            start = last.time + 1
        }
        return .init(id: station.stopId, name: station.shortName, direction: self.name(direction), trains: trains.map({
            .init(destination: $0.destination, color: $0.routeColor, departs: .init(scheduled: $0.time - $0.delay, delay: $0.delay, isLive: $0.isLive), direction: self.name($0.direction))
        }))
    }
    private static func name(_ direction: TrainDirection?) -> String? {
        return direction.map({ $0 == .north ? "Northbound" : "Southbound" })
    }
}
