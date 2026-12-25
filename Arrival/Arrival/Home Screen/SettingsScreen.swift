//
//  SettingsScreen.swift
//  Arrival
//
//  Created by Ronan Furuta on 9/20/21.
//

import SwiftUI
import ArrivalCore
import ArrivalLive

struct SettingsScreen: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("displayNavigationTime") var displayNavigationTime = true
    @AppStorage(TripLocator.key) var followTripLocation = true
    @AppStorage(TripDelays.key) var delayAlertMinutes = LiveDelayAlerts.standard
    @AppStorage(Usage.key) var shareUsage = true
    @AppStorage(RideSharing.key) var improvePredictions = true
    @ObservedObject private var rideSharing = RideSharing.shared
    @AppStorage(ArrivalDataManager.extraTransferMinutesKey) var extraTransferMinutes = 0
    var version: String {
        let info = Bundle.main.infoDictionary
        return "v\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
    var body: some View {
        NavigationView {
            Form {
                Section {
                    NavigationLink(destination: ScheduleSettings()) {
                        Text("Schedule")
                    }
                    NavigationLink(destination: MachineLearningSettings()) {
                        Text("Machine Learning")
                    }
                }
                Section(header: Text("Station Search"), footer: Text("Disabling this will reduce the amount of cellular data Arrival uses").foregroundColor(.gray)) {
                    Toggle("Display walking and driving time", isOn: self.$displayNavigationTime)
                }
                Section(header: Text("Transfers"), footer: Text("Allow for more time for transfers between platforms.").foregroundColor(.gray)) {
                    Picker("Extra transfer time", selection: self.$extraTransferMinutes) {
                        Text("None").tag(0)
                        ForEach([1, 2, 3, 5, 10], id: \.self) {minutes in
                            Text("\(minutes) min").tag(minutes)
                        }
                    }.onChange(of: self.extraTransferMinutes, perform: {_ in
                        Task {
                            await self.appState.updateArrivals()
                        }
                    })
                }
                Section(header: Text("Trips"), footer: Text("Let Arrival estimate what train you're on using your location.").foregroundColor(.gray)) {
                    Toggle("Use location in trip mode", isOn: self.$followTripLocation).onChange(of: self.followTripLocation, perform: {_ in
                        ActiveTrip.shared.updateLocator()
                        RideSharing.shared.settingChanged()
                    })
                }
                Section(header: Text("Delays"), footer: Text("Get a delay notification for your trips").foregroundColor(.gray)) {
                    Picker("Delay notifications", selection: self.$delayAlertMinutes) {
                        Text("Off").tag(0)
                        ForEach(LiveDelayAlerts.choices, id: \.self) {minutes in
                            Text("\(minutes) min").tag(minutes)
                        }
                    }.onChange(of: self.delayAlertMinutes, perform: {_ in
                        TripDelays.settingChanged()
                    })
                }
                Section(header: Text("Privacy"), footer: Text("Collect anonymous usage statistics to help improve Arrival.").foregroundColor(.gray)) {
                    Toggle("Share anonymous usage", isOn: self.$shareUsage).onChange(of: self.shareUsage, perform: {_ in
                        Usage.settingChanged()
                    })
                }
                if (self.rideSharing.isAvailable) {
                    Section(footer: Text("During a trip, anonymously send where your train is to Arrival. This makes arrival times better for everyone.").foregroundColor(.gray)) {
                        Toggle("Share train location", isOn: self.$improvePredictions).onChange(of: self.improvePredictions, perform: {_ in
                            RideSharing.shared.settingChanged()
                        }).disabled(!self.followTripLocation)
                    }
                }
                #if DEBUG
                Section(footer: Text("Only in builds from Xcode.").foregroundColor(.gray)) {
                    NavigationLink(destination: RideRecorderScreen()) {
                        Text("Record Rides")
                    }
                }
                #endif
                Section(header: Text("System Configuration")) {
                    SettingsRow("Version", self.version)
                }
                ArrivalLegal().frame(maxWidth: .infinity)
            }.foregroundColor(Color("TextColor")).task {
                await self.rideSharing.updateSettings(isShown: true)
            }.navigationTitle("Arrival Settings").navigationBarItems(trailing:Button(action: {
                self.appState.settingsModal = false
            }) {
                Text("Done").foregroundColor(Color("TextColor"))
            })
        }
    }
}

struct SettingsRow: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).textSelection(.enabled)
        }
    }
}
