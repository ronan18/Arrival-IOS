//
//  BoardModel.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import Foundation
import Observation

/// What a window shows, to open it the same way again.
struct BoardState: Codable, Hashable {
    /// So that two windows can show the same thing.
    var id = UUID()
    var from: String? = nil
    var to: String? = nil
}

/// Where a window's trains and trips come from. Tests have their own.
@MainActor
protocol TrainSource {
    func trains(from station: Stop) async -> [Arrival]
    func trips(from: Stop, to: Stop, time: TripTime) async -> [Arrival]
}
struct BARTSource: TrainSource {
    func trains(from station: Stop) async -> [Arrival] {
        return await ArrivalDataManager.shared.trains(from: station, at: .now)
    }
    func trips(from: Stop, to: Stop, time: TripTime) async -> [Arrival] {
        return await ArrivalDataManager.shared.tripPlans(from: from, to: to, time: time)
    }
}

/// One window: a station's trains, or the ways to get from there to another one.
@MainActor
@Observable
final class BoardModel {
    private(set) var state: BoardState
    private(set) var time = TripTime(type: .now)
    /// Nil until they have been worked out.
    private(set) var arrivals: [Arrival]? = nil
    var selection: String? = nil
    
    var isChoosingFrom = false
    var isChoosingTo = false
    var isChoosingTime = false
    var isSearching = false
    /// What is typed in the sidebar.
    var search = ""
    var showsInspector = false
    
    @ObservationIgnored private let source: TrainSource
    @ObservationIgnored private let service: TransitService
    
    init(_ state: BoardState, source: TrainSource? = nil, service: TransitService = .shared) {
        self.state = state
        self.source = source ?? BARTSource()
        self.service = service
        if (state.from == nil) {
            self.state.from = TransitService.lastStation
        }
    }
    
    var from: Stop? {
        return self.service.station(self.state.from)
    }
    var to: Stop? {
        return self.service.station(self.state.to)
    }
    var favorite: Favorite? {
        return self.state.from.map({ Favorite(from: $0, to: self.state.to) })
    }
    /// The trains or trips to show, soonest first, without ones that have left.
    var shown: [Arrival] {
        let realtime = self.service.realtime, now = self.service.now
        return (self.arrivals ?? []).map({ ($0, $0.departure(with: realtime)) }).filter({ $0.1 > now - 30 }).sorted(by: { $0.1 < $1.1 }).map({ $0.0 })
    }
    /// Trains side by side by direction, like the two sides of a platform. Trips are all in one column.
    struct Column: Identifiable {
        /// Nil for trips, and for trains BART gives no direction for.
        let direction: TrainDirection?
        let arrivals: [Arrival]
        var id: String {
            return self.direction?.rawValue ?? "all"
        }
        var title: String? {
            switch self.direction {
            case .north:
                return "Northbound"
            case .south:
                return "Southbound"
            case nil:
                return nil
            }
        }
    }
    /// Only ones with something in them, so that the last stop of a line has one column.
    var columns: [Column] {
        let shown = self.shown
        guard self.state.to == nil else {
            return shown.isEmpty ? [] : [Column(direction: nil, arrivals: shown)]
        }
        return [TrainDirection.north, .south, nil].map({direction in
            Column(direction: direction, arrivals: shown.filter({arrival in
                guard case .train(let train) = arrival.type else {
                    return direction == nil
                }
                return train.trainDirection == direction
            }))
        }).filter({ !$0.arrivals.isEmpty })
    }
    var selected: Arrival? {
        return self.selection.flatMap({id in self.shown.first(where: { $0.id == id }) })
    }
    
    // MARK: Choosing
    
    /// - Parameter isRemembered: whether someone chose this, so that new windows start with it and it counts as a usual trip.
    func show(from: String?, to: String? = nil, isRemembered: Bool = true) {
        guard from != self.state.from || to != self.state.to else {
            return
        }
        self.state.from = from
        // A trip needs two stations
        self.state.to = to == from ? nil : to
        if (self.state.to == nil) {
            self.time = TripTime(type: .now)
        }
        if let from = from, isRemembered {
            TransitService.lastStation = from
            if let start = self.from {
                self.state.to == nil ? SiriSharing.looked(at: start) : self.to.map({ SiriSharing.planned(from: start, to: $0) })
            }
        }
        self.startOver()
        if let from = self.state.from, let to = self.state.to, isRemembered {
            Task {
                await SuggestionService.shared.logDestination(from: from, to: to)
            }
        }
    }
    /// Goes back to what a window showed before.
    func restore(_ state: BoardState) {
        guard state != self.state, state.from != nil else {
            return
        }
        self.state = state
        self.startOver()
    }
    func setTo(_ station: String?) {
        self.show(from: self.state.from, to: station)
    }
    func setFrom(_ station: String) {
        self.show(from: station, to: self.state.to)
    }
    var canSwap: Bool {
        return self.state.from != nil && self.state.to != nil
    }
    func swap() {
        guard let to = self.state.to else {
            return
        }
        self.show(from: to, to: self.state.from)
    }
    func setTime(_ time: TripTime) {
        guard self.state.to != nil, self.time != time else {
            return
        }
        self.time = time
        self.startOver()
    }
    private func startOver() {
        self.arrivals = nil
        self.selection = nil
        Task {
            await self.load()
        }
    }
    
    // MARK: Loading
    
    /// Works them out again. What is on screen stays until then.
    func load() async {
        guard let from = self.from else {
            return
        }
        let to = self.to, time = self.time
        // The stations can load before the one to go to is known
        guard self.state.to == nil || to != nil else {
            return
        }
        let arrivals: [Arrival]
        if let to = to {
            arrivals = await self.source.trips(from: from, to: to, time: time)
        } else {
            arrivals = await self.source.trains(from: from)
        }
        guard self.state.from == from.stopId, self.state.to == to?.stopId, self.time == time else {
            // Something else was chosen while this was being worked out
            return
        }
        self.arrivals = arrivals
        // The windows for these go on with the latest too
        for arrival in arrivals where self.service.details[arrival.id] != nil {
            self.service.details[arrival.id] = arrival
        }
    }
    func predictionsChanged() {
        guard self.arrivals != nil else {
            return
        }
        Task {
            await self.load()
        }
    }
}
