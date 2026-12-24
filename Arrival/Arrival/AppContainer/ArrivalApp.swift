//
//  ArrivalApp.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI
import UserNotifications

/// Only iOS itself can say where notifications for this phone go.
final class ArrivalAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ScheduleRefresher.register()
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    /// Without this iOS doesn't show notifications while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let isPush = notification.request.trigger is UNPushNotificationTrigger
        return await TripBuzz.options(isPush: isPush)
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        TripDelays.setToken(deviceToken)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // The Live Activity says when a train is late then
        print("error registering for notifications", error)
    }
}

@main
struct ArrivalApp: App {
    @UIApplicationDelegateAdaptor(ArrivalAppDelegate.self) private var delegate
    @StateObject private var appState = AppState.shared
    init() {
        CrashReports.shared.start()
        WatchLink.shared.start()
        // iOS can start the app only for this
        TripAnswerHandler.handle = { await ActiveTrip.shared.answer(isOnTrain: $0) }
    }
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(appState)
        }.backgroundTask(.appRefresh(WidgetPublisher.refreshTask)) {
            await WidgetPublisher.refresh()
        }
    }
}
