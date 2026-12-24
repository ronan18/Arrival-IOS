//
//  Reminders.swift
//  ArrivalMac
//

import ArrivalCore
import Foundation
import Observation
@preconcurrency import UserNotifications

/// Says when to leave for a train.
struct Reminder: Codable, Equatable, Identifiable {
    /// The train's stop to get on at.
    let stopTimeId: String
    let station: String
    let stationName: String
    let destination: String
    /// When it leaves by the schedule.
    let scheduled: Date
    var delay: TimeInterval
    /// How long before that to leave.
    var lead: TimeInterval
    var id: String {
        return "leave-\(self.stopTimeId)-\(Int(self.scheduled.timeIntervalSince1970))"
    }
    var departs: Date {
        return self.scheduled + self.delay
    }
    var fires: Date {
        return self.departs - self.lead
    }
}

@MainActor
@Observable
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Reminders()
    
    static let bufferKey = "reminderBuffer"
    static let fixedKey = "reminderFixed"
    /// Extra minutes on top of getting to the station.
    static var buffer: Int {
        return UserDefaults.standard.object(forKey: Self.bufferKey) as? Int ?? 5
    }
    /// How many minutes ahead when there's no telling how long it takes to get there.
    static var fixed: Int {
        return UserDefaults.standard.object(forKey: Self.fixedKey) as? Int ?? 15
    }
    nonisolated static func lead(travel: TimeInterval?, buffer: Int, fixed: Int) -> TimeInterval {
        return travel.map({ $0 + TimeInterval(buffer * 60) }) ?? TimeInterval(fixed * 60)
    }
    
    enum Failure: LocalizedError {
        case notAllowed
        case tooLate
        var errorDescription: String? {
            switch self {
            case .notAllowed:
                return "Notifications are off for Arrival"
            case .tooLate:
                return "It's already time to leave for this train"
            }
        }
        var recoverySuggestion: String? {
            switch self {
            case .notAllowed:
                return "Turn them on in System Settings, under Notifications."
            case .tooLate:
                return "Choose a later one to be reminded."
            }
        }
    }
    
    private static let key = "reminders"
    private(set) var all: [Reminder] {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(self.all), forKey: Self.key)
        }
    }
    var isWaiting: Bool {
        return !self.all.isEmpty
    }
    
    private override init() {
        self.all = UserDefaults.standard.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode([Reminder].self, from: $0) }) ?? []
        super.init()
    }
    func start() {
        UNUserNotificationCenter.current().delegate = self
        self.removeOld()
    }
    func reminder(for arrival: Arrival) -> Reminder? {
        return arrival.firstStop.flatMap({stop in self.all.first(where: { $0.stopTimeId == stop.id && $0.scheduled == stop.scheduled }) })
    }
    
    func add(_ arrival: Arrival) async throws {
        guard let stop = arrival.firstStop else {
            return
        }
        let service = TransitService.shared
        var travel: TimeInterval? = nil
        if let station = service.station(stop.station), let location = service.location, !service.nearby.isEmpty {
            travel = await TravelTimeService.shared.time(to: station, from: location)?.duration
        }
        let reminder = Reminder(stopTimeId: stop.id, station: stop.station, stationName: service.name(stop.station), destination: stop.destination ?? service.name(stop.to), scheduled: stop.scheduled, delay: arrival.departureDelay(with: service.realtime), lead: Self.lead(travel: travel, buffer: Self.buffer, fixed: Self.fixed))
        guard reminder.fires > .now else {
            throw Failure.tooLate
        }
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else {
            throw Failure.notAllowed
        }
        self.all.removeAll(where: { $0.id == reminder.id })
        self.all.append(reminder)
        self.schedule(reminder)
    }
    func remove(_ reminder: Reminder) {
        self.all.removeAll(where: { $0.id == reminder.id })
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminder.id])
    }
    /// Moves them along with the trains. Call when there are new predictions.
    func update() {
        let realtime = TransitService.shared.realtime
        for (index, reminder) in self.all.enumerated() where reminder.scheduled.isInCurrentServiceDay {
            guard let delay = realtime[reminder.stopTimeId]?.departure, abs(delay - reminder.delay) >= 60, reminder.fires > .now else {
                continue
            }
            self.all[index].delay = delay
            self.schedule(self.all[index])
        }
        self.forgetOld()
    }
    /// After this Mac was asleep, a reminder for a train that has left is only confusing.
    func removeOld() {
        let old = self.all.filter({ $0.departs < .now }).map(\.id)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: old)
        center.removeDeliveredNotifications(withIdentifiers: old)
        self.forgetOld()
    }
    private func forgetOld() {
        if (self.all.contains(where: { $0.departs < .now })) {
            self.all.removeAll(where: { $0.departs < .now })
        }
    }
    private func schedule(_ reminder: Reminder) {
        let content = UNMutableNotificationContent()
        content.title = "Time to leave for \(reminder.stationName)"
        content.body = "The \(reminder.destination) train departs at \(reminder.departs.formatted(.bay))."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        // The same name replaces the one before
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, reminder.fires.timeIntervalSinceNow), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
    }
    /// Without this they don't show while Arrival is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        return [.banner, .list, .sound]
    }
}

extension Arrival {
    /// Where and when to get on.
    var firstStop: (id: String, station: String, to: String?, destination: String?, scheduled: Date)? {
        switch self.type {
        case .train(let train):
            return (train.stopTime.id, train.stopTime.stopId, nil, train.direction, self.scheduledDeparture)
        case .tripPlan(let trip):
            return trip.connections.first.map({ ($0.startStopTimeId, $0.startStation, trip.connections.last?.endStation, nil, $0.startTime) })
        }
    }
}
