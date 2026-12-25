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
        /// What happened so far, to count. Missing in what older versions saved.
        var marks: [String]?
        /// When the trip was meant to be over as it was started. Missing in what older versions saved.
        var due: Int?
        /// When the trip was started. Missing in what older versions saved.
        var began: Int?
        /// The delays that have been said. Missing in what older versions saved.
        var delays: LiveDelayWatch?
        /// So that it's there right away when the app opens again.
        var backup: Backup?
        /// How far the train is, to go on from that when the app is opened again in a tunnel. Missing in what older versions saved.
        var estimator: RideEstimator?
        /// How much of it there was a location, to count. Missing in what older versions saved.
        var coverage: RideCoverage?
    }
    private static let key = "activeTrip"
    
    @Published private(set) var plan: LiveTripPlan? = nil
    @Published private(set) var status: LiveTripStatus? = nil
    /// Whether the trip is on screen, instead of the home screen.
    @Published var isShowing = false
    /// Whether the trip is over and only still there to go away nicely. Nothing may change or save it anymore.
    @Published private(set) var isEnding = false
    /// What the watch follows. Nil without a trip.
    var watchTrip: WatchTrip? {
        guard !self.isEnding, let plan = self.plan else {
            return nil
        }
        // Older versions didn't save when it began, but no two trips leave at the same time
        var trip = WatchTrip(id: self.began ?? plan.from.departs, plan: plan, trains: self.shownTrains)
        if let located = self.located, self.isFollowing {
            trip.located = .init(leg: located.leg, until: Self.now + LiveRequest.longestTimedByApp)
        }
        return trip
    }
    private var lastUpdate = Date.distantPast
    /// Whether the trip was brought up to date in the last few seconds, which happens all the time while the app runs.
    var isFollowing: Bool {
        return self.plan != nil && self.lastUpdate.timeIntervalSinceNow > -15 && !ArrivalDataManager.shared.isLoadingTrains
    }
    /// Whether there is a trip, but the home screen is on screen.
    var isMinimized: Bool {
        return self.plan != nil && !self.isShowing
    }
    /// A way that gets there sooner than this one, such as when the train is late.
    @Published private(set) var better: LiveTripPlan? = nil
    /// How many minutes sooner that is.
    private(set) var betterBy = 0
    /// The next way there, for if someone doesn't get on a train.
    struct Backup: Codable, Equatable {
        /// The train that would be missed.
        let trip: String
        let departs: Date
        let arrives: Date
    }
    @Published private(set) var backup: Backup? = nil
    /// What BART has said about each train. Kept, because BART stops mentioning a stop once the train has left it.
    private(set) var trains: [LiveTrain?] = []
    /// The same, with the train someone is on by where their phone is, if that's known and used.
    private var shownTrains: [LiveTrain?] {
        guard let located = self.located, let plan = self.plan, plan.legs.indices.contains(located.leg), self.trains.indices.contains(located.leg), self.estimator?.isFor(plan.legs[located.leg]) == true else {
            return self.trains
        }
        var trains = self.trains
        trains[located.leg] = located.train
        return trains
    }
    private var located: (leg: Int, train: LiveTrain)? = nil
    private var estimator: RideEstimator? = nil
    /// Finds out how good that is, also while it isn't used.
    private var scorer: RideScorer? = nil
    /// How much of the trip there is a location to go by, and what that does to the battery.
    private var coverage = RideCoverage()
    
    /// When the trip was meant to be over as it was started, even if it has changed to other trains since.
    private(set) var due: Int? = nil
    /// When someone started the trip. The wait for the first train counts from then. Nil if an older version started it.
    private(set) var began: Int? = nil
    /// How many seconds later than that it got there, or fewer than none if it was early. Nil if BART never said when the last
    /// train would, because then there's only the schedule.
    var lateness: Int? {
        guard let plan = self.plan, let status = self.status, let due = self.due, let train = self.trains.last ?? nil, train.stops[plan.to.station]?.arrives != nil else {
            return nil
        }
        return status.finishes - due
    }
    
    private var timer: Timer? = nil
    private var isRefreshing = false
    private(set) var isOpen = false
    private let locator = TripLocator()
    private var lastFetch = Date.distantPast
    private var lastSearch = Date.distantPast
    private var lastBetterSearch = Date.distantPast
    /// The last search for a backup: for which train, and when to do it again.
    private var backupSearch: (trip: String, isOver: Date)? = nil
    private var lastLoggedSpot = Date.distantPast
    /// Someone who picked a train themselves doesn't need to hear about others.
    private var hasChosen = false
    /// The trains whose next stop is the one to get off at, and that has been said. With "arriving" after it once it was said that
    /// the train is almost there.
    private var announced: Set<String> = []
    /// The delays that have been said.
    private var delays = LiveDelayWatch()
    private var follower = TripFollower()
    /// The train that `follower` is about.
    private var followed: LiveTripPlan.Leg? = nil
    private var runs: (station: String, found: Date, runs: [LiveRun])? = nil
    /// What to alert someone about if the server doesn't in time.
    private var waitingNotice: (notice: LiveNotice, due: Date)? = nil
    
    /// What happened on this trip so far, so that each thing is counted once for a trip.
    private var marks: Set<String> = []
    /// How many times in a row nothing was found to fix a problem.
    private var failedFixes = 0
    
    private init() {
        self.locator.onSpots = {[weak self] spots in
            guard let self = self, let plan = self.plan, let status = self.status, status.phase != .arrived else {
                return
            }
            RideSharing.shared.add(spots, on: plan.legs[status.leg])
            #if DEBUG
            RideRecorder.shared.follow(plan.legs[status.leg])
            RideRecorder.shared.add(spots)
            #endif
            self.locate(spots, on: plan.legs[status.leg])
        }
        guard let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            LiveUpdates.shared.resume(plan: nil)
            TripSharing.shared.finish()
            return
        }
        let status = saved.plan.status(trains: saved.trains, at: Self.now)
        guard status.finishes > Self.now - 10 * 60 else {
            Usage.count(ride: .unfinished)
            self.forget()
            LiveUpdates.shared.resume(plan: nil)
            TripSharing.shared.finish()
            return
        }
        self.plan = saved.plan
        self.due = saved.due ?? saved.plan.to.arrives
        self.began = saved.began
        self.delays = saved.delays ?? LiveDelayWatch()
        self.marks = Set(saved.marks ?? [])
        self.trains = saved.trains
        self.estimator = saved.estimator
        self.coverage = saved.coverage ?? RideCoverage()
        self.status = status
        self.backup = saved.backup.flatMap({ $0.departs > .now ? $0 : nil })
        self.isShowing = true
        LiveUpdates.shared.resume(plan: saved.plan)
    }
    private static var now: Int {
        return Int(Date.now.timeIntervalSince1970)
    }
    
    /// - Parameter anchor: the card it is started from, for the trip to grow out of.
    func start(_ trip: TripPlan, from anchor: TripStartAnchor? = nil) async -> Bool {
        guard let plan = await ArrivalDataManager.shared.livePlan(for: trip) else {
            Usage.fail(.tripStart)
            return false
        }
        Usage.started(plan)
        TripSharing.shared.stop()
        self.reset()
        TripLog.add("START \(Self.describe(plan)), location \(TripLocator.isOn ? "on" : "off")")
        self.trains = ArrivalDataManager.shared.liveTrains(for: plan)
        self.due = plan.to.arrives
        self.began = Self.now
        let status = plan.status(trains: self.trains, at: Self.now)
        let show = {
            self.plan = plan
            self.status = status
            self.isShowing = true
        }
        if (anchor.map({ TripUnfolding.shared.run(trip, from: $0, show: show) }) != true) {
            withAnimation {
                show()
            }
        }
        self.save()
        self.open()
        WatchLink.shared.update()
        // The trip says when its first train comes
        await LiveUpdates.shared.endStation()
        await LiveUpdates.shared.start(plan, status: status)
        Task {
            await TripBuzz.askPermission()
        }
        return true
    }
    func end() async {
        guard !self.isEnding else {
            return
        }
        TripLog.add("END")
        if (self.plan != nil && self.status?.phase != .arrived) {
            Usage.count(.end)
            self.mark(.ended)
            if (self.hadTrouble) {
                self.mark(.quit)
            }
        }
        self.countCoverage()
        self.stop()
        TripSharing.shared.stop()
        self.forget()
        self.isEnding = true
        WatchLink.shared.update()
        let ending = Task {
            await LiveUpdates.shared.endTrips(with: nil)
        }
        if (self.isShowing && self.isOpen) {
            // Collapses into its card first, which needs the trip to still be there
            withAnimation(.spring(response: 0.4, dampingFraction: 0.95)) {
                self.isShowing = false
            }
            try? await Task.sleep(nanoseconds: 380_000_000)
        }
        // Another trip can have started meanwhile
        if (self.isEnding) {
            // Then the card slides off the screen
            withAnimation(.easeIn(duration: 0.3)) {
                self.isShowing = false
                self.plan = nil
                self.status = nil
            }
            self.trains = []
            self.reset()
        }
        await ending.value
    }
    private func reset() {
        self.isEnding = false
        self.marks = []
        self.coverage = RideCoverage()
        self.forgetLocation()
        self.failedFixes = 0
        self.better = nil
        self.backup = nil
        self.hasChosen = false
        self.announced = []
        self.delays = LiveDelayWatch()
        self.followed = nil
        self.runs = nil
        self.waitingNotice = nil
        self.lastSearch = .distantPast
        self.lastBetterSearch = .distantPast
        self.backupSearch = nil
    }
    /// For the log, such as "ROCK 8:19:00 > MCAR 8:22:00 (SFO Airport 1847)".
    private static func describe(_ plan: LiveTripPlan) -> String {
        return plan.legs.map({ "\($0.from.station) \(TripLog.time($0.from.departs)) > \($0.to.station) \(TripLog.time($0.to.arrives)) (\($0.destination) \($0.trip)\($0.isBoarded == true ? ", on it" : ""))" }).joined(separator: ", then ")
    }
    
    // MARK: Counting
    
    /// Counts something that happened on this trip, once.
    func mark(_ ride: UsageRide) {
        guard self.plan != nil, self.marks.insert(ride.rawValue).inserted else {
            return
        }
        Usage.count(ride: ride)
        self.save()
    }
    /// Call when the trip is over.
    private func countCoverage() {
        for ride in self.coverage.found {
            self.mark(ride)
        }
        self.coverage = RideCoverage()
    }
    /// Keeps track of how often there is a location to go by. Not when someone only tries out a trip far from any train.
    private func cover(_ status: LiveTripStatus) {
        guard status.phase == .riding, !self.isAway else {
            self.coverage.wait()
            return
        }
        if (RideSharing.isFollowing) {
            self.coverage.ride(isLocated: self.isLocatedWell, at: Self.now)
        }
        // Also without, to compare with
        self.coverage.power(self.locator.battery, isExact: self.locator.isExact, at: Self.now)
    }
    private var hadTrouble: Bool {
        return self.marks.contains(where: { UsageRide(rawValue: $0)?.group == .trouble })
    }
    
    // MARK: Following along
    
    /// Call when the app is on screen.
    func open() {
        self.isOpen = true
        self.waitingNotice = nil
        TripBuzz.cancel()
        self.timer?.invalidate()
        self.timer = nil
        guard let plan = self.plan, let status = self.status, status.phase != .arrived else {
            return
        }
        guard !self.isEnding else {
            return
        }
        LiveUpdates.shared.restoreTrip(plan, status: status)
        self.locator.start()
        Task {
            await RideSharing.shared.updateSettings()
            await RideSharing.shared.sendWaiting()
        }
        TripLog.add("opened, following location \(self.locator.isRunning)")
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
        Task {
            await self.findBackup()
        }
    }
    /// Call when the app goes away. It keeps going if it can follow the location.
    func close() {
        self.isOpen = false
        if (self.plan != nil) {
            TripLog.add("closed, following location \(self.locator.isRunning), notifications \(TripBuzz.isAllowed)")
        }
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
        self.forgetLocation()
        RideSharing.shared.finish()
        TripBuzz.cancel()
    }
    /// Call when the setting changes.
    func updateLocator() {
        guard !self.isEnding, self.plan != nil, self.status?.phase != .arrived else {
            return
        }
        self.locator.start()
    }
    /// Sets notifications in case neither the server nor the app gets to say that the stop is next. While the app is
    /// running these keep moving ahead of it, so they only come if it stops.
    private func setNotifications() {
        guard !self.isEnding, let plan = self.plan, let status = self.status, status.phase != .arrived, !self.isOpen else {
            TripBuzz.cancel()
            return
        }
        TripBuzz.schedule(plan, trains: self.shownTrains, status: status, isFollowing: self.locator.isRunning, isServed: LiveUpdates.shared.isTripServed)
    }
    private func refresh() async {
        guard !self.isRefreshing, !self.isEnding, self.plan != nil, self.status?.phase != .arrived else {
            return
        }
        self.isRefreshing = true
        defer { self.isRefreshing = false }
        // The home screen only does this every half a minute, and not when the app isn't open
        if (self.lastFetch.timeIntervalSinceNow < -self.fetchInterval) {
            self.lastFetch = .now
            Task {
                await ArrivalDataManager.shared.updateRealtime()
            }
            // Together with that, so that the phone's radio is only on once
            if let estimator = self.estimator {
                RideSharing.shared.report(estimator)
            }
            Task {
                await RideSharing.shared.updateSettings()
            }
        }
        self.updateStatus()
        // Doesn't wait for the rest, which can take a while
        Task {
            await self.findBackup()
        }
        guard !ArrivalDataManager.shared.isLoadingTrains else {
            return
        }
        await self.followLocation()
        await self.fixProblem()
        await self.findBetter()
        LiveUpdates.shared.setAlertedByApp(self.isAlerting)
        if (self.located != nil && self.locator.isRunning) {
            LiveUpdates.shared.keepTimes()
        }
        LiveUpdates.shared.sendTrip()
        TripSharing.shared.send()
        if (!self.isOpen) {
            self.setNotifications()
        }
    }
    /// How many seconds to go between asking BART. Every time wakes up the phone's radio, so it's less often while nobody is
    /// looking and nothing happens for a while.
    private var fetchInterval: TimeInterval {
        guard !self.isOpen, let status = self.status, status.problem == nil, status.isUnsure != true, status.target - Self.now > 10 * 60 else {
            return 15
        }
        // Predictions count as out of date after 75 seconds, and are a little old when they come in
        return 45
    }
    /// Goes by the latest predictions, and tells someone what changed.
    private func updateStatus() {
        guard !self.isEnding, let plan = self.plan, let old = self.status else {
            return
        }
        self.lastUpdate = .now
        // Right after the app opens, what was saved is better than what there is so far
        let latest = ArrivalDataManager.shared.isLoadingTrains ? self.trains : ArrivalDataManager.shared.liveTrains(for: plan)
        let trains = latest == self.trains ? latest : plan.updating(self.trains, with: latest)
        #if DEBUG
        RideRecorder.shared.follow(plan.legs[old.leg])
        RideRecorder.shared.add(ArrivalDataManager.shared.isLoadingTrains || !latest.indices.contains(old.leg) ? nil : ArrivalDataManager.shared.withoutRides(latest[old.leg], on: plan.legs[old.leg]))
        #endif
        let shown = self.locate(trains, plan: plan, status: old)
        #if DEBUG
        RideRecorder.shared.update(self.estimator)
        #endif
        let status = plan.status(trains: shown, at: Self.now)
        let remembered = plan.remembering(trains, shown: shown, at: Self.now)
        if (remembered != self.trains) {
            self.trains = remembered
            self.save()
        }
        if (status != old) {
            if (status.change(from: old) != .none) {
                let age = shown[status.leg]?.asOf.map({ "\(Self.now - $0) s old" }) ?? "unknown"
                TripLog.add("\(status.phase) train \(status.leg + 1), leaves \(TripLog.time(status.departs)), arrives \(TripLog.time(status.arrives)), next \(status.nextStop ?? "-"), \(status.stopsLeft) left\(status.isUnsure == true ? ", unsure" : "")\(status.problem.map({ ", \($0)" }) ?? ""), \(status.isLive ? "live" : "not live"), predictions \(age)")
            }
            withAnimation {
                self.status = status
            }
        }
        if (status.late >= 5 * 60 && status.phase != .arrived) {
            self.mark(.late)
        }
        // Also from what follows here, such as a notice
        defer {
            WatchLink.shared.update()
        }
        self.locator.needsAccuracy(status.phase == .riding ? status.isUnsure == true : status.departs - Self.now < 10 * 60, isRiding: status.phase == .riding && !self.isAway)
        self.cover(status)
        if (status.phase == .arrived) {
            Usage.count(.arrive)
            self.mark(.arrived)
            if (!self.hadTrouble) {
                self.mark(.smooth)
            }
            self.countCoverage()
            self.stop()
            TripSharing.shared.finish()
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
            if (notice.isArriving) {
                // Too late to still say that it's next
                self.announced.insert(train)
            }
            if (!notice.isNextStop || self.announced.insert(notice.isArriving ? train + " arriving" : train).inserted) {
                self.tell(notice)
            }
        } else if (self.waitingNotice == nil) {
            self.lookForDelays(plan)
        }
        if let waiting = self.waitingNotice {
            if (TripBuzz.isAllowed && (waiting.notice.isDelay || !LiveUpdates.shared.hasTrip)) {
                // How late a train is can be on screen without anyone having said it, so this goes by the notification
                if (waiting.due <= .now) {
                    self.waitingNotice = nil
                    Task {
                        if (await !TripBuzz.hasNotification(like: waiting.notice, since: waiting.due - 60)) {
                            self.alert(waiting.notice, status: status)
                        }
                    }
                }
                return
            }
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
    /// Tells someone when a train they are on or still have to take is late, if they want to know.
    private func lookForDelays(_ plan: LiveTripPlan) {
        let delays = plan.delays(trains: self.shownTrains, at: Self.now)
        var isChanged = self.delays.meet(delays)
        if let news = self.delays.news(in: delays, every: TripDelays.minutes) {
            self.delays.said(news)
            self.tell(news.notice)
            isChanged = true
        }
        if (isChanged) {
            self.save()
        }
    }
    /// Whether this keeps running to say when to get off, even without a signal.
    private var isAlerting: Bool {
        return self.locator.isRunning && TripBuzz.isAllowed
    }
    private func tell(_ notice: LiveNotice) {
        TripLog.add("SAY \(notice.title) (\(self.isOpen ? "app open" : self.isAlerting ? "in the background" : "left to the server"))")
        WatchLink.shared.tell(notice)
        guard !self.isOpen else {
            TripBuzz.notifyInApp(notice)
            return
        }
        if (notice.isNextStop && self.isAlerting) {
            TripBuzz.notify(notice)
            return
        }
        self.waitingNotice = (notice, LiveUpdates.shared.isTripServed ? .now + 12 : .now)
    }
    private func alert(_ notice: LiveNotice, status: LiveTripStatus) {
        // The server uses a notification for delays too. This one takes its place if both get through
        guard LiveUpdates.shared.hasTrip, !(notice.isDelay && TripBuzz.isAllowed) else {
            TripBuzz.notify(notice)
            return
        }
        Task {
            await LiveUpdates.shared.update(status, notice: notice)
        }
    }
    
    // MARK: Where the train is
    
    private func locate(_ spots: [LiveSpot], on leg: LiveTripPlan.Leg) {
        // Only on a train that someone is known to be on, or it could be another one
        guard RideSharing.isFollowing, leg.isBoarded == true, !leg.isConnector else {
            return
        }
        if (self.estimator?.isFor(leg) != true) {
            self.forgetLocation()
            self.estimator = RideEstimator(leg: leg, usual: RideSharing.shared.settings.usual)
        }
        for spot in spots {
            self.estimator?.add(spot, at: Self.now)
        }
        // Not at every one of them
        if (self.lastLocated.timeIntervalSinceNow < -15) {
            self.lastLocated = .now
            self.save()
        }
    }
    private var lastLocated = Date.distantPast
    /// Whether someone clearly isn't on the train, such as when a trip is only being tried out far from any of them.
    private var isAway: Bool {
        if (self.estimator?.isAway == true) {
            return true
        }
        guard let spot = self.locator.spot, spot.accuracy >= 0, let closest = ArrivalDataManager.shared.places.values.map({ $0.distance(to: spot.place) }).min() else {
            return false
        }
        // No two stations next to each other are twice that far apart
        return closest > 20_000 + spot.accuracy
    }
    private var lastLoggedEstimate = Date.distantPast
    /// Whether there is a good location on the train right now.
    private var isLocatedWell = false
    /// Works in where someone's phone is.
    /// - Returns: the trains to show. The same ones without a location, or when it isn't used for this kind of build.
    private func locate(_ trains: [LiveTrain?], plan: LiveTripPlan, status: LiveTripStatus) -> [LiveTrain?] {
        let leg = plan.legs[status.leg], now = Self.now
        self.located = nil
        self.isLocatedWell = false
        guard RideSharing.isFollowing, leg.isBoarded == true, !leg.isConnector, trains.indices.contains(status.leg) else {
            return trains
        }
        // Not on top of what phones on this train said, because this one is probably one of them. That's also what makes it possible to tell
        // how good each of the two is
        let plain = ArrivalDataManager.shared.withoutRides(trains[status.leg], on: leg)
        let found = self.estimator?.isFor(leg) == true ? self.estimator?.applied(to: plain, at: now) : nil
        let base = leg.visits(train: plain, at: now), own = found.map({ leg.visits(train: $0.train, at: now) }) ?? base
        if (RideSharing.isOn && status.phase == .riding) {
            if (self.scorer?.leg.trip != leg.trip || self.scorer?.leg.day != leg.day || self.scorer?.leg.stops != leg.stops) {
                self.finishScores()
                self.scorer = RideScorer(leg: leg)
            }
            if let scores = self.scorer?.look(base: base, own: own, isGood: found?.estimate.isGood == true, isLocated: found != nil, at: now), !scores.isEmpty {
                RideSharing.shared.add(scores, on: leg)
            }
        }
        guard let found = found else {
            return trains
        }
        self.isLocatedWell = found.estimate.isGood
        if (self.lastLoggedEstimate.timeIntervalSinceNow < -30) {
            self.lastLoggedEstimate = .now
            let stop = leg.stops[found.estimate.stop]
            TripLog.add("TRAIN \(stop.station) at \(TripLog.time(found.estimate.arrives)) by location (\(found.estimate.isGood ? "good" : "carried on")\(found.estimate.isHeld ? ", held" : "")), \(TripLog.time(base[found.estimate.stop].arrives)) without, \(TripLog.time(stop.arrives)) planned")
        }
        guard RideSharing.isUsingOwn else {
            return trains
        }
        self.located = (status.leg, found.train)
        var shown = trains
        shown[status.leg] = found.train
        return shown
    }
    private func finishScores() {
        if let leg = self.scorer?.leg, let scores = self.scorer?.finish(), !scores.isEmpty {
            RideSharing.shared.add(scores, on: leg)
        }
        self.scorer = nil
    }
    private func forgetLocation() {
        self.finishScores()
        self.estimator = nil
        self.located = nil
    }
    
    // MARK: Changing trains
    
    /// - Parameter notice: what to tell someone who didn't do this themselves.
    private func change(to plan: LiveTripPlan, notice: LiveNotice? = nil) {
        guard !self.isEnding, let old = self.plan else {
            return
        }
        TripLog.add("CHANGE \(notice?.title ?? "by hand"): \(Self.describe(plan))")
        let known = Dictionary(zip(old.legs, self.trains).map({ ($0.trip + $0.day + $0.from.station, $1) }), uniquingKeysWith: { first, _ in first })
        self.trains = zip(plan.legs, ArrivalDataManager.shared.liveTrains(for: plan)).map({leg, latest in
            guard let before = known[leg.trip + leg.day + leg.from.station] ?? nil else {
                return latest
            }
            return latest.map({ before.updated(with: $0) }) ?? before
        })
        if (!plan.legs.contains(where: { self.estimator?.isFor($0) == true })) {
            self.forgetLocation()
        }
        let status = plan.status(trains: self.trains, at: Self.now)
        withAnimation {
            self.plan = plan
            self.status = status
            self.better = nil
            // Still right if that train is, such as when all that changed is that someone got on the one before
            if let backup = self.backup, !plan.legs.contains(where: { $0.trip == backup.trip }) {
                self.backup = nil
            }
        }
        self.waitingNotice = nil
        self.lastBetterSearch = .now
        self.backupSearch = nil
        self.save()
        Task {
            await self.findBackup()
        }
        LiveUpdates.shared.changeTrip(plan)
        TripSharing.shared.change(to: plan)
        if let notice = notice {
            WatchLink.shared.tell(notice)
        }
        WatchLink.shared.update()
        if let notice = notice, self.isOpen {
            TripBuzz.notifyInApp(notice)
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
        return !self.isEnding && self.plan == plan && self.status?.phase != .arrived
    }
    /// Compares where someone is with where the trains are.
    private func followLocation() async {
        guard let plan = self.plan, let status = self.status, status.phase != .arrived, let spot = self.locator.spot else {
            return
        }
        if (self.lastLoggedSpot.timeIntervalSinceNow < -30) {
            self.lastLoggedSpot = .now
            let closest = ArrivalDataManager.shared.places.map({ ($0.key, $0.value.distance(to: spot.place)) }).min(by: { $0.1 < $1.1 })
            TripLog.add("location within \(Int(spot.accuracy)) m, \(Self.now - spot.time) s old, \(closest.map({ "\(Int($0.1)) m from \($0.0)" }) ?? "")")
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
        let finding = self.follower.look(spot, planned: planned, others: runs.filter({ !isPlanned($0) }), places: ArrivalDataManager.shared.places, at: Self.now)
        if let finding = finding {
            TripLog.add("FOUND \(finding), within \(Int(spot.accuracy)) m")
        }
        switch finding {
        case .boarded:
            Usage.count(.noticedAboard)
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
        TripLog.add("ANSWER \(isOnTrain ? "on the train" : "missed it")")
        Usage.count(isOnTrain ? .aboard : .missed)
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
                self.mark(.missed)
                self.mark(.stuck)
                let notice = LiveNotice(title: "There are no more trains", body: "Nothing else goes from \(leg.from.name) to \(plan.to.name) for now.")
                if (self.isOpen) {
                    TripBuzz.notifyInApp(notice)
                } else {
                    self.alert(notice, status: status)
                }
            }
            return
        }
        if (!isCertain) {
            Usage.count(.noticedMissed)
        }
        self.mark(.missed)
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
        if (isNoticed) {
            Usage.count(.noticedOther)
            self.mark(.noticed)
        } else if (leg.trip != plan.legs[status.leg].trip || leg.day != plan.legs[status.leg].day) {
            Usage.count(.switched)
            self.mark(.chose)
            let sooner = status.finishes - new.status(trains: ArrivalDataManager.shared.liveTrains(for: new), at: Self.now).finishes
            if (abs(sooner) >= 60) {
                self.mark(sooner > 0 ? .sooner : .later)
            }
        }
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
        switch problem {
        case .canceled:
            self.mark(.canceled)
        case .skipped:
            self.mark(.skipped)
        case .missed:
            self.mark(.connection)
        }
        let leg = plan.legs[status.leg]
        var found: LiveTripPlan?
        if (problem == .missed), let missed = plan.missedAfterShuttle(from: status.leg, trains: self.trains, at: Self.now) {
            found = await ArrivalDataManager.shared.replan(plan, afterShuttle: missed.leg, arrives: Date(timeIntervalSince1970: TimeInterval(missed.arrives)))
        } else if (status.phase == .riding) {
            let next = self.visits(leg: status.leg).firstIndex(where: { !$0.hasLeft && !$0.isSkipped }).map({ leg.stops[max(1, $0)].station })
            found = await ArrivalDataManager.shared.replan(plan, from: status.leg, aboard: leg.trip, day: leg.day, next: next)
            if (leg.isBoarded == true) {
                found = found?.boarding(status.leg)
            }
        } else {
            found = await ArrivalDataManager.shared.replan(plan, waitingFor: status.leg)
        }
        guard let new = found, self.isStill(plan), new != plan, new.status(trains: ArrivalDataManager.shared.liveTrains(for: new), at: Self.now).problem == nil else {
            // The first tries can be too early, before BART has said how the other trains are doing
            self.failedFixes += self.isStill(plan) ? 1 : 0
            if (self.failedFixes >= 3) {
                self.mark(.stuck)
            }
            return
        }
        self.failedFixes = 0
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
        Usage.count(.replanned)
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
    /// The train that a miss would matter for: the one someone waits for, or the one they change to next.
    private var backupLeg: Int? {
        guard self.isOpen, let plan = self.plan, let status = self.status, status.problem == nil, status.phase != .arrived else {
            return nil
        }
        let index = status.phase == .riding ? status.leg + 1 : status.leg
        return plan.legs.indices.contains(index) && !plan.legs[index].isConnector ? index : nil
    }
    /// Looks up what missing that train would cost. This can be called often, and at the same time as other things.
    private func findBackup() async {
        guard let plan = self.plan, let index = self.backupLeg else {
            self.backupSearch = nil
            if (self.backup != nil) {
                self.backup = nil
            }
            return
        }
        let trip = plan.legs[index].trip
        if let last = self.backupSearch, last.trip == trip, last.isOver > .now {
            return
        }
        self.backupSearch = (trip, .now + 30)
        await ArrivalDataManager.shared.loadData()
        // Before the predictions are there it only goes by the schedule, so it looks again soon
        let isEarly = ArrivalDataManager.shared.isLoadingTrains
        let departs = plan.visits(leg: index, train: self.trains.indices.contains(index) ? self.trains[index] : nil, at: Self.now)[0].departs
        let found = await ArrivalDataManager.shared.backup(for: plan, leg: index, departs: Date(timeIntervalSince1970: TimeInterval(departs)))
        // The trip can have changed meanwhile, but this is only about the one train
        guard let current = self.plan, let leg = self.backupLeg, current.legs[leg].trip == trip, current.legs[leg].from.station == plan.legs[index].from.station, current.to.station == plan.to.station else {
            return
        }
        if (found == nil || isEarly) {
            self.backupSearch = (trip, .now + 5)
        }
        let backup = found.map({ Backup(trip: trip, departs: $0.departs, arrives: $0.arrives) })
        if (self.backup != backup) {
            withAnimation {
                self.backup = backup
            }
            self.save()
        }
    }
    func takeBetter() {
        if let better = self.better {
            Usage.count(.quicker)
            self.mark(.quicker)
            self.change(to: better)
        }
    }
    
    // MARK: Details
    
    /// When a train is expected at each of its stops.
    func visits(leg: Int) -> [LiveTripPlan.Visit] {
        let trains = self.shownTrains
        return self.plan?.visits(leg: leg, train: trains.indices.contains(leg) ? trains[leg] : nil, at: Self.now) ?? []
    }
    /// Getting from one train to the next, after train number `leg`.
    func connection(after leg: Int) -> LiveTripStatus.Connection? {
        return self.plan?.connection(after: leg, trains: self.shownTrains, at: Self.now)
    }
    /// How far along the trip is, for when the app may not have been open for a while. Nil without a trip.
    func latest() async -> (plan: LiveTripPlan, status: LiveTripStatus)? {
        guard self.plan != nil else {
            return nil
        }
        try? await ArrivalDataManager.shared.prepare()
        await ArrivalDataManager.shared.loadData()
        await ArrivalDataManager.shared.prepareRealtime()
        self.updateStatus()
        guard let plan = self.plan, let status = self.status else {
            return nil
        }
        return (plan, status)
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
        guard !self.isEnding, let plan = self.plan, let data = try? JSONEncoder().encode(Saved(plan: plan, trains: self.trains, marks: self.marks.sorted(), due: self.due, began: self.began, delays: self.delays, backup: self.backup, estimator: self.estimator, coverage: self.coverage)) else {
            return
        }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
    private func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
