//
//  AppState.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import ArrivalCore
import ArrivalGTFS
import SwiftUI
import CoreLocation
import Network
@MainActor
public class AppState: ObservableObject {
    @Published var arrivals: [Arrival] = []
    @Published var realtimeStopTimes: [String: StopTimeUpdate] = [:]
    /// nil until BART has been asked once
    @Published var realtimeSource: RealtimeSource? = nil
    
    @Published var fromStationChooser = false
    @Published var toStationChooser = false
    @Published var timeChooser = false
    @Published var settingsModal = false
    @Published var arrivalToDisplay: Arrival? = nil
    
    @Published var trainTimeDisplayMode: TimeDisplayType = .timeTill
    @Published var tripDepartTimeDisplayMode: TimeDisplayType = .etd
    @Published var tripArriveTimeDisplayMode: TimeDisplayType = .etd
    
    @Published var cycling = false
    
    @Published var timeConfig = TripTime(type: .now)
    @Published var scheduleUpdate: ScheduleUpdate = .loading
    @Published var scheduleSummary: ScheduleSummary? = nil
    /// Chosen when an update starts, so it doesn't change partway.
    @Published var scheduleUpdateStyle: ScheduleUpdateBanner.Style = .large
    
    @Published var fromStation: Stop? = nil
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
    /// Whether the from station follows the closest one. Choosing a different station yourself ends that.
    private var followClosestStation = true
    private let locationService = LocationService()
    private let network = NWPathMonitor()
    private var isConnected: Bool? = nil
    
    var lastServerFetch: Date = Date(timeIntervalSince1970: 0)
    
    private var timer: Timer? = nil
    
    private func handleRTUpdates(_ latest: RealtimeState) {
        withAnimation {
            self.realtimeStopTimes = latest.stopTimes
            self.sortArrivals()
        }
    }
    init() {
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
        self.locationService.onUpdate = {location in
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
            await ArrivalDataManager.shared.useSavedRealtime()
        }
        Task {
            await ArrivalDataManager.shared.updateRealtime()
        }
        Task {
            await self.refreshAlerts()
        }
        self.refreshLocation(askPermission: true)
        let location = self.locationService.lastKnown
        if (await ArrivalDataManager.shared.loadBoard(for: { StationOrder.start($0, near: location) }) != nil) {
            self.useStations(near: location)
            await self.cycleFetchTrains()
        }
        await ArrivalDataManager.shared.loadData()
        self.useStations(near: self.location ?? location)
        self.scheduleSummary = await ArrivalDataManager.shared.scheduleSummary()
        self.startTimer()
        self.scheduleUpdate = .idle
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.cycle()
            }
            group.addTask {
                await self.updateStationSuggestions()
            }
        }
        await self.updateSchedule()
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
        self.fromStationSuggestions = self.stations
        if let location = location {
            self.setLocation(location)
        }
        if (self.fromStation == nil) {
            self.fromStation = StationOrder.start(self.stations, near: location)
        }
    }
    /// Picks up BART's new schedule if there is one.
    func updateSchedule(force: Bool = false) async {
        guard !self.scheduleUpdate.isWorking else {
            return
        }
        // Large the first time, before a schedule has been downloaded, or when there are no trains to cover up
        let isFirstDownload = self.scheduleSummary?.status.current.name == nil
        self.scheduleUpdateStyle = isFirstDownload || (self.arrivals.isEmpty && !self.isLoadingArrivals) ? .large : .floating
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
        
        let stations = ArrivalDataManager.shared.stations
        self.stations = stations.all
        self.closestStation = self.closestStation.flatMap { stations.byStopID($0.stopId) }
        self.fromStation = self.fromStation.flatMap { stations.byStopID($0.stopId) } ?? self.stations.first
        self.toStation = self.toStation.flatMap { stations.byStopID($0.stopId) }
        if (self.toStation == nil) {
            self.timeConfig = TripTime(type: .now)
        }
        await self.updateStationSuggestions()
        // Old enough to be replaced, but recent enough to stay on screen until then
        self.lastServerFetch = .now - 150
        await self.cycle()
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
        await self.cycle()
        await alerts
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
       
    }
    /// Looks again with the latest delays, so late trains stay and changes that no longer work go.
    private func updateArrivals() async {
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
        self.suggestDirectionNext = false
        self.directionFilter = direction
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
        await SuggestionService.shared.logDestination(from: from.stopId, to: to.stopId)
    }
    func refreshLocation(askPermission: Bool) {
        self.locationService.refresh(askPermission: askPermission)
    }
    private func setLocation(_ location: CLLocation) {
        self.location = location
        self.closestStation = StationOrder.origins(self.stations, near: location).first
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
            let day = train.stopTime.serviceDay ?? .now
            return Date(bartTime: train.stopTime.departureTime, on: day) + (self.realtime(train.stopTime.id, on: day)?.departure ?? train.stopTime.departureDelay ?? 0)
        case .tripPlan(let plan):
            guard let first = plan.connections.first else {
                return .now
            }
            return first.startTime + (self.realtime(first.startStopTimeId, on: first.serviceDay)?.departure ?? first.startDelay)
        }
    }
    /// Puts arrivals in order and drops the ones that have left.
    func sortArrivals() {
        self.arrivals = arrivals.map({ ($0, self.departure(of: $0)) }).filter({ $0.1 > .now - 30 }).sorted(by: { $0.1 < $1.1 }).map({ $0.0 })
    }
    /// Called when someone chooses the from station.
    func updateFromStation(_ station: Stop) async {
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
        self.toStation = station
        if (station == nil) {
            self.timeConfig = TripTime(type: .now)
        }
        await self.cycle()
        await self.logDestination()
        await self.updateStationSuggestions()
    }
    func setTripTime(_ time: TripTime) async {
        self.timeConfig = time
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
