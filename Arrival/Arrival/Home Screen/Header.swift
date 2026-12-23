//
//  Header.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import Foundation
import SwiftUI
public struct ArrivalHeader: View {
    @EnvironmentObject var appState: AppState
    @State var presentAlerts = false
    /// Also behind the top of the trip screen.
    static let background = LinearGradient(gradient: Gradient(colors: [Color("ArrivalBlue"), Color("ArrivalBlue"), Color("arrivalBlueBGDark")]), startPoint: .topLeading, endPoint: .bottomTrailing)

    public var body: some View {
        HStack {
            Text("Arrival")
                .font(.largeTitle)
                .fontWeight(.bold)
            if(self.appState.cycling || self.appState.scheduleUpdate == .loading) {
                ProgressView().progressViewStyle(.circular).tint(.white).padding(.leading,5).frame(width: 20, height: 20).scaleEffect(x: 0.7, y: 0.7, anchor: .center)
            }
            Spacer()
            if (!self.appState.needsFromStation) {
                StationLiveButton().environmentObject(self.appState)
            }
            Button(action: {
                Usage.count(.alerts)
                self.presentAlerts = true
            }) {
                
                IconBadge("exclamationmark.triangle", badge: self.appState.alerts?.count ?? 0, isNew: self.appState.hasUnseenAlerts).foregroundColor(.white)
            }.accessibilityLabel("Alerts").accessibilityValue(String(self.appState.alerts?.count ?? 0) + (self.appState.hasUnseenAlerts ? ", new" : "")).sheet(isPresented: $presentAlerts) {
                BARTAlertsScreen().environmentObject(self.appState)
            }
            Button(action: {
                Usage.count(.settings)
                self.appState.settingsModal = true
            }) {
                Image(systemName: "gear")
            }.accessibilityLabel("Settings").sheet(isPresented: self.$appState.settingsModal) {
                SettingsScreen().environmentObject(self.appState)
            }
        }.foregroundColor(.white).padding().background(Self.background)
    }
}

struct ArrivalHeader_Previews: PreviewProvider {
    static var previews: some View {
        VStack {
            ArrivalHeader()
            Spacer()
        }
    }
}
