//
//  WatchModel.swift
//  ArrivalWatch
//

import ArrivalLive
import Foundation
import SwiftUI

/// What the watch shows. The phone knows best. Without it the server does, and without that it goes on by what it knew last.
@MainActor
final class WatchModel: ObservableObject {
    static let shared = WatchModel()
    
    private struct Saved: Codable {
        var state: WatchState?
        var trip: WatchTrip?
        var tripUpdated: Double
        var boards: [String: LiveStationBoard]
        var ended: Int?
    }
    
    /// What the phone said last.
    @Published private(set) var state: WatchState? = nil
    /// The trip to follow. Newer than in `state` if something happened without the phone.
    @Published private(set) var trip: WatchTrip? = nil
    @Published private(set) var tripUpdated: Double = 0
    @Published private(set) var notice: WatchNotice? = nil
    /// Whether the phone is finding another train.
    @Published private(set) var isAnswering = false
    /// Whether the last answer needed the phone, but it wasn't there.
    @Published private(set) var needsPhone = false
    @Published private(set) var boards: [String: LiveStationBoard] = [:]
    /// The station someone picked. Nil for the closest one.
    @Published private(set) var chosen: String? = nil
    @Published private var closest: String? = nil
    var isStationShown = true {
        didSet {
            if (self.isStationShown && !oldValue && self.isActive) {
                self.refresh()
            }
        }
    }
    
    private let phone = PhoneLink()
    private let location = WatchLocation()
    private let alerts = WatchAlerts()
    private var isActive = false
    private var closed: Date? = nil
    private var ticking: Task<Void, Never>? = nil
    /// The trip that was ended here. The phone may not have heard yet.
    private var ended: Int? = nil
    private var lastStatus: LiveTripStatus? = nil
    /// When the last one from the phone was. It is sent again with everything else, also after someone has dismissed it.
    private var lastNotice: Double = 0
    private static let noticeLasts: Double = 3 * 60
    /// What has been said about getting off, by train.
    private var announced: Set<String> = []
    private var lastTripRefresh = Date.distantPast
    private var lastBoardRefresh = Date.distantPast
    /// The stations that are being asked about right now.
    private var asking: Set<String> = []
    private var place: LivePlace? = nil
    
    private static var now: Double {
        return Date.now.timeIntervalSince1970
    }
    
    // MARK: Opening
    
    func start() {
        if let saved = Self.file.flatMap({ try? Data(contentsOf: $0) }).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) {
            self.state = saved.state
            self.tripUpdated = saved.tripUpdated
            self.boards = saved.boards
            self.ended = saved.ended
            // Not one from yesterday
            self.trip = saved.trip.flatMap({ Double($0.status(at: Int(Self.now)).finishes) > Self.now - 10 * 60 ? $0 : nil })
        }
        self.alerts.start()
        self.phone.onReply = {[weak self] in self?.receive($0) }
        self.phone.onReach = {[weak self] in
            if (self?.isActive == true) {
                self?.refresh()
            }
        }
        self.phone.start()
        self.location.onPlace = {[weak self] in self?.setPlace($0) }
    }
    func open() {
        guard !self.isActive else {
            return
        }
        self.isActive = true
        self.alerts.isActive = true
        self.alerts.cancel()
        // By then they are likely somewhere else
        if let closed = self.closed, closed.timeIntervalSinceNow < -30 * 60 {
            self.chosen = nil
        }
        self.settle()
        self.location.refresh()
        self.refresh()
        Task {
            await WatchServer.prepare()
        }
        self.ticking = Task {
            while !Task.isCancelled {
                self.tick()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    func close() {
        guard self.isActive else {
            return
        }
        self.isActive = false
        self.alerts.isActive = false
        self.closed = .now
        self.ticking?.cancel()
        self.ticking = nil
        self.save()
        // Otherwise the phone's notifications come to the watch, and there would be two of each
        if let trip = self.trip, !self.phone.isReachable {
            self.alerts.schedule(trip, at: Int(Self.now))
        }
    }
    /// Someone looking at the trip doesn't need to be told what is already on screen.
    private func settle() {
        self.lastStatus = self.trip?.status(at: Int(Self.now))
        if let trip = self.trip, let status = self.lastStatus, status.phase == .riding {
            let train = trip.plan.legs[status.leg].trip
            if (status.stopsLeft <= 1) {
                self.announced.insert(train)
            }
            if (status.isArriving == true) {
                self.announced.insert(train + " arriving")
            }
        }
    }
    
    // MARK: Following along
    
    private func tick() {
        // Without news for a while, nothing is live anymore
        if let trip = self.trip, Self.now - self.tripUpdated > Double(LiveStationBoard.liveLasts), trip.trains.contains(where: { $0?.stops.values.contains(where: \.isLive) == true }) {
            self.trip = trip.updated(with: trip.plan.legs.map({_ in nil }), at: Int(Self.now))
        }
        self.look()
        // By then it is old news
        if let notice = self.notice, Self.now - notice.time > Self.noticeLasts || self.lastStatus?.phase == .arrived {
            self.notice = nil
        }
        // Without a trip the phone says when one starts, so this is only in case that got lost
        if (self.lastTripRefresh.timeIntervalSinceNow < (self.trip == nil ? -60 : -15)) {
            self.refreshTrip()
        }
        if (self.isStationShown && self.lastBoardRefresh.timeIntervalSinceNow < -30) {
            self.location.refresh()
            self.refreshBoard()
        }
    }
    /// Says what changed since the last look.
    private func look() {
        guard let trip = self.trip else {
            self.lastStatus = nil
            return
        }
        let status = trip.status(at: Int(Self.now))
        defer {
            self.lastStatus = status
        }
        guard self.isActive, let old = self.lastStatus, trip.plan.legs.indices.contains(old.leg), let notice = trip.plan.notice(from: old, to: status) else {
            return
        }
        let train = trip.plan.legs[status.leg].trip
        if (notice.isNextStop) {
            if (notice.isArriving) {
                // Too late to still say that it's next
                self.announced.insert(train)
            }
            if (self.announced.insert(notice.isArriving ? train + " arriving" : train).inserted) {
                self.alerts.tap()
            }
        } else if (!self.phone.isReachable) {
            // The phone says the rest, and often knows what to do about it
            self.notice = WatchNotice(title: notice.title, body: notice.body, time: Self.now)
            self.alerts.tap()
        }
    }
    private func receive(_ reply: WatchReply) {
        if let board = reply.board {
            self.keep(board)
        }
        guard let state = reply.state, state.isNewer(than: self.state) else {
            return
        }
        let before = self.trip
        self.state = state
        self.updateClosest()
        withAnimation {
            self.trip = state.trip?.id == self.ended ? nil : state.trip
        }
        self.tripUpdated = state.made
        if (self.trip == nil || self.trip?.id != before?.id) {
            // It was about the trip before
            self.notice = nil
        }
        if let notice = state.notice, self.trip != nil, notice.time > self.lastNotice, Self.now - notice.time < Self.noticeLasts {
            self.lastNotice = notice.time
            self.notice = notice
            if (self.isActive && Self.now - notice.time < 60) {
                self.alerts.tap()
            }
        }
        if (self.trip?.id != before?.id) {
            self.announced = []
            self.needsPhone = false
            self.settle()
            if (self.trip != nil) {
                self.alerts.askPermission()
                if (self.isActive) {
                    self.alerts.tap(.start)
                }
            }
        } else {
            self.look()
        }
        self.save()
        if (self.isActive && self.station != nil && self.board == nil) {
            self.refreshBoard()
        }
    }
    func refresh() {
        self.refreshTrip()
        if (self.isStationShown) {
            self.refreshBoard()
        }
    }
    private func refreshTrip() {
        self.lastTripRefresh = .now
        Task {
            // Also without a trip, because one can have been started
            guard await !self.phone.ask(.state, atMost: 5), let trip = self.trip, trip.status(at: Int(Self.now)).phase != .arrived else {
                return
            }
            guard let trains = try? await WatchServer.trains(of: trip.plan, channel: self.state?.channel), let current = self.trip, current.id == trip.id, current.plan.legs.map(\.trip) == trip.plan.legs.map(\.trip) else {
                return
            }
            self.trip = current.updated(with: trains, at: Int(Self.now))
            // The server doesn't know about some trains yet
            if (trains.contains(where: { $0 != nil })) {
                self.tripUpdated = Self.now
            }
            self.look()
        }
    }
    
    // MARK: Buttons
    
    func answer(isOnTrain: Bool) {
        guard let trip = self.trip, !self.isAnswering else {
            return
        }
        let status = trip.status(at: Int(Self.now))
        guard status.phase != .arrived else {
            return
        }
        let request = WatchRequest.answer(WatchAnswer(trip: trip.id, leg: status.leg, train: trip.plan.legs[status.leg].trip, isOnTrain: isOnTrain, time: Self.now))
        self.needsPhone = false
        if (isOnTrain) {
            self.trip?.plan = trip.plan.boarding(status.leg)
            self.alerts.tap(.success)
            self.look()
            Task {
                if (await !self.phone.ask(request, atMost: 8)) {
                    self.phone.queue(request)
                }
            }
            return
        }
        self.isAnswering = true
        Task {
            // Only the phone can find another train. That takes it a moment
            let isDone = await self.phone.ask(request, atMost: 20)
            self.isAnswering = false
            self.needsPhone = !isDone
            self.alerts.tap(isDone ? .success : .failure)
        }
    }
    func end() {
        guard let trip = self.trip else {
            return
        }
        self.ended = trip.id
        self.alerts.cancel()
        withAnimation {
            self.trip = nil
            self.notice = nil
        }
        self.save()
        Task {
            if (await !self.phone.ask(.end(trip: trip.id), atMost: 8)) {
                self.phone.queue(.end(trip: trip.id))
            }
        }
    }
    func dismissNotice() {
        withAnimation {
            self.notice = nil
        }
    }
    
    // MARK: Stations
    
    var stations: [WatchStation] {
        return self.state?.stations ?? []
    }
    var station: WatchStation? {
        let id = self.chosen ?? self.closest ?? self.state?.station
        return self.stations.first(where: { $0.id == id })
    }
    var board: LiveStationBoard? {
        return self.station.flatMap({ self.boards[$0.id] })
    }
    /// Closest first, if it's known where that is.
    var stationsToChoose: [WatchStation] {
        guard let place = self.place else {
            return self.stations.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        return self.stations.sorted(by: { $0.place.distance(to: place) < $1.place.distance(to: place) })
    }
    var isLocationDenied: Bool {
        return self.location.isDenied
    }
    func choose(_ station: WatchStation?) {
        self.chosen = station?.id
        self.refreshBoard()
    }
    private func setPlace(_ place: LivePlace) {
        self.place = place
        self.updateClosest()
    }
    private func updateClosest() {
        guard let place = self.place else {
            return
        }
        let closest = self.stations.min(by: { $0.place.distance(to: place) < $1.place.distance(to: place) })?.id
        guard closest != self.closest else {
            return
        }
        self.closest = closest
        if (self.isActive && self.isStationShown && self.chosen == nil) {
            self.refreshBoard()
        }
    }
    private func refreshBoard() {
        guard let station = self.station else {
            return
        }
        self.lastBoardRefresh = .now
        // A few things ask for it when the app opens
        guard self.asking.insert(station.id).inserted else {
            return
        }
        Task {
            defer {
                self.asking.remove(station.id)
            }
            guard await !self.phone.ask(.board(station: station.id), atMost: 4), let board = try? await WatchServer.board(of: station.id, channel: self.state?.channel) else {
                return
            }
            self.keep(board)
        }
    }
    private func keep(_ board: LiveStationBoard) {
        let known = self.boards[board.station]
        guard board.made >= known?.made ?? 0 else {
            return
        }
        var board = board
        // The server can't know that
        board.likely = board.likely ?? known?.likely
        withAnimation {
            self.boards[board.station] = board
        }
    }
    
    // MARK: Saving
    
    private static var file: URL? {
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "watch.json")
    }
    private func save() {
        // Trains from hours ago are no use
        self.boards = self.boards.filter({ Self.now - Double($0.value.made) < 3 * 60 * 60 })
        guard let file = Self.file, let data = try? JSONEncoder().encode(Saved(state: self.state, trip: self.trip, tripUpdated: self.tripUpdated, boards: self.boards, ended: self.ended)) else {
            return
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            print("error saving", error)
        }
    }
}
