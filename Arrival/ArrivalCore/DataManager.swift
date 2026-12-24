//
//  DataManager.swift
//  ArrivalCore
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import ArrivalGTFS
import ArrivalLive


public class ArrivalDataManager {
    public static let shared = ArrivalDataManager()
    
    /// Keeps the schedule on this device up to date, straight from BART.
    private let feed: GTFSFeedStore
    public let rt: RTManager
    
    /// Called on the main thread when there are new predictions, or when the old ones are no longer worth showing.
    public var rtUpdateHandler: @MainActor (RealtimeState)->() = {_ in }
    /// Called on the main thread after every attempt to get predictions.
    public var rtSourceHandler: @MainActor (RealtimeSource)->() = {_ in }
    
    public var stations: StationsDB {
        return self.schedule?.db.stations ?? StationsDB(from: [])
    }
    
    private let scheduleLock = NSLock()
    private var currentSchedule: ArrivalGTFSCore? = nil
    /// The schedule in use. It is replaced, never changed, so it is safe to read from any task.
    private var schedule: ArrivalGTFSCore? {
        get { self.scheduleLock.withLock { self.currentSchedule } }
        set { self.scheduleLock.withLock { self.currentSchedule = newValue } }
    }
    
    /// The only station whose trains are in the schedule so far, or nil once all of it is there.
    private var boardStation: String? = nil
    private var waitingForSchedule: [CheckedContinuation<Void, Never>] = []
    private var scheduleLoad: Task<Void, Never>? = nil
    /// The schedule that comes after this one, if BART has published it already. Its trains are only added to the schedule in
    /// use once someone needs them, because most people never look that far ahead.
    private var nextSchedule: GTFSFeedStore.Next? = nil
    /// The one whose trains were added.
    private var addedSchedule: GTFSFeedStore.Next? = nil
    private var nextLoad: Task<Void, Never>? = nil
    /// How much there is in the schedule in use, without the next one.
    private var scheduleSize = (stations: 0, routes: 0, trips: 0, stopTimes: 0)
    private var boardsSave: Task<Void, Never>? = nil
    /// The only station the predictions in use were matched with, or nil if it was the whole schedule.
    private var realtimeStation: String? = nil
    /// Whether all but one station's trains could still be missing, so that finding nothing about a train means nothing.
    public var isLoadingTrains: Bool {
        return self.scheduleLock.withLock { self.currentSchedule == nil || self.boardStation != nil || self.realtimeStation != nil }
    }
    
    private var currentRealtime: RealtimeUpdates? = nil
    /// What trips are planned around. Replaced as a whole, like the schedule.
    private var realtime: RealtimeUpdates? {
        get { self.scheduleLock.withLock { self.currentRealtime } }
        set { self.scheduleLock.withLock { self.currentRealtime = newValue } }
    }
    
    /// What is added to BART's times, because trains usually leave later than it says. Arrival's server keeps it up to date.
    private var currentCorrection = PredictionCorrection.standard
    var correction: PredictionCorrection {
        return self.scheduleLock.withLock { self.currentCorrection }
    }
    private let correctionFile: URL
    /// Whether it's time to ask the server for a newer one. It only learns once a day, but can also be turned off.
    public var isCorrectionOld: Bool {
        let changed = (try? FileManager.default.attributesOfItem(atPath: self.correctionFile.path))?[.modificationDate] as? Date
        return changed.map({ abs($0.timeIntervalSinceNow) > 15 * 60 }) ?? true
    }
    /// Uses what the server says from the next predictions on, and keeps it for when there is no connection.
    /// - Returns: whether it could be used.
    @discardableResult
    public func setCorrection(_ data: Data) -> Bool {
        guard let correction = try? JSONDecoder().decode(PredictionCorrection.self, from: data), correction.isValid else {
            return false
        }
        self.scheduleLock.withLock {
            self.currentCorrection = correction
        }
        try? FileManager.default.createDirectory(at: self.correctionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: self.correctionFile, options: .atomic)
        return true
    }
    
    /// What to add for each train right now, by how it's going. Never kept, since it's only good for a few minutes.
    private var currentLiveCorrections: LiveCorrections? = nil
    /// Used from the next predictions on.
    /// - Returns: whether the server has any. It doesn't while it goes by `correction` alone.
    @discardableResult
    public func setLiveCorrections(_ data: Data) -> Bool {
        let found = try? JSONDecoder().decode(LiveCorrections.self, from: data)
        self.scheduleLock.withLock {
            self.currentLiveCorrections = found
        }
        // An empty list of rides can have some in it a minute later
        return found.map({ !$0.trains.isEmpty || $0.rides != nil }) ?? false
    }
    /// How late trains are without what phones on them say, by `StopTime.id`. Only has those where that changes something.
    private var currentWithoutRides: [String: RealtimeUpdates.Delay] = [:]
    var withoutRides: [String: RealtimeUpdates.Delay] {
        return self.scheduleLock.withLock { self.currentWithoutRides }
    }
    /// - Parameter date: when BART made the predictions they are for.
    private func liveCorrections(at date: Date) -> (trains: [String: [String: Int]], rides: [String: RideShift]) {
        return self.scheduleLock.withLock {
            // Turned off for this kind of build
            guard let live = self.currentLiveCorrections, self.currentCorrection != .none, abs(Int(date.timeIntervalSince1970) - live.time) < LiveCorrections.lasts else {
                return ([:], [:])
            }
            return (live.trains, live.rides ?? [:])
        }
    }
    
    /// Predictions soon stop being live, but a late train is usually still late a while after. Older than that, they
    /// are worse than none.
    var recentRealtime: RealtimeUpdates? {
        return self.realtime.flatMap({ self.isUsable($0.day) ? $0 : nil })
    }
    /// Whether BART made its predictions recently enough to call them live.
    var isRealtimeLive: Bool {
        return (self.realtime?.day.timeIntervalSince(self.clock()) ?? -.infinity) > -5 * 60
    }
    /// How late a train is expected to be at one of its stops. BART only predicts today's trains.
    func delay(of stopTimeId: String, on serviceDay: Date) -> RealtimeUpdates.Delay? {
        return self.isToday(serviceDay) ? self.recentRealtime?.delays[stopTimeId] : nil
    }
    /// The same, but goes by the stop before if BART says nothing about this one. It never does for SFO on the trains that go on to
    /// Millbrae, for example. Station boards and trip plans do this too.
    func expectedDelay(of stopTimeId: String, trip: String, on serviceDay: Date) -> RealtimeUpdates.Delay? {
        if let known = self.delay(of: stopTimeId, on: serviceDay) {
            return known
        }
        guard self.isToday(serviceDay), let realtime = self.recentRealtime, let stops = self.schedule?.db.stopTimes.byTripID(trip), let index = stops.firstIndex(where: { $0.id == stopTimeId }) else {
            return nil
        }
        // The trains on both sides of Pittsburg/Bay Point have the same trip, but the one from Antioch being late says nothing about the other
        let isMain = !TripPlan.connectorStations.contains(stops[index].stopId)
        return TrainRules.lastKnown(before: index, { isMain && TripPlan.connectorStations.contains(stops[$0].stopId) ? nil : realtime.delays[stops[$0].id]?.departure }).map({ .init(arrival: $0, departure: $0) })
    }
    /// The platforms trains are really using, by stop time. BART only lists them for today's trains.
    private var currentPlatforms: [String: String] = [:]
    func platform(of stopTimeId: String) -> String? {
        return self.scheduleLock.withLock { self.currentPlatforms[stopTimeId] }
    }
    /// Whether BART has canceled a train, or nil if there are no recent predictions for that day.
    func isCanceled(tripId: String, on serviceDay: Date) -> Bool? {
        guard self.isToday(serviceDay), let realtime = self.recentRealtime else {
            return nil
        }
        return realtime.cancelledTrips.contains(tripId)
    }
    /// Whether a train won't stop at one of its stops.
    func isSkipped(stopTimeId: String, on serviceDay: Date) -> Bool {
        return self.isToday(serviceDay) && self.recentRealtime?.skippedStops.contains(stopTimeId) == true
    }
    private func isUsable(_ predicted: Date) -> Bool {
        return predicted.timeIntervalSince(self.clock()) > -30 * 60
    }
    private func isToday(_ serviceDay: Date) -> Bool {
        return serviceDay.isInServiceDay(of: self.clock())
    }
    /// The time that predictions are looked at. Tests go back to when theirs were recorded.
    var clock: () -> Date = { .now }
    /// What BART sent last, to go through again when there is more of the schedule to match it with.
    private var lastFeed: TransitRealtime_FeedMessage? = nil
    private var realtimeUpdate: Task<Void, Never>? = nil
    private var lastRealtimeUpdate = Date.distantPast
    
    /// Gets BART's latest predictions. Works before the schedule has loaded.
    public func updateRealtime() async {
        let update: Task<Void, Never>? = self.scheduleLock.withLock {
            if let update = self.realtimeUpdate {
                return update
            }
            // They were only just updated
            guard self.lastRealtimeUpdate.timeIntervalSinceNow < -5 else {
                return nil
            }
            self.realtimeUpdate = Task {
                await self.fetchRealtime()
                self.scheduleLock.withLock {
                    self.realtimeUpdate = nil
                }
            }
            return self.realtimeUpdate
        }
        await update?.value
    }
    private func fetchRealtime() async {
        let result = await self.rt.update()
        // Not the predictions in use, because those might still be waiting for the schedule
        let made: Date? = self.scheduleLock.withLock {
            if (result == .updated) {
                self.lastRealtimeUpdate = .now
            }
            return self.lastFeed.map(self.madeAt)
        }
        // Without a connection the last ones stay, until they are too old
        if (self.realtime != nil && self.recentRealtime == nil) {
            self.realtime = nil
            await self.rtUpdateHandler(RealtimeState())
        }
        await self.rtSourceHandler(Self.source(after: result, saved: made.flatMap({ self.isUsable($0) ? $0 : nil })))
    }
    /// BART says when it made its predictions, which can be a while ago if something is wrong on its side.
    private func madeAt(_ feed: TransitRealtime_FeedMessage) -> Date {
        let now = self.clock()
        return feed.header.hasTimestamp ? min(Date(timeIntervalSince1970: TimeInterval(feed.header.timestamp)), now) : now
    }
    private static func source(after result: RealtimeResult, saved: Date?) -> RealtimeSource {
        let age = saved.map({ -$0.timeIntervalSinceNow }) ?? .infinity
        switch result {
        case .offline:
            return .offline(saved: saved)
        case .updated:
            // BART can answer with predictions it made a while ago
            return age < 5 * 60 ? .live : .unavailable(saved: saved)
        case .failed:
            // One failure isn't worth mentioning
            return age < 90 ? .live : .unavailable(saved: saved)
        }
    }
    /// Starts with the predictions from the last time there was a connection, until there are new ones.
    public func useSavedRealtime() async {
        await self.rt.useSaved()
    }
    
    private static var scheduleDirectory: URL {
        return self.sharedDirectory.appendingPathComponent("Schedule", isDirectory: true)
    }
    private static var supportDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        // Without a sandbox every app shares that folder
        return support.appendingPathComponent("Arrival", isDirectory: true)
        #else
        return support
        #endif
    }
    /// Where Arrival's own files are kept.
    static let sharedDirectory: URL = {
        let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.ronanfuruta.arrival")
        #if os(macOS)
        // A Mac names the folder even if this app isn't allowed to use it
        guard let folder = shared, (try? Data().write(to: folder.appendingPathComponent(".arrival-mac"))) != nil else {
            return ArrivalDataManager.supportDirectory
        }
        #endif
        return shared ?? ArrivalDataManager.supportDirectory
    }()
    
    /// The app uses `shared`. Tests make their own, so they don't get in its way.
    init(directory: URL = ArrivalDataManager.scheduleDirectory, realtime: RTManager = RTManager(directory: ArrivalDataManager.sharedDirectory.appendingPathComponent("Live", isDirectory: true)), feed: GTFSFeedStore? = nil, correctionFile: URL = ArrivalDataManager.sharedDirectory.appendingPathComponent("Live/correction.json")) {
        self.feed = feed ?? GTFSFeedStore(directory: directory)
        self.rt = realtime
        self.correctionFile = correctionFile
        if let data = try? Data(contentsOf: correctionFile), let saved = try? JSONDecoder().decode(PredictionCorrection.self, from: data), saved.isValid {
            self.currentCorrection = saved
        }
        self.rt.setHandler(handle: {[weak self] feed in
            await self?.handleRTUpdate(feed)
        })
    }
    /// - Parameter station: the only station whose trains are in it, or nil if it is the whole schedule.
    /// - Parameter added: the next schedule, if its trains are in it too, and `base` is the schedule they were added to.
    private func setSchedule(_ db: GTFSDB, onlyFor station: String? = nil, with added: GTFSFeedStore.Next? = nil, addedTo base: ArrivalGTFSCore? = nil) async {
        let schedule = ArrivalGTFSCore(db: db)
        // Enough to fill the screen when only one direction is shown
        schedule.defaultResultLength = 30
        let (waiting, feed) = self.scheduleLock.withLock {() -> ([CheckedContinuation<Void, Never>], TransitRealtime_FeedMessage?) in
            // The whole schedule can finish first, when Siri and the app both start loading
            if (station != nil && self.currentSchedule != nil && self.boardStation == nil) {
                return ([], nil)
            }
            // It was updated in the meantime
            if (base != nil && self.currentSchedule !== base) {
                return ([], nil)
            }
            self.currentSchedule = schedule
            self.boardStation = station
            self.addedSchedule = added
            if (added == nil) {
                self.scheduleSize = (db.stations.all.count, db.routes.all.count, db.trips.all.count, db.stopTimes.all.count)
            }
            let waiting = station == nil ? self.waitingForSchedule : []
            if (station == nil) {
                self.waitingForSchedule = []
            }
            return (waiting, self.lastFeed)
        }
        if let feed = feed {
            await self.handleRTUpdate(feed)
        }
        if (station == nil) {
            self.scheduleLock.withLock {
                self.realtimeStation = nil
            }
        }
        waiting.forEach({ $0.resume() })
    }
    /// The whole schedule. Waits for it if only one station's trains have loaded.
    func wholeSchedule() async -> ArrivalGTFSCore? {
        await withCheckedContinuation({continuation in
            let isReady = self.scheduleLock.withLock {
                if (self.boardStation == nil) {
                    return true
                }
                self.waitingForSchedule.append(continuation)
                return false
            }
            if (isReady) {
                continuation.resume()
            }
        })
        return self.schedule
    }
    /// The whole schedule, along with the next one if that has started by some time.
    func wholeSchedule(until time: Date) async -> ArrivalGTFSCore? {
        var schedule = await self.wholeSchedule()
        while (self.needsNextSchedule(until: time)) {
            await self.addNextSchedule()
            schedule = await self.wholeSchedule()
        }
        return schedule
    }
    private func needsNextSchedule(until time: Date) -> Bool {
        return self.scheduleLock.withLock {
            guard let next = self.nextSchedule else {
                return false
            }
            return time >= next.start && self.addedSchedule != next
        }
    }
    /// Only does so once at a time, so anything that needs it can call this.
    private func addNextSchedule() async {
        let load: Task<Void, Never> = self.scheduleLock.withLock {
            if let load = self.nextLoad {
                return load
            }
            let load = Task {
                let (base, next) = self.scheduleLock.withLock { (self.currentSchedule, self.nextSchedule) }
                if let base = base, let next = next, let db = await self.feed.addingNext(to: base.db) {
                    await self.setSchedule(db, with: next, addedTo: base)
                } else {
                    // Can't be read, so there's nothing to wait for
                    self.scheduleLock.withLock {
                        if (self.nextSchedule == next) {
                            self.nextSchedule = nil
                        }
                    }
                }
                self.scheduleLock.withLock {
                    self.nextLoad = nil
                }
            }
            self.nextLoad = load
            return load
        }
        await load.value
    }
    /// Finds out whether there is a next schedule, without loading it.
    private func findNextSchedule() async {
        let next = await self.feed.next()
        self.scheduleLock.withLock {
            self.nextSchedule = next
        }
    }
    /// Looks for trains, and only in the next schedule too if that could have some.
    /// - Parameter time: when to look from.
    /// - Parameter reach: how far a search goes before it looks any further.
    /// - Parameter search: finds nothing if there are no trains.
    private func search<Found>(from time: Date, reaching reach: TimeInterval = 4 * 60 * 60, _ search: (ArrivalGTFSCore) async -> [Found]) async -> [Found] {
        guard let schedule = await self.wholeSchedule(until: time + reach) else {
            return []
        }
        let found = await search(schedule)
        guard found.isEmpty, let longer = await self.wholeSchedule(until: time + 36 * 60 * 60), longer !== schedule else {
            return found
        }
        return await search(longer)
    }
    /// Loads only one station's trains, to have something to show while `loadData()` does the rest.
    /// - Parameter station: picks one of the stations.
    /// - Returns: that station, or nil if this isn't possible yet, such as the first time the app opens.
    public func loadBoard(for station: @escaping @Sendable ([Stop]) -> Stop?) async -> Stop? {
        guard self.schedule == nil, let db = await self.feed.loadBoard(for: station), let chosen = station(db.stations.all) else {
            return nil
        }
        await self.setSchedule(db, onlyFor: chosen.stopId)
        return chosen
    }
    /// Loads the schedule saved on this device. Works offline.
    /// Only does so once, so anything that needs it can call this.
    public func loadData() async {
        let load: Task<Void, Never> = self.scheduleLock.withLock {
            if let load = self.scheduleLoad {
                return load
            }
            let load = Task {
                await self.loadSchedule()
            }
            self.scheduleLoad = load
            return load
        }
        await load.value
    }
    private func loadSchedule() async {
        let db = await self.feed.load()
        await self.findNextSchedule()
        await self.setSchedule(db)
        self.saveBoards(db)
        print("init with", self.stations.all.count)
    }
    /// Gets ready for `loadBoard(for:)` the next time the app opens.
    private func saveBoards(_ db: GTFSDB) {
        let save = Task(priority: .utility) {
            do {
                try await self.feed.saveBoards(for: db)
            } catch {
                print("error saving boards", error)
            }
        }
        self.scheduleLock.withLock {
            self.boardsSave = save
        }
    }
    /// Waits until everything about the schedule is saved, for when the app only runs for a short time.
    public func finishSaving() async {
        await self.scheduleLock.withLock({ self.boardsSave })?.value
    }
    /// When BART was last successfully asked for a new schedule.
    public func lastScheduleCheck() async -> Date? {
        return await self.feed.status()?.lastChecked
    }
    /// Downloads BART's latest schedule if there is a new one. Checks at most once an hour, so it can be called often.
    /// - Parameter force: check now, even if it was checked in the last hour.
    /// - Parameter onStage: called as the update moves along, from any thread.
    /// - Returns: whether the schedule in use changed.
    public func checkForUpdates(force: Bool = false, onStage: @escaping @Sendable (GTFSUpdateStage) -> Void) async throws -> Bool {
        let updated = try await self.feed.update(force: force, onStage: onStage)
        await self.findNextSchedule()
        guard let db = updated else {
            // BART published the next one again after it was added, so start over without the old one
            if (self.scheduleLock.withLock({ self.addedSchedule != nil && self.addedSchedule != self.nextSchedule })) {
                await self.setSchedule(await self.feed.load())
            }
            return false
        }
        await self.setSchedule(db)
        self.saveBoards(db)
        print("schedule updated")
        return true
    }
    /// What is stored on this device.
    public func scheduleSummary() async -> ScheduleSummary? {
        guard await self.wholeSchedule() != nil, let status = await self.feed.status() else {
            return nil
        }
        let size = self.scheduleLock.withLock { self.scheduleSize }
        return ScheduleSummary(status: status, stations: size.stations, routes: size.routes, trips: size.trips, stopTimes: size.stopTimes)
    }
    
    /// BART's color for a line, available right away.
    public func routeColor(id: String) -> String? {
        return self.schedule?.db.routes.byRouteID(id)?.routeColor
    }
    func routeNamed(_ id: String) -> Route? {
        return self.schedule?.db.routes.byRouteID(id)
    }
    public func route(id: String) async -> Route? {
        return self.schedule?.db.routes.byRouteID(id)
    }
    /// The lines at a station, available right away. Has one route for each color, rather than one for each direction.
    public func lines(stopId: String) -> [Route] {
        var colors: Set<String> = []
        // Buses only stand in for trains now and then, so they aren't one of the station's lines
        return (self.schedule?.db.routes.byStopID(stopId) ?? []).filter({ $0.routeType != .bus && colors.insert($0.routeColor ?? "").inserted })
    }
    
    public func trains(from station: Stop, at: Date) async -> [Arrival] {
        func trains(in schedule: ArrivalGTFSCore) async -> [Arrival] {
            return await schedule.arrivals(for: station, at: at, realtime: self.recentRealtime, pastNight: true).compactMap {time in
                guard let trip = schedule.db.trips.byTripID(time.tripId), let route = schedule.db.routes.byRouteID(trip.routeId) else {
                    return nil
                }
                return Arrival(type: .train(.init(stopTime: time, trip: trip, route: route)))
            }
        }
        // Something to show while the rest loads
        if let board = self.scheduleLock.withLock({ self.boardStation == station.stopId ? self.currentSchedule : nil }) {
            return await trains(in: board)
        }
        return await self.search(from: at, reaching: ArrivalGTFSCore.nightAhead, trains)
    }
    /// The setting for how many more minutes someone wants to get to another platform, except across the same island.
    public static let extraTransferMinutesKey = "extraTransferMinutes"
    /// Read every time, so that Siri and trips that are going on follow it too.
    var extraTimeToChange: TimeInterval {
        return TimeInterval(max(0, UserDefaults.standard.integer(forKey: Self.extraTransferMinutesKey)) * 60)
    }
    public func tripPlans(from: Stop, to: Stop, time: TripTime, count: Int = 5) async -> [Arrival] {
        let paths: [[Connection]]
        let realtime = self.recentRealtime, extra = self.extraTimeToChange
        switch time.type {
        case .now:
            paths = await self.search(from: .now, { await $0.findPaths(from: from, to: to, at: .now, count: count, realtime: realtime, extraTimeToChange: extra) })
        case .leave:
            let start = max(time.time, .now)
            paths = await self.search(from: start, { await $0.findPaths(from: from, to: to, at: start, count: count, realtime: realtime, extraTimeToChange: extra) })
        case .arrive:
            paths = await self.wholeSchedule(until: time.time)?.findPaths(from: from, to: to, arriveBy: time.time, count: count, realtime: realtime, extraTimeToChange: extra) ?? []
        }
        return paths.compactMap {connections in
            guard connections.count > 0 else {
                return nil
            }
            return Arrival(type: .tripPlan(.init(connections: connections)))
        }
    }
    /// Makes sure that the trains of a day can be looked up by id, for ones that were saved before the app opened.
    /// - Parameter day: noon on that day of service.
    func loadTrains(on day: Date) async {
        _ = await self.wholeSchedule(until: day)
    }
    public func trip(tripId: String) async -> Trip? {
        return await self.wholeSchedule()?.db.trips.byTripID(tripId)
    }
    public func stopTimes(for tripId: String) async -> [StopTime] {
        return await self.wholeSchedule()?.db.stopTimes.byTripID(tripId) ?? []
    }
    public func stopTime(by id: String) async -> StopTime? {
        return await self.wholeSchedule()?.db.stopTimes.byStopTimeID(id)
    }
    
    /// Finds the scheduled trip for a train that BART reports under a number that isn't in the schedule.
    private static func scheduledTrip(for update: TransitRealtime_TripUpdate, in schedule: ArrivalGTFSCore) -> Trip? {
        let stops = update.stopTimeUpdate.filter({ $0.departure.time > 0 }).map({ (platform: $0.stopID, leaves: Int($0.departure.time) - Int($0.departure.delay)) })
        let trip = TrainRules.scheduledTrain(for: stops, departures: {platform, time in
            schedule.departures(from: platform, around: Date(timeIntervalSince1970: TimeInterval(time))).map({ ($0.tripId, Int($0.departs.timeIntervalSince1970)) })
        })
        return trip.flatMap({ schedule.db.trips.byTripID($0) })
    }
    
    /// How much later than the published time BART expects a train.
    /// - Parameters:
    ///   - time: when BART expects it (a Unix time), or 0 if it doesn't say.
    ///   - published: the time in the schedule, such as "24:30:00".
    ///   - reported: the delay by BART's own timetable.
    ///   - isScheduled: whether it's certain that this is the train in the schedule.
    static func delay(_ time: Int64, from published: String, on day: Date, reported: Int32, isScheduled: Bool) -> Int32 {
        guard time > 0 else {
            return reported
        }
        let delay = Int32(clamping: time - Int64(Date(bartTime: published, on: day).timeIntervalSince1970))
        // The timetables are never this different, so it's from another day of service
        return isScheduled && abs(Int64(delay) - Int64(reported)) > 10 * 60 ? reported : delay
    }
    
     func handleRTUpdate(_ feedMessage: TransitRealtime_FeedMessage) async {
         //print(feedMessage)
         let (isNewest, schedule, onlyStation) = self.scheduleLock.withLock {() -> (Bool, ArrivalGTFSCore?, String?) in
             // Saved predictions can turn up after newer ones
             if let last = self.lastFeed, last.header.timestamp > feedMessage.header.timestamp {
                 return (false, self.currentSchedule, self.boardStation)
             }
             self.lastFeed = feedMessage
             return (true, self.currentSchedule, self.boardStation)
         }
         guard isNewest, let schedule = schedule else {
             // Without a schedule yet, it is used as soon as there is one to match it with
             return
         }
         let predicted = self.madeAt(feedMessage)
         guard self.isUsable(predicted) else {
             print("ignoring old realtime updates from", predicted)
             return
         }
         var rtStopTimes: [String: StopTimeUpdate] = [:]
         var platforms: [String: String] = [:]
         var updates = RealtimeUpdates(day: predicted)
         var withoutRides: [String: RealtimeUpdates.Delay] = [:]
         let correction = self.correction, own = self.liveCorrections(at: predicted)
         let tripUpdates = feedMessage.entity.filter({ $0.hasTripUpdate }).map({ $0.tripUpdate })
         let isScheduled = {(update: TransitRealtime_TripUpdate) in schedule.db.trips.byTripID(update.trip.tripID) != nil }
         // Scheduled trips first, since what BART says about those is certain
        for update in tripUpdates.filter(isScheduled) + tripUpdates.filter({ !isScheduled($0) }) {
            if (update.trip.scheduleRelationship == .canceled) {
                updates.cancelledTrips.insert(update.trip.tripID)
                continue
            }
           // print("handling", update)
           let known = schedule.db.trips.byTripID(update.trip.tripID)
           guard let trip = known ?? Self.scheduledTrip(for: update, in: schedule) else {
               continue
           }
           let line = schedule.db.routes.byRouteID(trip.routeId)?.routeShortName
           var train = CorrectedTrain(correction, line: line, own: own.trains[update.trip.tripID], ride: own.rides[update.trip.tripID])
           // The same without phones, to go by someone's own location and to find out how good that is
           var plain = own.rides[update.trip.tripID].map({ _ in CorrectedTrain(correction, line: line, own: own.trains[update.trip.tripID]) })
           let trainType = TrainType(rawValue: update.vehicle.label) ?? .unknown
           
           // BART identifies updates by trip and platform, without a stop sequence
           let tripStopTimes = schedule.db.stopTimes.byTripID(trip.tripId) ?? []
           update.stopTimeUpdate.forEach({stopTimeUpdate in
               guard stopTimeUpdate.hasStopID else {
                   return
               }
               let station = schedule.db.stations.stationID(forStop: stopTimeUpdate.stopID)
               guard let stopTime = tripStopTimes.first(where: {$0.stopId == station}) else {
                   return
               }
               let id = stopTime.id
               // At SFO some trains turn around, which the schedule has as two stops. BART gives one: when it gets to the first
               // and when it leaves the second
               let last = tripStopTimes.first(where: { $0.stopId == station && $0.stopSequence == stopTime.stopSequence + 1 })
               if (known == nil && updates.delays[id] != nil) {
                   return
               }
               if (stopTimeUpdate.scheduleRelationship == .skipped) {
                   updates.skippedStops.formUnion([id, last?.id].compactMap({ $0 }))
                   return
               }
               guard stopTimeUpdate.hasArrival || stopTimeUpdate.hasDeparture else {
                   return
               }
               // The feed can leave one out at the ends of a line
               var arrival = stopTimeUpdate.hasArrival ? stopTimeUpdate.arrival.delay : stopTimeUpdate.departure.delay
               var departure = stopTimeUpdate.hasDeparture ? stopTimeUpdate.departure.delay : stopTimeUpdate.arrival.delay
               // BART counts delays from a timetable of its own, about a minute later than the published one. So go by its times
               arrival = Self.delay(stopTimeUpdate.hasArrival ? stopTimeUpdate.arrival.time : stopTimeUpdate.departure.time, from: stopTime.arrivalTime, on: predicted, reported: arrival, isScheduled: known != nil)
               departure = Self.delay(stopTimeUpdate.hasDeparture ? stopTimeUpdate.departure.time : stopTimeUpdate.arrival.time, from: (last ?? stopTime).departureTime, on: predicted, reported: departure, isScheduled: known != nil)
               let arrives = Int(Date(bartTime: stopTime.arrivalTime, on: predicted).timeIntervalSince1970), departs = Int(Date(bartTime: (last ?? stopTime).departureTime, on: predicted).timeIntervalSince1970)
               let isFirst = stopTime.stopSequence == 0
               let given = (arrives: arrives + Int(arrival), departs: departs + Int(departure))
               func delays(_ train: inout CorrectedTrain) -> (arrival: Int32, departure: Int32) {
                   let shown = train.times(arrives: given.arrives, departs: given.departs, made: Int(predicted.timeIntervalSince1970), station: stopTime.stopId, isFirst: isFirst, isShuttle: known == nil)
                   let departure = Int32(clamping: (shown.departs ?? departs) - departs)
                   // The schedule can have a train arrive where it starts before it leaves there
                   return (isFirst && known != nil ? departure : Int32(clamping: (shown.arrives ?? arrives) - arrives), departure)
               }
               (arrival, departure) = delays(&train)
               if (plain != nil) {
                   let without = delays(&plain!)
                   withoutRides[id] = .init(arrival: TimeInterval(without.arrival), departure: TimeInterval(last == nil ? without.departure : without.arrival))
                   if let last = last {
                       withoutRides[last.id] = .init(arrival: TimeInterval(without.departure), departure: TimeInterval(without.departure))
                   }
               }
               func use(_ id: String, arrival: Int32, departure: Int32) {
                   platforms[id] = stopTimeUpdate.stopID
                   updates.delays[id] = .init(arrival: TimeInterval(arrival), departure: TimeInterval(departure))
                   rtStopTimes[id] = StopTimeUpdate(stopId: id, arrival: TimeInterval(arrival), departure: TimeInterval(departure), arrivalUncertaintity: TimeInterval(stopTimeUpdate.arrival.uncertainty), departureUncertaintity: TimeInterval(stopTimeUpdate.departure.uncertainty), trainType: trainType)
               }
               if let last = last {
                   use(id, arrival: arrival, departure: arrival)
                   use(last.id, arrival: departure, departure: departure)
               } else {
                   use(id, arrival: arrival, departure: departure)
               }
           })
        }
         print("realtime updates for", rtStopTimes.count, "stops")
         // Planned around too, since getting to another platform can take longer
         updates.platforms = platforms
         guard self.setRealtime(updates, madeAt: feedMessage.header.timestamp, withoutRides: withoutRides, for: schedule, onlyStation: onlyStation) else {
             return
         }
         await self.rtUpdateHandler(RealtimeState(stopTimes: rtStopTimes))
    }
    /// Starts using predictions, unless something newer turned up while they were being matched with the schedule.
    /// A new schedule goes through the last ones again by itself.
    /// - Returns: whether they are in use.
    func setRealtime(_ updates: RealtimeUpdates, madeAt timestamp: UInt64, withoutRides: [String: RealtimeUpdates.Delay] = [:], for schedule: ArrivalGTFSCore, onlyStation: String?) -> Bool {
        return self.scheduleLock.withLock {
            guard self.currentSchedule === schedule, (self.lastFeed?.header.timestamp ?? 0) <= timestamp else {
                return false
            }
            self.currentRealtime = updates
            self.currentWithoutRides = withoutRides
            self.currentPlatforms = updates.platforms
            self.realtimeStation = onlyStation
            return true
        }
    }
}

/// Where the predictions in use come from, and when BART made them if they were saved.
/// Nil when there are none, or they are too old to use.
public enum RealtimeSource: Equatable {
    case live
    case offline(saved: Date?)
    /// There is a connection, but nothing recent from BART.
    case unavailable(saved: Date?)
}

/// BART's latest predictions, by `StopTime.id`.
public struct RealtimeState {
    public var stopTimes: [String: StopTimeUpdate] = [:]
}

public struct ScheduleSummary {
    public let status: GTFSFeedStatus
    public let stations: Int
    public let routes: Int
    public let trips: Int
    public let stopTimes: Int
}

public enum TripType: String {
    case leave = "leave"
    case arrive = "arrive"
    case now = "now"
}

/// When someone wants to travel.
public struct TripTime: Equatable {
    public let type: TripType
    public let time: Date
    public init(type: TripType, time: Date = Date()) {
        self.type = type
        self.time = time
    }
}

public struct Arrival: Identifiable {
   public var id: String {
        switch self.type {
        case .train(let train):
            return train.id+"train"
        case .tripPlan(let plan):
            return plan.id+"plan"
        }
    }
    public var arrivalTime: Date {
        switch self.type {
        case .train(let train):
            return Date(bartTime: train.stopTime.arrivalTime, on: train.stopTime.serviceDay ?? .now)
        case .tripPlan(let plan):
            return plan.connections.first?.startTime ?? .now
        }
    }
     /// Noon on the day of service it is part of. That goes on until 3am.
    public var serviceDay: Date? {
        switch self.type {
        case .train(let train):
            return train.stopTime.serviceDay
        case .tripPlan(let plan):
            return plan.connections.first?.serviceDay
        }
    }
    /// Where the last trains of one day are followed by the first ones of the next.
    /// - Parameter arrivals: soonest first.
    /// - Parameter departure: when one leaves.
    /// - Returns: how long there are no trains, by the id of the first one after that.
    public static func nights(in arrivals: [Arrival], departure: (Arrival) -> Date) -> [String: TimeInterval] {
        return zip(arrivals, arrivals.dropFirst()).reduce(into: [:], {nights, pair in
            if let before = pair.0.serviceDay, let after = pair.1.serviceDay, before < after {
                nights[pair.1.id] = departure(pair.1).timeIntervalSince(departure(pair.0))
            }
        })
    }
   public var type: ArrivalType
    
    public init(type: ArrivalType) {
        self.type = type
    }
}
public enum ArrivalType {

    case train(Train)
    case tripPlan(TripPlan)
}

public struct Train: Identifiable {
    /// BART names each route for its direction, such as "Yellow-N". The trip's own direction is only a fallback,
    /// because BART marks Antioch trains that start at Millbrae as southbound.
    public var trainDirection: TrainDirection? {
        if let name = self.route.routeShortName {
            if (name.hasSuffix("-N")) {
                return .north
            } else if (name.hasSuffix("-S")) {
                return .south
            }
        }
        switch self.trip.directionId {
        case .travelInOneDirection:
            return .north
        case .travelInOppositeDirection:
            return .south
        case nil:
            return nil
        }
    }
    public let id: String 
    public let stopTime: StopTime
    public let trip: Trip
    public let route: Route
    public let direction: String
    
    public init(stopTime: StopTime, trip: Trip, route: Route) {
        self.stopTime = stopTime
        self.trip = trip
        self.route = route
        self.id = stopTime.id
        if (!stopTime.stopHeadsign.isEmpty && false) {
            self.direction = stopTime.stopHeadsign + "STOP"
        } else {
            self.direction = trip.destination
        }
    }
}

public struct TripPlan: Identifiable {
    public var id: String {
        return connections.first?.startStopTimeId ?? ""
    }
    public let connections: [Connection]
    public let steps: [TripPlanItem]
    public var time: TimeInterval {
        return  self.connections.last!.expectedEndTime.timeIntervalSince(self.connections.first!.expectedStartTime)
    }
    init(connections: [Connection]) {
        self.connections = connections
        
        // One ride for each train taken. BART's schedule has a single trip all the way to Antioch, but past
        // Pittsburg/Bay Point it is a separate, smaller train
        var rides: [[Connection]] = []
        for connection in connections {
            if let last = rides.last?.last, last.tripId == connection.tripId, !Self.changesToConnector(last, connection) {
                rides[rides.count - 1].append(connection)
            } else {
                rides.append([connection])
            }
        }
        
        var steps: [TripPlanItem] = []
        var arrived: Connection? = nil
        for ride in rides {
            if let arrived = arrived {
                steps.append(.tranfer(.init(station: ride[0].startStation, duration: ride[0].expectedStartTime.timeIntervalSince(arrived.expectedEndTime), isConnector: arrived.tripId == ride[0].tripId)))
            }
            steps.append(.ride(TripPlanRide(startStopTime: ride[0].startStopTimeId, intermediaryStopTimes: zip(ride, ride.dropFirst()).filter({ $0.startStation != $1.startStation }).map({ $1.startStopTimeId }), endStopTime: ride.last!.endStopTimeId, trip: ride[0].tripId, serviceDay: ride[0].serviceDay)))
            arrived = ride.last
        }
        self.steps = steps
    }
    
    /// The stations that only the train between Pittsburg/Bay Point and Antioch serves.
    static let connectorStations = TrainRules.shuttleStations
    
    /// Whether someone staying on the same trip has to change trains between two stops.
    private static func changesToConnector(_ arriving: Connection, _ leaving: Connection) -> Bool {
        return !Self.connectorStations.contains(leaving.startStation) && Self.connectorStations.contains(arriving.startStation) != Self.connectorStations.contains(leaving.endStation)
    }
    
}



public enum TripPlanItem: Identifiable {
    public var id: String {
        switch self {
        case .ride(let ride):
            return ride.startStopTime + ride.endStopTime
        case .tranfer(let description):
            return description.station + description.duration.description
        }
    }
    case ride(TripPlanRide)
    case tranfer(Transfer)
}

public struct TripPlanRide {
    public var startStopTime: String
    public var intermediaryStopTimes: [String]
    public var endStopTime: String
    public var trip: String
    /// Noon on the day of service this ride is on.
    public var serviceDay: Date
}
public struct Transfer {
    public var station: String
    public var duration: TimeInterval
    /// Whether this is to or from the Antioch train, which the schedule counts as part of the same trip. It meets the
    /// other train, and how long that takes isn't published.
    public var isConnector: Bool = false
}
public struct StopTimeUpdate {
    public var stopId: String
    public var arrival: TimeInterval
    public var departure: TimeInterval
    public var arrivalUncertaintity: TimeInterval
    public var departureUncertaintity: TimeInterval
    /// The train that stops here. Trips to and from Antioch use two different ones.
    public var trainType: TrainType
}
