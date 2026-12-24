//
//  TripBuzz.swift
//  Arrival
//

import ArrivalLive
import AudioToolbox
import Foundation
import UIKit
@preconcurrency import UserNotifications

/// Gets someone's attention during a trip, for when a Live Activity can't.
///
/// With the app open the phone vibrates. Otherwise the server has the Live Activity alert them, or the app does if that
/// didn't get through, because BART's tunnels often have no signal. And in case the app isn't running either, there is
/// always a notification set on the phone itself for when their stop should be next.
@MainActor
enum TripBuzz {
    private static let center = UNUserNotificationCenter.current()
    /// Setting and removing notifications can wait for iOS to answer, which must never hold up the app. One at a time, so that
    /// they still happen in order.
    private static let queue = DispatchQueue(label: "TripBuzz", qos: .userInitiated)
    private static func add(_ request: UNNotificationRequest) {
        self.queue.async {
            UNUserNotificationCenter.current().add(request)
        }
    }
    private static func remove(_ ids: [String]) {
        self.queue.async {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
    private static func id(_ leg: Int) -> String {
        return "trip-next-stop-\(leg)"
    }
    
    static func askPermission() async {
        _ = try? await self.center.requestAuthorization(options: [.alert, .sound])
        await self.checkPermission()
    }
    /// Whether notifications can be shown.
    private(set) static var isAllowed = false
    static func checkPermission() async {
        self.isAllowed = await self.center.notificationSettings().authorizationStatus == .authorized
        if (self.isAllowed) {
            // iOS gives the same token most times, and tells the app's delegate
            UIApplication.shared.registerForRemoteNotifications()
        }
        LiveUpdates.shared.setDelayAlerts(TripDelays.alerts)
    }
    static func vibrate() {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }
    /// Whether the server's notification got here.
    static func hasNotification(like notice: LiveNotice, since date: Date) async -> Bool {
        return await self.center.deliveredNotifications().contains(where: { $0.request.identifier == self.id(notice) && $0.date >= date })
    }
    /// The server gives its notifications the same names.
    private static func id(_ notice: LiveNotice) -> String {
        return notice.isDelay ? "trip-delay" : "trip"
    }
    static func notify(_ notice: LiveNotice) {
        self.add(UNNotificationRequest(identifier: self.id(notice), content: self.content(notice), trigger: nil))
    }
    /// Sets a notification for every train's stop to get off at, going by what is known now. Replaces the ones before.
    /// - Parameter isFollowing: whether the app is there to say it. These then stay ahead of it, and only come if it stops.
    static func schedule(_ plan: LiveTripPlan, trains: [LiveTrain?], status: LiveTripStatus, isFollowing: Bool) {
        let now = Int(Date.now.timeIntervalSince1970)
        for index in 0..<8 {
            var due: Int? = nil
            // Once the stop is next, that has been said already
            if (plan.legs.indices.contains(index) && index >= status.leg && !(index == status.leg && status.phase == .riding && status.stopsLeft <= 1)) {
                // It is next once the train leaves the stop before it
                let visits = plan.visits(leg: index, train: trains.indices.contains(index) ? trains[index] : nil, at: now)
                let leaves = visits[visits.count - 2].departs
                due = isFollowing ? max(leaves + 40, now + 40) : leaves + 15
            }
            guard let due = due, due > now + 1 else {
                if (self.scheduled.removeValue(forKey: index) != nil) {
                    self.remove([self.id(index)])
                }
                continue
            }
            // Not every few seconds for nothing
            if let known = self.scheduled[index], abs(known.due - due) < 10, known.station == plan.legs[index].to.station {
                continue
            }
            self.scheduled[index] = (due, plan.legs[index].to.station)
            self.add(UNNotificationRequest(identifier: self.id(index), content: self.content(plan.nextStopNotice(leg: index, connection: plan.connection(after: index, trains: trains, at: now))), trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(due - now), repeats: false)))
        }
    }
    private static var scheduled: [Int: (due: Int, station: String)] = [:]
    static func cancel() {
        self.scheduled = [:]
        self.remove((0..<8).map(self.id))
    }
    private static func content(_ notice: LiveNotice) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        return content
    }
}

/// When to say that a train on the trip is late. The server watches for it while the app isn't open.
@MainActor
enum TripDelays {
    /// How many minutes late, or 0 for never.
    static let key = "delayAlertMinutes"
    static var minutes: Int {
        return UserDefaults.standard.object(forKey: self.key) as? Int ?? LiveDelayAlerts.standard
    }
    /// Where Apple delivers notifications to this phone. Kept, because it takes a moment to get after the app opens.
    private static let tokenKey = "notificationToken"
    static func setToken(_ token: Data) {
        UserDefaults.standard.set(token.map({ String(format: "%02x", $0) }).joined(), forKey: self.tokenKey)
        LiveUpdates.shared.setDelayAlerts(self.alerts)
    }
    /// What the server should do. Without notifications the Live Activity says it instead.
    static var alerts: LiveDelayAlerts {
        return LiveDelayAlerts(minutes: self.minutes, token: TripBuzz.isAllowed ? UserDefaults.standard.string(forKey: self.tokenKey) : nil)
    }
    /// Call when the setting changes.
    static func settingChanged() {
        LiveUpdates.shared.setDelayAlerts(self.alerts)
    }
}
