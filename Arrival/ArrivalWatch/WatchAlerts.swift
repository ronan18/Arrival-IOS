//
//  WatchAlerts.swift
//  ArrivalWatch
//

import ArrivalLive
import UserNotifications
import WatchKit

/// Taps someone on the wrist during a trip.
///
/// While the app is on screen it does so itself. Otherwise the phone's notifications come to the watch, and only if the phone isn't
/// there the watch sets its own.
@MainActor
final class WatchAlerts: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    /// Whether the app is on screen and says things itself.
    var isActive = false
    
    func start() {
        self.center.delegate = self
    }
    func askPermission() {
        Task {
            _ = try? await self.center.requestAuthorization(options: [.alert, .sound])
        }
    }
    func tap(_ kind: WKHapticType = .notification) {
        WKInterfaceDevice.current().play(kind)
    }
    /// The same names as on the phone, see `TripBuzz`.
    private static func ids(_ leg: Int) -> (next: String, arriving: String) {
        return ("trip-next-stop-\(leg)", "trip-arriving-\(leg)")
    }
    func cancel() {
        self.center.removePendingNotificationRequests(withIdentifiers: (0..<8).flatMap({ [Self.ids($0).next, Self.ids($0).arriving] }))
    }
    /// Sets notifications for every stop to get off at, going by what is known now.
    func schedule(_ trip: WatchTrip, at now: Int) {
        self.cancel()
        let status = trip.status(at: now)
        guard status.phase != .arrived else {
            return
        }
        for index in trip.plan.legs.indices.dropFirst(status.leg).prefix(8) {
            let visits = trip.plan.visits(leg: index, train: trip.trains.indices.contains(index) ? trip.trains[index] : nil, at: now)
            let connection = trip.plan.connection(after: index, trains: trip.trains, at: now)
            // It is next once the train leaves the stop before it
            self.set(Self.ids(index).next, trip.plan.nextStopNotice(leg: index, connection: connection, isRough: true), due: visits[visits.count - 2].departs + 15, now: now)
            self.set(Self.ids(index).arriving, trip.plan.arrivingNotice(leg: index, connection: connection, isRough: true), due: LiveTripPlan.arriving(visits), now: now)
        }
    }
    private func set(_ id: String, _ notice: LiveNotice, due: Int, now: Int) {
        guard due > now + 1 else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(due - now), repeats: false)))
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // What is on screen says the same. With the wrist down the app is still there, but can't do anything
        return await self.isActive && notification.request.identifier.hasPrefix("trip") ? [] : [.banner, .sound]
    }
}
