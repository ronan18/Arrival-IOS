//
//  ArrivalApp.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI

@main
struct ArrivalApp: App {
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
