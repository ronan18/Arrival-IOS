//
//  ContentView.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.scenePhase) var scene: ScenePhase
    @ObservedObject var trip = ActiveTrip.shared
    @ObservedObject var unfolding = TripUnfolding.shared
    var body: some View {
        ZStack {
            HomeScreen().environmentObject(appState).accessibilityHidden(self.trip.isShowing)
            if let plan = self.trip.plan, let status = self.trip.status, !self.unfolding.isRunning {
                TripSurface(plan: plan, status: status, collapsed: self.trip.isShowing ? 0 : 1).environmentObject(appState).transition(.move(edge: .bottom)).zIndex(1)
            }
        }.overlay(alignment: .top) {
            TripMessage()
        }.onOpenURL(perform: {link in
            Task {
                await self.appState.open(link)
            }
        }).onChange(of: scene, perform: {scene in
            if (scene == .active) {
                self.appState.startTimer()
                self.trip.open()
                Usage.open(settings: self.appState.usageSettings)
                Task {
                    await self.appState.refresh()
                }
            } else {
                self.appState.stopTimer()
                self.trip.close()
            }
            if (scene == .background) {
                Usage.close()
            }
        })
        
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
