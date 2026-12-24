//
//  ArrivalApp.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI

/// Only iOS itself can say where notifications for this phone go.
final class ArrivalAppDelegate: NSObject, UIApplicationDelegate {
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
        // iOS can start the app only for this
        TripAnswerHandler.handle = { await ActiveTrip.shared.answer(isOnTrain: $0) }
    }
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(appState)
        }
    }
}
