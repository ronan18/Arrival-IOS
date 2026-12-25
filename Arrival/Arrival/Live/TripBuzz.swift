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
/// With the app open it shows a notification too, see `options`. Otherwise the server has the Live Activity alert them, or the app does if that
/// didn't get through, because BART's tunnels often have no signal. And in case the app isn't running either, there is
/// always a notification set on the phone itself for when their stop should be next. When the train is almost there is said the
/// same way, but only set on the phone if the server doesn't know about the trip.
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
    private static func arrivingID(_ leg: Int) -> String {
        return "trip-arriving-\(leg)"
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
    /// Says something while the app is open. Without notifications the phone only vibrates, and the trip's screen says the rest.
    static func notifyInApp(_ notice: LiveNotice) {
        guard self.isAllowed else {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            return
        }
        self.notify(notice)
    }
    /// How to show a notification that comes in while the app is on screen.
    /// - Parameter isPush: whether it is from the server.
    static func options(isPush: Bool) -> UNNotificationPresentationOptions {
        guard ActiveTrip.shared.isOpen else {
            // Something is over the app, such as Control Center. `hasNotification` has to find it then
            return [.banner, .list, .sound]
        }
        // The app says the same things itself while it's open, and once is enough
        return isPush ? [] : [.banner, .sound]
    }
    /// Whether the server's notification got here.
    static func hasNotification(like notice: LiveNotice, since date: Date) async -> Bool {
        return await self.center.deliveredNotifications().contains(where: { $0.request.identifier == self.id(notice) && $0.date >= date && (!notice.isNextStop || $0.request.content.title == notice.title || [$0.request.content.title, notice.title].contains(LiveNotice.comingUp)) })
    }
    /// The server gives its notifications the same names.
    private static func id(_ notice: LiveNotice) -> String {
        return notice.isDelay ? "trip-delay" : "trip"
    }
    static func notify(_ notice: LiveNotice) {
        self.add(UNNotificationRequest(identifier: self.id(notice), content: self.content(notice), trigger: nil))
    }
    /// Sets notifications for every train's stop to get off at, going by what is known now: when it is next, and when the train is
    /// almost there. Replaces the ones before.
    /// - Parameters:
    ///   - isFollowing: whether the app is there to say it. These then stay ahead of it, and only come if it stops.
    ///   - isServed: whether the server says when the train is almost there. It knows if the train got late after the app was
    ///     closed, and "arriving" is no use when it's wrong.
    static func schedule(_ plan: LiveTripPlan, trains: [LiveTrain?], status: LiveTripStatus, isFollowing: Bool, isServed: Bool) {
        let now = Int(Date.now.timeIntervalSince1970)
        for index in 0..<8 {
            guard plan.legs.indices.contains(index), index >= status.leg else {
                self.set(self.id(index), nil, due: nil, now: now)
                self.set(self.arrivingID(index), nil, due: nil, now: now)
                continue
            }
            let isRiding = index == status.leg && status.phase == .riding
            let visits = plan.visits(leg: index, train: trains.indices.contains(index) ? trains[index] : nil, at: now)
            let connection = plan.connection(after: index, trains: trains, at: now)
            // It is next once the train leaves the stop before it
            let leaves = visits[visits.count - 2].departs, arriving = LiveTripPlan.arriving(visits)
            // These are by what is known now, so they're only an estimate by the time they come. Once the stop is next, that has been said already
            self.set(self.id(index), plan.nextStopNotice(leg: index, connection: connection, isRough: true), due: isRiding && status.stopsLeft <= 1 ? nil : isFollowing ? max(leaves + 40, now + 40) : leaves + 15, now: now)
            self.set(self.arrivingID(index), plan.arrivingNotice(leg: index, connection: connection, isRough: true), due: (isRiding && status.isArriving == true) || (isServed && !isFollowing) ? nil : isFollowing ? max(arriving + 20, now + 40) : arriving, now: now)
        }
    }
    /// - Parameter due: nil to not have this one.
    private static func set(_ id: String, _ notice: LiveNotice?, due: Int?, now: Int) {
        guard let notice = notice, let due = due, due > now + 1 else {
            if (self.scheduled.removeValue(forKey: id) != nil) {
                self.remove([id])
            }
            return
        }
        // Not every few seconds for nothing
        if let known = self.scheduled[id], abs(known.due - due) < 10, known.title == notice.title {
            return
        }
        self.scheduled[id] = (due, notice.title)
        self.add(UNNotificationRequest(identifier: id, content: self.content(notice), trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(due - now), repeats: false)))
    }
    private static var scheduled: [String: (due: Int, title: String)] = [:]
    static func cancel() {
        self.scheduled = [:]
        self.remove((0..<8).flatMap({ [self.id($0), self.arrivingID($0)] }))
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
