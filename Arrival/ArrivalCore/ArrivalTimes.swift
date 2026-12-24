//
//  ArrivalTimes.swift
//  ArrivalCore
//

import ArrivalGTFS
import Foundation

public extension Arrival {
    /// What BART says about where it leaves, if anything.
    /// - Parameter realtime: BART's predictions, by `StopTime.id`.
    func update(in realtime: [String: StopTimeUpdate]) -> StopTimeUpdate? {
        switch self.type {
        case .train(let train):
            return Self.update(train.stopTime.id, on: train.stopTime.serviceDay ?? .now, in: realtime)
        case .tripPlan(let plan):
            return plan.connections.first.flatMap({ Self.update($0.startStopTimeId, on: $0.serviceDay, in: realtime) })
        }
    }
    /// BART only predicts trains running today, and uses the same trip ids every day, so trips planned for another day don't
    /// have an update.
    static func update(_ stopTimeId: String?, on serviceDay: Date, in realtime: [String: StopTimeUpdate]) -> StopTimeUpdate? {
        guard let stopTimeId = stopTimeId, serviceDay.isInCurrentServiceDay else {
            return nil
        }
        return realtime[stopTimeId]
    }
    /// When it leaves by the schedule.
    var scheduledDeparture: Date {
        switch self.type {
        case .train(let train):
            // Overnight, the next trains are tomorrow's
            return Date(bartTime: train.stopTime.departureTime, on: train.stopTime.serviceDay ?? .now)
        case .tripPlan(let plan):
            return plan.connections.first?.startTime ?? .now
        }
    }
    /// How late it leaves.
    func departureDelay(with realtime: [String: StopTimeUpdate]) -> TimeInterval {
        switch self.type {
        case .train(let train):
            return self.update(in: realtime)?.departure ?? train.stopTime.departureDelay ?? 0
        case .tripPlan(let plan):
            return self.update(in: realtime)?.departure ?? plan.connections.first?.startDelay ?? 0
        }
    }
    /// When it leaves, including any delay.
    func departure(with realtime: [String: StopTimeUpdate]) -> Date {
        return self.scheduledDeparture + self.departureDelay(with: realtime)
    }
    /// When a trip gets there, including any delay. Nil for a train.
    func arrival(with realtime: [String: StopTimeUpdate]) -> Date? {
        guard case .tripPlan(let plan) = self.type, let last = plan.connections.last else {
            return nil
        }
        return last.endTime + (Self.update(last.endStopTimeId, on: last.serviceDay, in: realtime)?.arrival ?? last.endDelay)
    }
}

public extension ArrivalDataManager {
    private func route(of arrival: Arrival) -> String? {
        switch arrival.type {
        case .train(let train):
            return train.route.routeId
        case .tripPlan(let plan):
            return plan.connections.first?.routeId
        }
    }
    /// BART's color for the train, or for the first one of a trip.
    func lineColor(of arrival: Arrival) -> String? {
        return self.route(of: arrival).flatMap(self.routeColor(id:))
    }
    /// What people call its line, such as "yellow".
    func lineName(ofRoute id: String) -> String? {
        return self.routeNamed(id).flatMap(BARTLine.init)?.rawValue
    }
    func lineName(of arrival: Arrival) -> String? {
        return self.route(of: arrival).flatMap(self.lineName(ofRoute:))
    }
}
