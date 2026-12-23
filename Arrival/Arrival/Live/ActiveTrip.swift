//
//  ActiveTrip.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import Foundation
import SwiftUI

/// The trip someone is on. It stays until it is over or they end it, even if the app is closed.
///
/// It works out which train they got on from where they are, and finds another way when a train is missed or canceled.
@MainActor
final class ActiveTrip: ObservableObject {
    static let shared = ActiveTrip()
    
    private struct Saved: Codable {
        let plan: LiveTripPlan
        let trains: [LiveTrain?]
    }
    private static let key = "activeTrip"
    
    @Published private(set) var plan: LiveTripPlan? = nil
    @Published private(set) var status: LiveTripStatus? = nil
    /// Whether the trip is on screen, instead of the home screen.
    @Published var isShowing = false
    /// Whether there is a trip, but the home screen is on screen.
    var isMinimized: Bool {
        return self.plan != nil && !self.isShowing
    }
    /// The last thing that changed, until someone has read it.
    @Published var message: LiveNotice? = nil
    /// A way that gets there sooner than this one, such as when the train is late.
    @Published private(set) var better: LiveTripPlan? = nil
    /// How many minutes sooner that is.
    private(set) var betterBy = 0
    /// What BART has said about each train. Kept, because BART stops mentioning a stop once the train has left it.
    private(set) var trains: [LiveTrain?] = []
    
    private var timer: Timer? = nil
    private var isRefreshing = false
    private var isOpen = false
    private let locator = TripLocator()
    private var lastFetch = Date.distantPast
    private var lastSearch = Date.distantPast
    private var lastBetterSearch = Date.distantPast
    /// Someone who picked a train themselves doesn't need to hear about others.
    private var hasChosen = false
    /// The trains whose next stop is the one to get off at, and that has been said.
    private var announced: Set<String> = []
    private var follower = TripFollower()
    /// The train that `follower` is about.
    private var followed: LiveTripPlan.Leg? = nil
    private var runs: (station: String, found: Date, runs: [LiveRun])? = nil
    /// What to alert someone about if the server doesn't in time.
    private var waitingNotice: (notice: LiveNotice, due: Date)? = nil
    
    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            LiveUpdates.shared.resume(plan: nil)
            return
        }
        let status = saved.plan.status(trains: saved.trains, at: Self.now)
        guard status.finishes > Self.now - 10 * 60 else {
            self.forget()
            LiveUpdates.shared.resume(plan: nil)
            return
        }
        self.plan = saved.plan
        self.trains = saved.trains
        self.status = status
        self.isShowing = true
        LiveUpdates.shared.resume(plan: saved.plan)
    }
    private static var now: Int {
        return Int(Date.now.timeIntervalSince1970)
    }
    
    func start(_ trip: TripPlan) async -> Bool {
        guard let plan = await ArrivalDataManager.shared.livePlan(for: trip) else {
            return false
        }
        self.reset()
        self.trains = ArrivalDataManager.shared.liveTrains(for: plan)
        let status = plan.status(trains: self.trains, at: Self.now)
        withAnimation {
            self.plan = plan
            self.status = status
            self.isShowing = true
        }
        self.save()
        self.open()
        // The trip says when its first train comes
        await LiveUpdates.shared.endStation()
        await LiveUpdates.shared.start(plan, status: status)
        Task {
            await TripBuzz.askPermission()
        }
        return true
    }
    func end() async {
        self.stop()
        self.forget()
        withAnimation {
            self.isShowing = false
            self.plan = nil
            self.status = nil
        }
        self.trains = []
        self.reset()
        await LiveUpdates.shared.endTrips(with: nil)
    }
    private func reset() {
        self.message = nil
        self.better = nil
        self.hasChosen = false
        self.announced = []
        self.followed = nil
        self.runs = nil
        self.waitingNotice = nil
        self.lastSearch = .distantPast
        self.lastBetterSearch = .distantPast
    }
    
    // MARK: Following along
    
    /// Call when the app is on screen.
    func open() {
        self.isOpen = true
        self.waitingNotice = nil
        TripBuzz.cancel()
        self.timer?.invalidate()
        self.timer = nil
        guard self.plan != nil, self.status?.phase != .arrived else {
            return
        }
        self.locator.start()
        Task {
            await TripBuzz.checkPermission()
        }
        self.timer = .scheduledTimer(withTimeInterval: 5, repeats: true, block: {[weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        })
        Task {
            await self.refresh()
        }
    }
    /// Call when the app goes away. It keeps going if it can follow the location.
    func close() {
        self.isOpen = false
        self.setNotifications()
        if (!self.locator.isRunning) {
            self.timer?.invalidate()
            self.timer = nil
        }
    }
    private func stop() {
        self.timer?.invalidate()
        self.timer = nil
        self.locator.stop()
        TripBuzz.cancel()
    }
    /// Call when the setting changes.
    func updateLocator() {
        guard self.plan != nil, self.status?.phase != .arrived else {
            return
        }
        self.locator.start()
    }
    /// Sets notifications in case neither the server nor the app gets to say that the stop is next. While the app is
    /// running these keep moving ahead of it, so they only come if it stops.
    private func setNotifications() {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived, !self.isOpen else {
            TripBuzz.cancel()
            return
        }
        TripBuzz.schedule(plan, trains: self.trains, status: status, isFollowing: self.locator.isRunning)
    }
    private func refresh() async {
        guard !self.isRefreshing, self.plan != nil, self.status?.phase != .arrived else {
            return
        }
        self.isRefreshing = true
        defer { self.isRefreshing = false }
        // The home screen only does this every half a minute, and not when the app isn't open
        if (self.lastFetch.timeIntervalSinceNow < -15) {
            self.lastFetch = .now
            Task {
                await ArrivalDataManager.shared.updateRealtime()
            }
        }
        self.updateStatus()
        guard !ArrivalDataManager.shared.isLoadingTrains else {
            return
        }
        await self.followLocation()
        await self.fixProblem()
        await self.findBetter()
        LiveUpdates.shared.setAlertedByApp(self.isAlerting)
        LiveUpdates.shared.sendTrip()
        if (!self.isOpen) {
            self.setNotifications()
        }
    }
    /// Goes by the latest predictions, and tells someone what changed.
    private func updateStatus() {
        guard let plan = self.plan, let old = self.status else {
            return
        }
        // Right after the app opens, what was saved is better than what there is so far
        let latest = ArrivalDataManager.shared.isLoadingTrains ? self.trains : ArrivalDataManager.shared.liveTrains(for: plan)
        let trains = latest == self.trains ? latest : plan.legs.indices.map({index -> LiveTrain? in
            let known = self.trains.indices.contains(index) ? self.trains[index] : nil
            guard let newer = latest[index] else {
                // Nothing recent, so nothing is live anymore
                return known?.updated(with: LiveTrain(isCanceled: known?.isCanceled ?? false))
            }
            return known?.updated(with: newer) ?? newer
        })
        let status = plan.status(trains: trains, at: Self.now)
        let remembered = plan.remembering(trains, at: Self.now)
        if (remembered != self.trains) {
            self.trains = remembered
            self.save()
        }
        if (status != old) {
            withAnimation {
                self.status = status
            }
        }
        self.locator.needsAccuracy(status.phase == .riding ? status.isUnsure == true : status.departs - Self.now < 10 * 60)
        if (status.phase == .arrived) {
            self.stop()
            self.forget()
            self.better = nil
            self.waitingNotice = nil
            Task {
                await LiveUpdates.shared.endTrips(with: status)
            }
            return
        }
        if let notice = plan.notice(from: old, to: status) {
            let train = plan.legs[status.leg].trip
            if (!notice.isNextStop || self.announced.insert(train).inserted) {
                self.tell(notice)
            }
        }
        if let waiting = self.waitingNotice {
            // The server may have said it already, or be about to
            if (LiveUpdates.shared.shows(status)) {
                self.waitingNotice = nil
            } else if (waiting.due <= .now) {
                self.waitingNotice = nil
                self.alert(waiting.notice, status: status)
            }
            return
        }
        Task {
            await LiveUpdates.shared.update(status)
        }
    }
    /// Whether this keeps running to say when to get off, even without a signal.
    private var isAlerting: Bool {
        return self.locator.isRunning && TripBuzz.isAllowed
    }
    private func tell(_ notice: LiveNotice) {
        guard !self.isOpen else {
            TripBuzz.vibrate()
            withAnimation {
                self.message = notice
            }
            if (notice.isNextStop) {
                // What is under it says the same from now on
                Task {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    if (self.message == notice) {
                        withAnimation {
                            self.message = nil
                        }
                    }
                }
            }
            return
        }
        if (notice.isNextStop) {
            self.message = nil
            if (self.isAlerting) {
                TripBuzz.notify(notice)
                return
            }
        } else {
            self.message = notice
        }
        self.waitingNotice = (notice, LiveUpdates.shared.isTripServed ? .now + 12 : .now)
    }
    private func alert(_ notice: LiveNotice, status: LiveTripStatus) {
        guard LiveUpdates.shared.hasTrip else {
            TripBuzz.notify(notice)
            return
        }
        Task {
            await LiveUpdates.shared.update(status, notice: notice)
        }
    }
    
    // MARK: Changing trains
    
    /// - Parameter notice: what to tell someone who didn't do this themselves.
    private func change(to plan: LiveTripPlan, notice: LiveNotice? = nil) {
        guard let old = self.plan else {
            return
        }
        let known = Dictionary(zip(old.legs, self.trains).map({ ($0.trip + $0.day + $0.from.station, $1) }), uniquingKeysWith: { first, _ in first })
        self.trains = zip(plan.legs, ArrivalDataManager.shared.liveTrains(for: plan)).map({leg, latest in
            guard let before = known[leg.trip + leg.day + leg.from.station] ?? nil else {
                return latest
            }
            return latest.map({ before.updated(with: $0) }) ?? before
        })
        let status = plan.status(trains: self.trains, at: Self.now)
        withAnimation {
            self.plan = plan
            self.status = status
            self.better = nil
            if (notice != nil || plan.legs.map(\.trip) != old.legs.map(\.trip)) {
                self.message = notice
            }
        }
        self.waitingNotice = nil
        self.lastBetterSearch = .now
        self.save()
        LiveUpdates.shared.changeTrip(plan)
        if let notice = notice, self.isOpen {
            TripBuzz.vibrate()
        } else if let notice = notice {
            // The server doesn't know about this
            self.alert(notice, status: status)
            return
        }
        Task {
            await LiveUpdates.shared.update(status)
        }
    }
    /// Whether nothing changed while something was being looked up.
    private func isStill(_ plan: LiveTripPlan) -> Bool {
        return self.plan == plan && self.status?.phase != .arrived
    }
    /// Compares where someone is with where the trains are.
    private func followLocation() async {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived, let spot = self.locator.spot else {
            return
        }
        let leg = plan.legs[status.leg]
        guard leg.isBoarded != true, !leg.isConnector else {
            return
        }
        if (self.followed != leg) {
            self.followed = leg
            self.follower = TripFollower()
        }
        let runs = await self.trains(from: leg.from.station)
        guard self.isStill(plan) else {
            return
        }
        let isPlanned = {(run: LiveRun) in run.leg.trip == leg.trip && run.leg.day == leg.day }
        // What was saved about the planned train goes back further
        let planned = LiveRun(leg: runs.first(where: isPlanned)?.leg ?? leg, train: self.trains[status.leg])
        switch self.follower.look(spot, planned: planned, others: runs.filter({ !isPlanned($0) }), places: ArrivalDataManager.shared.places, at: Self.now) {
        case .boarded:
            self.change(to: plan.boarding(status.leg))
        case .missed where self.lastSearch.timeIntervalSinceNow < -20:
            self.lastSearch = .now
            await self.miss(isCertain: false)
        case .other(let trip, let day) where self.lastSearch.timeIntervalSinceNow < -20:
            self.lastSearch = .now
            if let run = runs.first(where: { $0.leg.trip == trip && $0.leg.day == day }) {
                await self.take(run, isNoticed: true)
            }
        default:
            return
        }
    }
    /// Trains around now at a station, looked up again now and then.
    private func trains(from station: String) async -> [LiveRun] {
        if let known = self.runs, known.station == station, known.found.timeIntervalSinceNow > -20 {
            return known.runs
        }
        let found = await ArrivalDataManager.shared.liveRuns(from: station)
        self.runs = (station, .now, found)
        return found
    }
    /// The trains someone could be on or take instead.
    func trainsToChoose() async -> [TripChoice] {
        guard let plan = self.plan, let status = self.status else {
            return []
        }
        return await ArrivalDataManager.shared.choices(for: plan, from: status.leg)
    }
    /// Answers whether someone is on the train that just left. The app may have been closed until now.
    func answer(isOnTrain: Bool) async {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived else {
            return
        }
        if (isOnTrain) {
            self.change(to: plan.boarding(status.leg))
            await LiveUpdates.shared.finishSending()
            return
        }
        try? await ArrivalDataManager.shared.prepare()
        await ArrivalDataManager.shared.loadData()
        await ArrivalDataManager.shared.prepareRealtime()
        self.updateStatus()
        await self.miss(isCertain: true)
        await LiveUpdates.shared.finishSending()
    }
    /// Goes on with the next train after someone missed theirs.
    private func miss(isCertain: Bool) async {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived else {
            return
        }
        let leg = plan.legs[status.leg]
        guard let next = await ArrivalDataManager.shared.replan(plan, waitingFor: status.leg, missed: leg.trip), self.isStill(plan) else {
            if (isCertain && self.isStill(plan)) {
                self.message = LiveNotice(title: "There are no more trains", body: "Nothing else goes from \(leg.from.name) to \(plan.to.name) for now.")
            }
            return
        }
        self.change(to: next, notice: LiveNotice(title: isCertain ? "Next train" : "Looks like you missed your train", body: self.instruction(next, leg: status.leg)))
    }
    /// Goes on with a train that someone is on or wants to take.
    /// - Parameter isNoticed: whether the app worked it out, instead of someone choosing it.
    /// - Returns: whether that train is any use.
    @discardableResult
    func take(_ run: LiveRun, isNoticed: Bool = false) async -> Bool {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived else {
            return false
        }
        let next = run.nextStation(at: Self.now)
        let isOnBoard = isNoticed || next != nil
        guard let new = await ArrivalDataManager.shared.replan(plan, from: status.leg, aboard: run.leg.trip, day: run.leg.day, next: next), self.isStill(plan) else {
            return false
        }
        let leg = new.legs[status.leg]
        if (!isNoticed) {
            self.hasChosen = true
        }
        self.change(to: isOnBoard ? new.boarding(status.leg) : new, notice: isNoticed ? LiveNotice(title: "You're on the \(leg.destination) train", body: status.leg + 1 < new.legs.count ? "Change at \(leg.to.name) to the \(new.legs[status.leg + 1].destination) train." : "Get off at \(leg.to.name).") : nil)
        return true
    }
    /// Finds another way when a train is canceled, skips a stop or won't be in time for the next one.
    private func fixProblem() async {
        guard let plan = self.plan, let status = self.status, let problem = status.problem, status.phase != .arrived, self.lastSearch.timeIntervalSinceNow < -20 else {
            return
        }
        self.lastSearch = .now
        let leg = plan.legs[status.leg]
        var found: LiveTripPlan?
        if (status.phase == .riding) {
            let next = self.visits(leg: status.leg).firstIndex(where: { !$0.hasLeft && !$0.isSkipped }).map({ leg.stops[max(1, $0)].station })
            found = await ArrivalDataManager.shared.replan(plan, from: status.leg, aboard: leg.trip, day: leg.day, next: next)
            if (leg.isBoarded == true) {
                found = found?.boarding(status.leg)
            }
        } else {
            found = await ArrivalDataManager.shared.replan(plan, waitingFor: status.leg)
        }
        guard let new = found, self.isStill(plan), new != plan, new.status(trains: ArrivalDataManager.shared.liveTrains(for: new), at: Self.now).problem == nil else {
            return
        }
        // The first train that isn't the same
        let changed = new.legs.indices.first(where: { !plan.legs.indices.contains($0) || plan.legs[$0].trip != new.legs[$0].trip || plan.legs[$0].to.station != new.legs[$0].to.station }) ?? status.leg
        let title: String
        switch problem {
        case .canceled:
            title = "Your train was canceled"
        case .skipped:
            title = "Your train is skipping your stop"
        case .missed:
            title = "You would miss your next train"
        }
        self.change(to: new, notice: LiveNotice(title: title, body: self.instruction(new, leg: changed)))
    }
    private func instruction(_ plan: LiveTripPlan, leg index: Int) -> String {
        let leg = plan.legs[index]
        if (index == self.status?.leg && self.status?.phase == .riding && leg.trip == self.plan?.legs[index].trip) {
            return "Get off at \(leg.to.name) instead."
        }
        return "Take the \(Date(timeIntervalSince1970: TimeInterval(leg.from.departs)).bayTime) \(leg.destination) train from \(leg.from.name)."
    }
    /// Looks for a quicker way while waiting, such as when the train is late.
    private func findBetter() async {
        guard let plan = self.plan, let status = self.status, status.problem == nil, !self.hasChosen, self.lastBetterSearch.timeIntervalSinceNow < -30 else {
            return
        }
        // Someone who takes a later train than they could have knows that. Only a late one is news
        guard status.phase == .waiting || status.phase == .changing, status.late >= 3 * 60, !plan.legs[status.leg].isConnector else {
            self.better = nil
            return
        }
        self.lastBetterSearch = .now
        let new = await ArrivalDataManager.shared.replan(plan, waitingFor: status.leg)
        guard self.isStill(plan) else {
            return
        }
        let sooner = new.map({ (status.finishes - $0.status(trains: ArrivalDataManager.shared.liveTrains(for: $0), at: Self.now).finishes) / 60 }) ?? 0
        let isBetter = sooner >= 3
        self.betterBy = sooner
        if (self.better != (isBetter ? new : nil)) {
            withAnimation {
                self.better = isBetter ? new : nil
            }
        }
    }
    func takeBetter() {
        if let better = self.better {
            self.change(to: better)
        }
    }
    
    // MARK: Details
    
    /// When a train is expected at each of its stops.
    func visits(leg: Int) -> [LiveTripPlan.Visit] {
        return self.plan?.visits(leg: leg, train: self.trains.indices.contains(leg) ? self.trains[leg] : nil, at: Self.now) ?? []
    }
    /// Where to look for another way from, if this trip doesn't work out: where someone is, or gets off next.
    var nextStation: String? {
        guard let plan = self.plan, let status = self.status else {
            return nil
        }
        let leg = plan.legs[status.leg]
        return status.phase == .riding ? leg.to.station : leg.from.station
    }
    private func save() {
        guard let plan = self.plan, let data = try? JSONEncoder().encode(Saved(plan: plan, trains: self.trains)) else {
            return
        }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
    private func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
