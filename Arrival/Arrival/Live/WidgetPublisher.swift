//
//  WidgetPublisher.swift
//  Arrival
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import BackgroundTasks
import UIKit
import WidgetKit

/// Works out what widgets show: the trips someone usually takes, with trains for them, before they need them.
@MainActor
enum WidgetPublisher {
    /// Also in Arrival-Info.plist.
    static let refreshTask = "com.ronanfuruta.arrival.widgets"
    /// Enough for today and tomorrow, or a weekend.
    private static let mostTrips = 8
    private static var publishing: Task<Void, Never>? = nil
    
    /// How old the trains of stations that nobody picked can get. They are only there in case someone does.
    private static let othersLast: TimeInterval = 2 * 60 * 60
    
    /// Leaves widgets the latest of everything. One at a time, so that an older one never replaces a newer one.
    /// - Parameter forgetting: whether something was reset, so that nothing older can stay.
    static func publish(forgetting: Bool = false) async {
        let previous = self.publishing
        let task = Task {
            await previous?.value
            let snapshot = await self.snapshot()
            do {
                try snapshot.save()
                try await self.saveStations(all: forgetting)
            } catch {
                print("error saving widgets", error)
                Usage.fail(.widgets, error)
                return
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
        self.publishing = task
        await task.value
    }
    /// Leaves the trains of the stations that were picked, and now and then of every other one.
    private static func saveStations(all: Bool) async throws {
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
    private static let reviewedKey = "widgetsReviewed"
    /// Counts how good the recommendations were on the days since this was last done, and learns from that.
    static func review() async {
        let last = UserDefaults.standard.object(forKey: self.reviewedKey) as? Date
        let reviews = await SuggestionService.shared.reviews(after: last)
        guard !reviews.isEmpty else {
            return
        }
        for review in reviews {
            let noon = review.day + 12 * 60 * 60
            let counts: [(UsageFeature, Int)] = [(.missedUnsure, review.missedUnsure), (.missedTime, review.missedTime), (.missedDay, review.missedDay), (.guessedEarly, review.guessesEarly), (.guessedLate, review.guessesLate), (.tunedBetter, review.tuned == .better ? 1 : 0), (.tunedSame, review.tuned == .same ? 1 : 0), (.tunedWorse, review.tuned == .worse ? 1 : 0),
                (.predictedFirst, review.first), (.predictedListed, review.listed), (.predictedMissed, review.missed), (.predictedNew, review.new), (.recommendedUsed, review.used), (.recommendedUnused, review.unused), (.guessedUsed, review.guessesUsed), (.guessedUnused, review.guessesUnused)]
            for (feature, count) in counts {
                (0..<count).forEach({_ in Usage.count(feature, at: noon) })
            }
            // New trips say nothing about how good it is
            let version = SuggestionService.forecastVersion
            (0..<(review.first + review.listed)).forEach({_ in Usage.count(feature: UsageModel.name(version: version, isRight: true), at: noon) })
            (0..<review.missed).forEach({_ in Usage.count(feature: UsageModel.name(version: version, isRight: false), at: noon) })
            UserDefaults.standard.set(review.day, forKey: self.reviewedKey)
        }
        await SuggestionService.shared.tune()
    }
    /// Call when the app goes off screen, which is when widgets are next seen.
    static func close() {
        let application = UIApplication.shared
        var time = UIBackgroundTaskIdentifier.invalid
        let end = {
            application.endBackgroundTask(time)
            time = .invalid
        }
        time = application.beginBackgroundTask(expirationHandler: end)
        Task {
            await self.publish()
            await self.scheduleRefresh()
            end()
        }
    }
    /// What someone has on their Home Screen and Lock Screen.
    private static func widgets() async -> [WidgetInfo] {
        return await withCheckedContinuation({continuation in
            WidgetCenter.shared.getCurrentConfigurations({ continuation.resume(returning: (try? $0.get()) ?? []) })
        })
    }
    /// Which widgets there are, to count. Says nothing about the trips in them.
    static func usageSettings() async -> [String] {
        var used: Set<UsageWidget> = []
        for widget in await self.widgets() {
            switch widget.kind {
            case WidgetKind.nextTrip:
                used.insert(.trip)
            case WidgetKind.tripsAhead:
                used.insert(.ahead)
            case WidgetKind.station:
                used.insert(.station)
                if (widget.chosenStation != nil) {
                    used.insert(.chosen)
                }
            default:
                continue
            }
            switch widget.family {
            case .systemSmall:
                used.insert(.small)
            case .systemMedium:
                used.insert(.medium)
            case .systemLarge:
                used.insert(.large)
            default:
                used.insert(.lockScreen)
            }
        }
        return UsageWidget.settings(used, hasTrips: !(await SuggestionService.shared.forecast()).isEmpty)
    }
    /// iOS calls this now and then while the app isn't open.
    static func refresh() async {
        // First, so that there is another one even if this runs out of time
        await self.scheduleRefresh()
        let manager = ArrivalDataManager.shared
        guard (try? await manager.prepare()) != nil else {
            return
        }
        await manager.prepareRealtime(atMost: 8)
        _ = try? await manager.rt.getAlerts()
        guard !Task.isCancelled else {
            return
        }
        await self.publish()
        Usage.count(.widgetRefresh)
        await self.scheduleRefresh()
    }
    /// Asks for a refresh shortly before the next trip, to have its delays. iOS decides when it really happens.
    private static func scheduleRefresh() async {
        guard !(await self.widgets()).isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: self.refreshTask)
            return
        }
        let soonest = Date.now + 15 * 60
        let trips = await SuggestionService.shared.forecast().map({ $0.time - 30 * 60 })
        let request = BGAppRefreshTaskRequest(identifier: self.refreshTask)
        // Otherwise often enough for the station's trains, which are only for a few hours
        request.earliestBeginDate = min(trips.first(where: { $0 > soonest }) ?? .distantFuture, .now + 3 * 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("error scheduling widget refresh", error)
        }
    }
    
    // MARK: Making it
    
    private static func snapshot() async -> WidgetSnapshot {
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
        snapshot.station = await self.station(for: snapshot.trips.first)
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
    private static func station(for trip: WidgetSnapshot.Trip?) async -> WidgetSnapshot.Station? {
        let manager = ArrivalDataManager.shared
        let next = trip.flatMap({ manager.stations.byStopID($0.from) })
        let isSoon = trip.map({ $0.usual.timeIntervalSinceNow < 3 * 60 * 60 }) ?? false
        let app = AppState.shared
        guard let station = (isSoon ? next : nil) ?? app.closestStation ?? next ?? app.fromStation else {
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
