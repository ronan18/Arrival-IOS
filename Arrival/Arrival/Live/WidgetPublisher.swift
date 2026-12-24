//
//  WidgetPublisher.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import BackgroundTasks
import UIKit
import WidgetKit

/// Keeps widgets up to date: `WidgetMaker` works out what they show, and this decides when.
@MainActor
enum WidgetPublisher {
    /// Also in Arrival-Info.plist.
    static let refreshTask = "com.ronanfuruta.arrival.widgets"
    private static var publishing: Task<Void, Never>? = nil
    
    /// Leaves widgets the latest of everything. One at a time, so that an older one never replaces a newer one.
    /// - Parameter forgetting: whether something was reset, so that nothing older can stay.
    static func publish(forgetting: Bool = false) async {
        let previous = self.publishing
        let task = Task {
            await previous?.value
            let snapshot = await WidgetMaker.snapshot(closest: AppState.shared.closestStation, last: AppState.shared.fromStation)
            do {
                try snapshot.save()
                try await WidgetMaker.saveStations(all: forgetting)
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
    /// Which widgets there are, to count. Says nothing about the trips in them.
    static func usageSettings() async -> [String] {
        var used: Set<UsageWidget> = []
        for widget in await WidgetMaker.widgets() {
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
        guard !(await WidgetMaker.widgets()).isEmpty else {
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
}
