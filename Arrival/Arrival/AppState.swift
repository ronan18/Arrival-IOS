//
//  AppState.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import SwiftUI
import CoreLocation
import Network
@MainActor
public class AppState: ObservableObject {
    @Published var arrivals: [Arrival] = [] {
        didSet {
            if (!self.arrivals.isEmpty), let launch = self.launch {
                self.launch = nil
                Usage.launched(in: -launch.timeIntervalSinceNow)
            }
            // Nothing should push trains out of the way
            if (!self.arrivals.isEmpty && self.scheduleUpdateStyle == .large) {
                self.scheduleUpdateStyle = .floating
            }
        }
    }
    @Published var realtimeStopTimes: [String: StopTimeUpdate] = [:]
    /// nil until BART has been asked once
    @Published var realtimeSource: RealtimeSource? = nil
    
    @Published var fromStationChooser = false
    @Published var toStationChooser = false
    @Published var timeChooser = false
    @Published var settingsModal = false
    @Published var arrivalToDisplay: Arrival? = nil {
        didSet {
            switch self.arrivalToDisplay?.type {
            case .train:
                Usage.count(.train)
            case .tripPlan:
                Usage.count(.trip)
            case nil:
                return
            }
        }
    }
    
    @Published var trainTimeDisplayMode: TimeDisplayType = .timeTill
    @Published var tripDepartTimeDisplayMode: TimeDisplayType = .etd
    @Published var tripArriveTimeDisplayMode: TimeDisplayType = .etd
    
    @Published var cycling = false
    
    @Published var timeConfig = TripTime(type: .now)
    @Published var scheduleUpdate: ScheduleUpdate = .loading
    @Published var scheduleSummary: ScheduleSummary? = nil
    /// Large only while there are no trains to show. Chosen when an update starts, and gets small once there are trains.
    @Published var scheduleUpdateStyle: ScheduleUpdateBanner.Style = .large
    
    @Published var fromStation: Stop? = nil
    /// What the list of from stations starts out searching for
    var fromStationSearch = ""
    @Published var toStation: Stop? = nil
    
    @Published var stations: [Stop] = []
    @Published var toStationSuggestions: [Stop] = []
    @Published var fromStationSuggestions: [Stop] = []
    
    /// nil shows trains in both directions
    @Published var directionFilter: TrainDirection? = nil
    /// Whether the direction should still be suggested for this station. Choosing one yourself ends that.
    private var suggestDirectionNext = true
    private let session = UUID()
    
    /// nil until BART's alerts have loaded once
    @Published var alerts: [BARTAlert]? = nil
    @Published var alertsFailed = false
    /// Whether there is an alert that hasn't been on the alerts screen yet
    @Published var hasUnseenAlerts = false
    private let seenAlerts = SeenAlerts()
    
    @Published var location: CLLocation? = nil
    @Published var closestStation: Stop? = nil
    @Published var locationAccess: LocationAccess
    /// Whether the last try at finding the location didn't work
    @Published private var locationFailed = false
    /// How the app is set up, to count.
    var usageSettings: [String] {
        let defaults = UserDefaults.standard
        let isOn = {(key: String) in defaults.object(forKey: key) as? Bool ?? true }
        let location: String
        switch self.locationAccess {
        case .notAsked:
            location = "unasked"
        case .denied:
            location = "off"
        case .allowed:
            location = "on"
        }
        let application = UIApplication.shared
        let switches = [
            ("travel.time", isOn("displayNavigationTime")),
            ("trip.location", isOn(TripLocator.key)),
            ("siri", isOn(SiriSharing.key)),
            ("live.activities", LiveUpdates.shared.isAvailable),
            ("dark", UITraitCollection.current.userInterfaceStyle == .dark),
            ("large.text", application.preferredContentSizeCategory.isAccessibilityCategory),
            ("voiceover", UIAccessibility.isVoiceOverRunning)
        ]
        return ["location.\(location)"] + switches.map({ "\($0.0).\($0.1 ? "on" : "off")" })
    }
    /// Whether the from station follows the closest one. Choosing a different station yourself ends that.
    private var followClosestStation = true
    private let locationService = LocationService()
    private let network = NWPathMonitor()
    private var isConnected: Bool? = nil
    
    var lastServerFetch: Date = Date(timeIntervalSince1970: 0)
    
    private var timer: Timer? = nil
    /// Until the first trains are on screen. Nil when that waits for someone to do something first.
    private var launch: Date? = .now
    /// The trip that nothing was found for last, to count that only once.
    private var impossibleTrip: String? = nil
    
    private func handleRTUpdates(_ latest: RealtimeState) {
        withAnimation {
            self.realtimeStopTimes = latest.stopTimes
            self.sortArrivals()
        }
    }
    /// The one the app's screens use, for when Siri opens something in the app.
    static let shared = AppState()
    init() {
        self.locationAccess = self.locationService.access
        // Straight away, rather than when the first screen appears
        Task {
            await self.setup()
        }
    }
    /// Shows trains as soon as possible, then adds to them: the closest station's trains come first, then BART's
    /// predictions, then the rest of the schedule.
    private func setup() async {
        ArrivalDataManager.shared.rtUpdateHandler = {[weak self] latest in
            self?.handleRTUpdates(latest)
        }
        self.locationService.onAccessChange = {[weak self] access in
            guard self?.locationAccess != access else {
                return
            }
            withAnimation {
                self?.locationAccess = access
                self?.locationFailed = false
            }
        }
        self.locationService.onFailure = {[weak self] in
            withAnimation {
                self?.locationFailed = true
            }
        }
        self.locationService.onUpdate = {location in
            self.locationFailed = false
            self.setLocation(location)
            Task {
                await self.goToClosestStation()
                await self.updateStationSuggestions()
            }
        }
        ArrivalDataManager.shared.rtSourceHandler = {[weak self] source in
            guard self?.realtimeSource != source else {
                return
            }
            if case .unavailable = source {
                Usage.fail(.realtime, "unavailable")
            }
            withAnimation {
                self?.realtimeSource = source
            }
        }
        self.network.pathUpdateHandler = {[weak self] path in
            Task { @MainActor in
                await self?.connectionChanged(path.status == .satisfied)
            }
        }
        self.network.start(queue: .main)
        // None of these need the schedule to get started
        Task {
            await LiveServer.updateCorrection()
        }
        Task {
            await ArrivalDataManager.shared.useSavedRealtime()
        }
        Task {
            await ArrivalDataManager.shared.updateRealtime()
        }
        Task {
            await self.refreshAlerts()
        }
        self.refreshLocation()
        let location = self.locationService.lastKnown
        if (await ArrivalDataManager.shared.loadBoard(for: { StationOrder.start($0, near: location) }) != nil) {
            self.useStations(near: location)
            // Both station lists can be used before the rest of the schedule is ready
            Task {
                await self.updateStationSuggestions()
            }
            await self.cycleFetchTrains()
        }
        await ArrivalDataManager.shared.loadData()
        self.useStations(near: self.location ?? location)
        self.scheduleSummary = await ArrivalDataManager.shared.scheduleSummary()
        self.startTimer()
        self.scheduleUpdate = .idle
        self.shareStations()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.cycle()
            }
            group.addTask {
                await self.updateStationSuggestions()
            }
        }
        await self.updateSchedule()
        await WidgetPublisher.publish()
    }
    /// Catches up as soon as there is a connection again, and says so as soon as there isn't.
    private func connectionChanged(_ isConnected: Bool) async {
        let wasConnected = self.isConnected
        self.isConnected = isConnected
        // The first time only says how things are, and that is being found out already
        guard let wasConnected = wasConnected, wasConnected != isConnected else {
            return
        }
        if (isConnected) {
            await self.refresh()
        } else {
            await ArrivalDataManager.shared.updateRealtime()
        }
    }
    private func useStations(near location: CLLocation?) {
        self.stations = ArrivalDataManager.shared.stations.all
        if (self.fromStationSuggestions.isEmpty) {
            self.fromStationSuggestions = self.stations
        }
        if let location = location {
            self.setLocation(location)
        }
        if (self.fromStation == nil) {
            // Stays empty without a location. A station that isn't close by would only be misleading.
            self.fromStation = self.closestStation
        }
    }
    /// Picks up BART's new schedule if there is one.
    func updateSchedule(force: Bool = false) async {
        guard !self.scheduleUpdate.isWorking else {
            return
        }
        // Large when there are no trains to cover up, because they need the schedule first
        let isFirstDownload = self.scheduleSummary?.status.current.name == nil
        self.scheduleUpdateStyle = self.arrivals.isEmpty && (isFirstDownload || !self.isLoadingArrivals) ? .large : .floating
        // Stages arrive through a stream so they are shown in order
        let (stages, continuation) = AsyncStream.makeStream(of: GTFSUpdateStage.self, bufferingPolicy: .unbounded)
        let display = Task {
            for await stage in stages {
                withAnimation {
                    self.scheduleUpdate = .working(stage)
                }
            }
        }
        let result: Result<Bool, Error>
        do {
            result = .success(try await ArrivalDataManager.shared.checkForUpdates(force: force, onStage: { continuation.yield($0) }))
        } catch {
            print("error updating schedule", error)
            Usage.fail(.schedule, error)
            result = .failure(error)
        }
        continuation.finish()
        await display.value
        self.scheduleSummary = await ArrivalDataManager.shared.scheduleSummary()
        
        switch result {
        case .failure:
            withAnimation {
                self.scheduleUpdate = .failed
            }
            return
        case .success(false):
            // Most calls have nothing to do, and shouldn't hide an earlier failure
            if (self.scheduleUpdate.isWorking) {
                withAnimation {
                    self.scheduleUpdate = .idle
                }
            }
            return
        case .success(true):
            withAnimation {
                self.scheduleUpdate = .updated
            }
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if (self.scheduleUpdate == .updated) {
                    withAnimation {
                        self.scheduleUpdate = .idle
                    }
                }
            }
        }
        await self.useNewSchedule()
        await self.cycle()
    }
    /// The schedule can also be replaced while the app isn't on screen.
    private func useScheduleFromBackground() async {
        guard !self.scheduleUpdate.isWorking, let old = self.scheduleSummary, let new = await ArrivalDataManager.shared.scheduleSummary() else {
            return
        }
        self.scheduleSummary = new
        let before = old.status.current, now = new.status.current
        // Not all of it, because its size also changes when nothing else does
        if (before.name != now.name || before.downloaded != now.downloaded || before.firstDay != now.firstDay) {
            await self.useNewSchedule()
        }
    }
    /// Doesn't get its trains yet.
    private func useNewSchedule() async {
        let stations = ArrivalDataManager.shared.stations
        self.stations = stations.all
        if let location = self.location {
            self.setLocation(location)
        }
        // The closest station if there wasn't one yet, or if it is gone
        self.fromStation = self.fromStation.flatMap { stations.byStopID($0.stopId) } ?? self.closestStation
        self.toStation = self.toStation.flatMap { stations.byStopID($0.stopId) }
        if (self.toStation == nil) {
            self.timeConfig = TripTime(type: .now)
        }
        await self.updateStationSuggestions()
        self.shareStations()
        // Old enough to be replaced, but recent enough to stay on screen until then
        self.lastServerFetch = .now - 150
    }
    func refreshAlerts() async {
        do {
            let alerts = try await ArrivalDataManager.shared.rt.getAlerts()
            self.seenAlerts.forgetAll(except: alerts)
            self.hasUnseenAlerts = self.seenAlerts.hasUnseen(in: alerts)
            self.alerts = alerts
            self.alertsFailed = false
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            print("error getting alerts", error)
            if (!self.alertsFailed) {
                Usage.fail(.alerts, error)
            }
            if (self.alerts == nil) {
                self.alerts = await ArrivalDataManager.shared.rt.savedAlerts()
                self.hasUnseenAlerts = self.seenAlerts.hasUnseen(in: self.alerts ?? [])
            }
            self.alertsFailed = true
        }
    }
    /// Call when the alerts are on screen.
    func markAlertsSeen() {
        self.seenAlerts.markSeen(self.alerts ?? [])
        self.hasUnseenAlerts = false
    }
    func startTimer() {
        // Only ever one, or the old one could never be stopped
        self.timer?.invalidate()
        self.timer = .scheduledTimer(withTimeInterval: 30, repeats: true, block: {[weak self] timer in
            Task {
                await self?.refresh()
            }
        })
    }
    func stopTimer() {
        self.timer?.invalidate()
        self.timer = nil
    }
    /// Gets the latest of everything.
    func refresh() async {
        // The schedule has to be loaded first
        guard self.scheduleUpdate != .loading else {
            return
        }
        async let alerts: () = self.refreshAlerts()
        async let correction: () = LiveServer.updateCorrection()
        await self.useScheduleFromBackground()
        await self.cycle()
        await alerts
        await correction
        await self.updateSchedule()
    }
    @MainActor
    public func cycle() async {
        self.cycling = true
        
        await withTaskGroup(of: Void.self) { group in
            if (self.lastServerFetch.timeIntervalSinceNow < -(60 * 5)) {
                self.arrivals = []
                self.lastServerFetch = .distantPast
            }
            if (self.fromStation != nil && self.toStation == nil) {
                group.addTask {
                    await self.cycleFetchTrains()
                }
               
            } else if (self.fromStation != nil && self.toStation != nil) {
                group.addTask {
                    await self.cycleFetchPlans()
                }
                
            }
            print("arrivals", self.arrivals.count)
            group.addTask {
                await ArrivalDataManager.shared.updateRealtime()
            }
            
        }
        self.cycling = false
        await self.updateArrivals()
        await self.updateStationActivity()
       
    }
    /// Looks again with the latest delays, so late trains stay and changes that no longer work go.
    func updateArrivals() async {
        guard let fromStation = self.fromStation, !self.arrivals.isEmpty else {
            return
        }
        let toStation = self.toStation
        let timeConfig = self.timeConfig
        let latest: [Arrival]
        if let toStation = toStation {
            latest = await ArrivalDataManager.shared.tripPlans(from: fromStation, to: toStation, time: timeConfig)
        } else {
            latest = await ArrivalDataManager.shared.trains(from: fromStation, at: .now)
        }
        guard timeConfig == self.timeConfig && fromStation == self.fromStation && toStation == self.toStation && !self.arrivals.isEmpty else {
            return
        }
        withAnimation {
            self.arrivals = latest
            self.sortArrivals()
        }
    }
    func cycleFetchPlans() async {
        if (self.lastServerFetch.timeIntervalSinceNow < -120 || self.arrivals.count == 0) {
         
            guard let fromStation = fromStation else {
                return
            }
            guard let toStation = toStation else {
                return
            }
             
            print("fetching fresh arrivals")
            let timeConfig = self.timeConfig
            let res = await ArrivalDataManager.shared.tripPlans(from: fromStation, to: toStation, time: timeConfig)
            guard timeConfig == self.timeConfig && fromStation == self.fromStation && toStation == self.toStation else {
                // Something else was chosen while this was being worked out
                return
            }
            let trip = "\(fromStation.stopId)-\(toStation.stopId)"
            if (res.isEmpty && self.impossibleTrip != trip) {
                Usage.fail(.noWay)
            }
            self.impossibleTrip = res.isEmpty ? trip : nil
            withAnimation {
                self.arrivals = res
            }
            self.sortArrivals()
            self.lastServerFetch = .now
           
        } else {
            print("using cached arrivals")
            self.sortArrivals()
        }
        
    }
    func cycleFetchTrains() async {
        if (self.lastServerFetch.timeIntervalSinceNow < -120 || self.arrivals.count == 0) {
         
            guard let fromStation = fromStation else {
                return
            }
            
             
            print("fetching fresh arrivals")
            let res = await ArrivalDataManager.shared.trains(from: fromStation, at: .now)
            guard fromStation == self.fromStation && self.toStation == nil else {
                return
            }
            withAnimation {
                self.arrivals = res
            }
            self.sortArrivals()
            self.lastServerFetch = .now
            await self.suggestDirection()
           
        } else {
            print("using cached arrivals")
            self.sortArrivals()
        }
    }
    
    /// Whether the arrivals for what is chosen are still being worked out, rather than there not being any.
    var isLoadingArrivals: Bool {
        return self.arrivals.isEmpty && (self.scheduleUpdate == .loading || self.lastServerFetch < Date(timeIntervalSince1970: 1))
    }
    /// Whether there are no trains because the schedule on this device is over. Not while a new one is on its way, since
    /// that has a banner.
    var needsNewSchedule: Bool {
        return self.arrivals.isEmpty && self.scheduleUpdate != .loading && !ScheduleUpdateBanner.isShown(self.scheduleUpdate) && self.scheduleSummary?.status.current.hasEnded() == true
    }
    /// The arrivals to show, in the chosen direction. Trips to a destination are never filtered.
    var visibleArrivals: [Arrival] {
        guard self.toStation == nil, let direction = self.directionFilter else {
            return self.arrivals
        }
        return self.arrivals.filter({arrival in
            guard case .train(let train) = arrival.type else {
                return true
            }
            return train.trainDirection == direction
        })
    }
    func chooseDirection(_ direction: TrainDirection?) {
        Usage.count(.direction)
        self.suggestDirectionNext = false
        self.directionFilter = direction
        self.turnStationActivity()
        guard let direction = direction, let station = self.fromStation else {
            return
        }
        Task {
            await SuggestionService.shared.logDirection(from: station.stopId, direction: direction, session: self.session)
        }
    }
    /// Picks the direction someone usually wants at this station, or the only one that has trains.
    private func suggestDirection() async {
        guard self.suggestDirectionNext, let station = self.fromStation, !self.arrivals.isEmpty else {
            return
        }
        // Someone already chose one for the Lock Screen, so show the same here
        if let shown = LiveUpdates.shared.station, shown.station == station.stopId {
            self.suggestDirectionNext = false
            withAnimation {
                self.directionFilter = shown.direction?.train
            }
            return
        }
        let directions = Set(self.arrivals.compactMap({arrival -> TrainDirection? in
            guard case .train(let train) = arrival.type else {
                return nil
            }
            return train.trainDirection
        }))
        var suggestion = directions.count == 1 ? directions.first : nil
        if (directions.count > 1) {
            suggestion = await SuggestionService.shared.likelyDirection(from: station.stopId)
        }
        guard self.suggestDirectionNext && station == self.fromStation else {
            // Something was chosen while this was being worked out
            return
        }
        self.suggestDirectionNext = false
        withAnimation {
            self.directionFilter = suggestion
        }
    }
    private func logDestination() async {
        guard let from = self.fromStation, let to = self.toStation else {
            return
        }
        Usage.searched(from: from.stopId, to: to.stopId, leaving: self.timeConfig.type == .now ? .now : self.timeConfig.time)
        await SuggestionService.shared.logDestination(from: from.stopId, to: to.stopId)
    }
    /// Whether someone has to allow the location or choose a station before there are trains to show.
    var needsFromStation: Bool {
        return self.fromStation == nil && (self.locationAccess != .allowed || self.locationFailed)
    }
    func refreshLocation() {
        self.locationService.refresh()
    }
    /// Called when someone wants to use their location. Asks for permission if that hasn't been done yet.
    func useLocation() {
        self.launch = nil
        if (self.locationAccess == .notAsked) {
            self.locationService.askPermission()
        } else {
            withAnimation {
                self.locationFailed = false
            }
            self.locationService.refresh()
        }
    }
    private func setLocation(_ location: CLLocation) {
        self.location = location
        let closest = StationOrder.origins(self.stations, near: location).first
        if (self.closestStation != closest) {
            self.closestStation = closest
            WatchLink.shared.update()
        }
    }
    /// Moves the from station along with the location, but never changes a trip that is being planned.
    private func goToClosestStation() async {
        guard self.followClosestStation, self.toStation == nil, let station = self.closestStation, station != self.fromStation else {
            return
        }
        await self.showFromStation(station)
    }
    
    /// The realtime update for a stop, if there is one. BART only sends these for trains running today, and uses
    /// the same trip ids every day, so trips planned for another day don't have one.
    func realtime(_ stopTimeId: String?, on serviceDay: Date = .now) -> StopTimeUpdate? {
        guard let stopTimeId = stopTimeId, serviceDay.isInCurrentServiceDay else {
            return nil
        }
        return self.realtimeStopTimes[stopTimeId]
    }
    /// When a train or trip leaves, including any delay.
    func departure(of arrival: Arrival) -> Date {
        switch arrival.type {
        case .train(let train):
            // Overnight, the next trains are tomorrow's
            return Date(bartTime: train.stopTime.departureTime, on: train.stopTime.serviceDay ?? .now) + self.departureDelay(of: arrival)
        case .tripPlan(let plan):
            guard let first = plan.connections.first else {
                return .now
            }
            return first.startTime + self.departureDelay(of: arrival)
        }
    }
    /// How late a train or trip leaves.
    func departureDelay(of arrival: Arrival) -> TimeInterval {
        switch arrival.type {
        case .train(let train):
            return self.realtime(train.stopTime.id, on: train.stopTime.serviceDay ?? .now)?.departure ?? train.stopTime.departureDelay ?? 0
        case .tripPlan(let plan):
            guard let first = plan.connections.first else {
                return 0
            }
            return self.realtime(first.startStopTimeId, on: first.serviceDay)?.departure ?? first.startDelay
        }
    }
    /// Puts arrivals in order and drops the ones that have left.
    func sortArrivals() {
        self.arrivals = arrivals.map({ ($0, self.departure(of: $0)) }).filter({ $0.1 > .now - 30 }).sorted(by: { $0.1 < $1.1 }).map({ $0.0 })
    }
    private func shareStations() {
        WatchLink.shared.update()
        let stations = self.stations
        Task(priority: .utility) {
            await SiriSharing.shareStations(stations)
        }
    }
    /// Shows a station's trains, whatever was on screen before.
    func open(_ station: Stop) async {
        self.closeSheets()
        self.toStation = nil
        self.timeConfig = TripTime(type: .now)
        self.followClosestStation = station == self.closestStation
        await self.showFromStation(station)
    }
    /// Shows ways to get from one station to another, whatever was on screen before.
    func plan(from: String, to: String) async {
        self.closeSheets()
        guard let from = ArrivalDataManager.shared.stations.byStopID(from), let to = ArrivalDataManager.shared.stations.byStopID(to), from != to else {
            return
        }
        self.followClosestStation = false
        self.arrivals = []
        self.lastServerFetch = .distantPast
        self.timeConfig = TripTime(type: .now)
        self.fromStation = from
        self.toStation = to
        await self.cycle()
        await self.updateStationSuggestions()
    }
    /// Opens what someone tapped in a Live Activity or a widget, or a link to a trip.
    func open(_ link: URL) async {
        if let id = SharedTrip.id(in: link, site: TripSharing.site) {
            if (TripSharing.shared.link?.lastPathComponent == id) {
                // Their own
                await self.open(LiveLink.trip)
            } else {
                SharedTripSheet.show(id, appState: self)
            }
            return
        }
        LiveLink.tapped(link).forEach({ Usage.count($0) })
        switch link.host {
        case "trip":
            self.closeSheets()
            withAnimation {
                ActiveTrip.shared.isShowing = ActiveTrip.shared.plan != nil
            }
        case "station":
            withAnimation {
                ActiveTrip.shared.isShowing = false
            }
            // The app may only just be opening
            for _ in 0..<50 where self.stations.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if let station = ArrivalDataManager.shared.stations.byStopID(link.lastPathComponent) {
                await self.open(station)
                let to = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "to" })?.value
                if let to = to, let destination = ArrivalDataManager.shared.stations.byStopID(to) {
                    await self.setToStation(destination)
                }
            }
        default:
            return
        }
    }
    /// Whether there are trains to put on the Lock Screen. Live Activities don't last long enough for trips much later.
    var canStartStationActivity: Bool {
        guard self.toStation != nil else {
            return !self.arrivals.isEmpty
        }
        return self.arrivals.contains(where: {arrival in
            guard case .tripPlan(let trip) = arrival.type, let first = trip.connections.first else {
                return false
            }
            return first.expectedStartTime.timeIntervalSinceNow < 2 * 60 * 60
        })
    }
    /// Puts the next trains here on the Lock Screen: the ones that trips to the destination start with, or else the ones in
    /// the chosen direction.
    func startStationActivity() async {
        guard let station = self.fromStation else {
            return
        }
        await self.startStationActivity(at: station, to: self.toStation, time: self.timeConfig)
    }
    private func startStationActivity(at station: Stop, to: Stop?, time: TripTime) async {
        let manager = ArrivalDataManager.shared
        guard let to = to else {
            let direction = self.directionFilter
            await LiveUpdates.shared.start(StationAttributes(station: station.stopId, name: station.shortName, direction: direction?.live), status: await manager.liveStation(station, direction: direction))
            return
        }
        let trains = await manager.firstTrains(from: station, to: to, time: time)
        await LiveUpdates.shared.start(StationAttributes(station: station.stopId, name: station.shortName, direction: nil, to: to.stopId, toName: to.shortName, trains: trains), status: await manager.liveStation(station, trains: trains))
    }
    private var stationActivityTurn: Task<Void, Never>? = nil
    /// Has this station's Live Activity follow the chosen direction, destination and time. What one is about can't change,
    /// so it starts over.
    private func turnStationActivity() {
        let previous = self.stationActivityTurn
        self.stationActivityTurn = Task {
            // One at a time, so that switching quickly doesn't leave two of them
            await previous?.value
            guard let shown = LiveUpdates.shared.station, let station = self.fromStation, shown.station == station.stopId else {
                return
            }
            if let to = self.toStation {
                let trains = await ArrivalDataManager.shared.firstTrains(from: station, to: to, time: self.timeConfig)
                guard shown.to != to.stopId || shown.trains != trains else {
                    return
                }
            } else {
                guard shown.to != nil || shown.direction != self.directionFilter?.live else {
                    return
                }
            }
            await self.startStationActivity()
        }
    }
    private func updateStationActivity() async {
        guard let shown = LiveUpdates.shared.station, let station = ArrivalDataManager.shared.stations.byStopID(shown.station) else {
            return
        }
        guard let trains = shown.trains else {
            await LiveUpdates.shared.update(await ArrivalDataManager.shared.liveStation(station, direction: shown.direction?.train))
            return
        }
        await LiveUpdates.shared.update(await ArrivalDataManager.shared.liveStation(station, trains: trains))
    }
    /// Opens the list of stations to leave from, already searching.
    func search(for text: String) {
        self.closeSheets()
        self.fromStationSearch = text
        self.fromStationChooser = true
    }
    private func closeSheets() {
        self.fromStationChooser = false
        self.toStationChooser = false
        self.timeChooser = false
        self.arrivalToDisplay = nil
    }
    /// Called when someone chooses the from station.
    func updateFromStation(_ station: Stop) async {
        Usage.count(.station)
        self.launch = nil
        if (self.toStation == nil) {
            SiriSharing.looked(at: station)
        }
        self.followClosestStation = station == self.closestStation
        await self.showFromStation(station)
    }
    private func showFromStation(_ station: Stop) async {
        self.arrivals = []
        guard self.fromStation != station else {
            self.lastServerFetch = .distantPast
            await self.cycle()
                return
        }
        if (station == self.toStation) {
            self.toStation = nil
            self.timeConfig = TripTime(type: .now)
        }
        self.fromStation = station
        self.directionFilter = nil
        self.suggestDirectionNext = true
        self.lastServerFetch = .distantPast
        await self.cycle()
        await self.logDestination()
        await self.updateStationSuggestions()
    }
    func setToStation(_ station: Stop?) async {
        guard self.fromStation != station else {
            return
        }
        guard self.toStation != station else {
            self.lastServerFetch = .distantPast
            await self.cycle()
                return
        }
        self.arrivals = []
        self.lastServerFetch = .distantPast
        if let from = self.fromStation, let to = station {
            Usage.count(.destination)
            SiriSharing.planned(from: from, to: to)
        }
        self.toStation = station
        if (station == nil) {
            self.timeConfig = TripTime(type: .now)
        }
        self.turnStationActivity()
        await self.cycle()
        await self.logDestination()
        await self.updateStationSuggestions()
    }
    func setTripTime(_ time: TripTime) async {
        Usage.count(.time)
        self.timeConfig = time
        self.turnStationActivity()
        self.arrivals = []
        self.lastServerFetch = .distantPast
        await self.cycle()
    }
    func updateStationSuggestions() async {
        let from = self.fromStation
        let likely = await SuggestionService.shared.likelyDestinations(from: from?.stopId ?? "")
        guard from == self.fromStation else {
            return
        }
        var destinations = StationOrder.destinations(self.stations, from: from, likely: likely, near: self.location)
        // Keep the current choice easy to find
        if let current = destinations.firstIndex(where: { $0 == self.toStation }) {
            destinations.insert(destinations.remove(at: current), at: 0)
        }
        self.toStationSuggestions = destinations
        self.fromStationSuggestions = StationOrder.origins(self.stations, near: self.location)
    }
}

/// What to show about the schedule stored on this device.
enum ScheduleUpdate: Equatable {
    case idle
    case loading
    case working(GTFSUpdateStage)
    case updated
    case failed
    
    var isWorking: Bool {
        switch self {
        case .loading, .working:
            return true
        default:
            return false
        }
    }
}
