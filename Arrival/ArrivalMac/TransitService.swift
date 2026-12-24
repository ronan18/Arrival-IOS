//
//  TransitService.swift
//  ArrivalMac
//

import AppKit
import ArrivalCore
import ArrivalGTFS
import CoreLocation
import Network
import Observation

/// What every window shares: the schedule, BART's predictions and alerts, and where this Mac is.
///
/// Each window has a `BoardModel` for what it shows.
@MainActor
@Observable
final class TransitService {
    static let shared = TransitService()
    
    enum Schedule: Equatable {
        case loading
        case idle
        case working(GTFSUpdateStage)
        case failed
    }
    
    private(set) var stations: [Stop] = []
    var stationsByName: [Stop] {
        return self.stations.sorted(by: { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending })
    }
    private(set) var realtime: [String: StopTimeUpdate] = [:]
    /// Nil until BART has been asked once.
    private(set) var source: RealtimeSource? = nil
    /// Nil until they have loaded once.
    private(set) var alerts: [BARTAlert]? = nil
    private(set) var alertsFailed = false
    private(set) var hasUnseenAlerts = false
    private(set) var schedule = Schedule.loading
    private(set) var summary: ScheduleSummary? = nil
    private(set) var isRefreshing = false
    /// Moves along by itself while there is something on screen, so that everything counting down does too.
    private(set) var now = Date.now
    
    private(set) var location: CLLocation? = nil
    private(set) var access: LocationAccess
    
    /// The trains and trips that are open in windows of their own.
    @ObservationIgnored var details: [String: Arrival] = [:]
    
    @ObservationIgnored let boards = NSHashTable<BoardModel>.weakObjects()
    @ObservationIgnored private let locationService = LocationService()
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private let seenAlerts = SeenAlerts()
    @ObservationIgnored private var isConnected: Bool? = nil
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    
    /// The station that was looked at last, for new windows and to load its trains first.
    static let lastStationKey = "lastStation"
    static var lastStation: String? {
        get { UserDefaults.standard.string(forKey: Self.lastStationKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastStationKey) }
    }
    
    /// The app uses `shared`. Tests make their own, which never start.
    init(stations: [Stop] = []) {
        self.stations = stations
        self.access = self.locationService.access
    }
    
    // MARK: Starting
    
    /// Shows what is saved on this Mac as soon as possible, and then gets what is new. Nothing here waits for the network before
    /// there are trains to show.
    func start() {
        guard !self.hasStarted else {
            return
        }
        self.hasStarted = true
        let manager = ArrivalDataManager.shared
        manager.rtUpdateHandler = {[weak self] latest in
            self?.realtime = latest.stopTimes
            self?.boards.allObjects.forEach({ $0.predictionsChanged() })
            Reminders.shared.update()
        }
        manager.rtSourceHandler = {[weak self] source in
            if (self?.source != source) {
                self?.source = source
            }
        }
        self.locationService.onAccessChange = {[weak self] access in
            self?.access = access
        }
        self.locationService.onUpdate = {[weak self] location in
            self?.location = location
            Reminders.shared.update()
        }
        self.network.pathUpdateHandler = {[weak self] path in
            let isConnected = path.status == .satisfied
            Task { @MainActor in
                await self?.connectionChanged(isConnected)
            }
        }
        self.network.start(queue: .main)
        self.followSleep()
        // That's when widgets are next seen
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {_ in
            Task { @MainActor in
                await MacWidgets.publish(force: true)
            }
        }
        self.locationService.refresh()
        self.location = self.locationService.lastKnown
        Task {
            await manager.useSavedRealtime()
        }
        Task {
            await manager.updateRealtime()
        }
        Task {
            await LiveServer.updateCorrection()
        }
        Task {
            await self.refreshAlerts()
        }
        Task {
            await self.load()
        }
        Task {
            await self.keepGoing()
        }
    }
    private func load() async {
        let manager = ArrivalDataManager.shared
        let last = Self.lastStation
        if (await manager.loadBoard(for: {stations in stations.first(where: { $0.stopId == last }) ?? stations.first }) != nil) {
            self.stations = manager.stations.all
            // Without waiting: trips need the whole schedule, which only loads after this
            Task {
                await self.reload()
            }
        }
        await manager.loadData()
        self.stations = manager.stations.all
        self.summary = await manager.scheduleSummary()
        self.schedule = .idle
        self.lastRefresh = .now
        await self.reload()
        await SiriSharing.shareStations(self.stations)
        await MacWidgets.publish()
        await self.updateSchedule()
    }
    
    // MARK: Keeping up to date
    
    func add(_ board: BoardModel) {
        self.boards.add(board)
    }
    private func reload() async {
        for board in self.boards.allObjects {
            await board.load()
        }
    }
    private func keepGoing() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !self.isAsleep, let interval = self.interval else {
                continue
            }
            self.now = .now
            if (self.lastRefresh.timeIntervalSinceNow < -interval) {
                await self.refresh()
            }
        }
    }
    /// How long to wait between asking BART. Nil if nobody can see any of it.
    private var interval: TimeInterval? {
        let isVisible = NSApplication.shared.windows.contains(where: { $0.styleMask.contains(.titled) && $0.isVisible && $0.occlusionState.contains(.visible) })
        if (isVisible) {
            return 30
        }
        return MenuBarSettings.isOn || Reminders.shared.isWaiting ? 120 : nil
    }
    /// Gets the latest of everything.
    func refresh() async {
        guard self.schedule != .loading, !self.isRefreshing else {
            return
        }
        self.isRefreshing = true
        self.lastRefresh = .now
        self.now = .now
        async let alerts: () = self.refreshAlerts()
        async let correction: () = LiveServer.updateCorrection()
        await ArrivalDataManager.shared.updateRealtime()
        await self.reload()
        await alerts
        await correction
        self.isRefreshing = false
        self.locationService.refresh()
        await MacWidgets.publish()
        await self.updateSchedule()
    }
    private func connectionChanged(_ isConnected: Bool) async {
        let before = self.isConnected
        self.isConnected = isConnected
        // The first time only says how things are, and that is being found out already
        guard let before = before, before != isConnected else {
            return
        }
        if (isConnected) {
            await self.refresh()
        } else {
            await ArrivalDataManager.shared.updateRealtime()
        }
    }
    private func followSleep() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {[weak self] _ in
            MainActor.assumeIsolated {
                self?.isAsleep = true
            }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {[weak self] _ in
            MainActor.assumeIsolated {
                self?.isAsleep = false
                self?.now = .now
                Reminders.shared.removeOld()
                Task {
                    await self?.refresh()
                }
            }
        }
    }
    
    // MARK: Schedule
    
    /// Gets BART's new schedule if there is one.
    func updateSchedule(force: Bool = false) async {
        if case .working = self.schedule {
            return
        }
        guard self.schedule != .loading else {
            return
        }
        let before = self.schedule
        let (stages, continuation) = AsyncStream.makeStream(of: GTFSUpdateStage.self, bufferingPolicy: .unbounded)
        let display = Task {
            for await stage in stages {
                self.schedule = .working(stage)
            }
        }
        var isNew = false
        var hasFailed = false
        do {
            isNew = try await ArrivalDataManager.shared.checkForUpdates(force: force, onStage: { continuation.yield($0) })
        } catch {
            print("error updating schedule", error)
            hasFailed = true
        }
        continuation.finish()
        await display.value
        self.summary = await ArrivalDataManager.shared.scheduleSummary()
        if (hasFailed) {
            self.schedule = .failed
        } else if case .working = self.schedule {
            self.schedule = .idle
        } else {
            // Most calls have nothing to do, and shouldn't hide an earlier failure
            self.schedule = before
        }
        if (isNew) {
            self.stations = ArrivalDataManager.shared.stations.all
            await self.reload()
            await SiriSharing.shareStations(self.stations)
        }
    }
    var hasScheduleEnded: Bool {
        return self.summary?.status.current.hasEnded() == true
    }
    
    // MARK: Alerts
    
    func refreshAlerts() async {
        do {
            let alerts = try await ArrivalDataManager.shared.rt.getAlerts()
            self.seenAlerts.forgetAll(except: alerts)
            self.alerts = alerts
            self.alertsFailed = false
        } catch is CancellationError {
            return
        } catch {
            print("error getting alerts", error)
            if (self.alerts == nil) {
                self.alerts = await ArrivalDataManager.shared.rt.savedAlerts()
            }
            self.alertsFailed = true
        }
        self.hasUnseenAlerts = self.seenAlerts.hasUnseen(in: self.alerts ?? [])
    }
    /// Call when they are on screen.
    func markAlertsSeen() {
        self.seenAlerts.markSeen(self.alerts ?? [])
        self.hasUnseenAlerts = false
    }
    
    // MARK: Opening
    
    /// The board of the window someone used last.
    @ObservationIgnored weak var front: BoardModel? = nil
    /// What Siri or a widget wants to show, until a window does.
    struct Request: Equatable {
        var from: String? = nil
        var to: String? = nil
        var search: String? = nil
    }
    private(set) var request: Request? = nil
    
    func open(from: String? = nil, to: String? = nil, search: String? = nil) {
        self.request = Request(from: from, to: to, search: search)
        // Like clicking the icon in the Dock, which makes a window if there isn't one
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
    /// - Parameter board: the board to show it on, unless another window was used last.
    func answerRequest(on board: BoardModel) {
        guard let request = self.request, self.front == nil || self.front === board else {
            return
        }
        self.request = nil
        if let search = request.search {
            board.search = search
            board.isSearching = true
        } else {
            board.show(from: request.from, to: request.to)
        }
    }
    
    // MARK: Stations
    
    func station(_ id: String?) -> Stop? {
        return id.flatMap({id in self.stations.first(where: { $0.stopId == id }) })
    }
    func name(_ id: String?) -> String {
        return self.station(id)?.shortName ?? id ?? ""
    }
    /// The closest stations. Empty without a location, or when this Mac is too far away for any to be close.
    var nearby: [Stop] {
        return Self.nearby(self.stations, to: self.location)
    }
    /// Further than this isn't in the Bay Area.
    nonisolated static let farthest: CLLocationDistance = 60_000
    nonisolated static func nearby(_ stations: [Stop], to location: CLLocation?) -> [Stop] {
        guard let location = location else {
            return []
        }
        let closest = StationOrder.origins(stations, near: location).prefix(3)
        guard let first = closest.first?.location, first.distance(from: location) < Self.farthest else {
            return []
        }
        return Array(closest)
    }
    /// Asks for permission if that hasn't been done yet.
    func useLocation() {
        if (self.access == .notAsked) {
            self.locationService.askPermission()
        } else {
            self.locationService.refresh()
        }
    }
    /// How far to trust the times. Nil when they are live, or while finding out.
    var note: String? {
        switch self.source {
        case nil, .live:
            return nil
        case .offline(let saved):
            return "Offline" + (saved.map({ ", predictions from \($0.formatted(.bay))" }) ?? ", scheduled times")
        case .unavailable(let saved):
            return "Live times unavailable" + (saved.map({ ", predictions from \($0.formatted(.bay))" }) ?? ", scheduled times")
        }
    }
}

extension FormatStyle where Self == Date.FormatStyle {
    /// The time in the Bay Area, such as "8:05 AM".
    static var bay: Date.FormatStyle {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = .bayArea
        return style
    }
}
