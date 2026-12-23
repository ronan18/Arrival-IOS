//
//  SettingsScreen.swift
//  Arrival
//
//  Created by Ronan Furuta on 9/20/21.
//

import SwiftUI

struct SettingsScreen: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("displayNavigationTime") var displayNavigationTime = true
    @AppStorage(TripLocator.key) var followTripLocation = true
    @State var hasTripLog = !TripLog.isEmpty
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
                Section(header: Text("Trips"), footer: Text("Let Arrival estimate what train you're on using your location.").foregroundColor(.gray)) {
                    Toggle("Use location in trip mode", isOn: self.$followTripLocation).onChange(of: self.followTripLocation, perform: {_ in
                        ActiveTrip.shared.updateLocator()
                    })
                }
                if (self.hasTripLog) {
                    Section(footer: Text("What trip mode noticed on your last trips. Stays on this device unless you share it.").foregroundColor(.gray)) {
                        ShareLink("Share trip log", item: TripLog.file).foregroundColor(.accentColor)
                        Button("Clear trip log", role: .destructive) {
                            TripLog.clear()
                            self.hasTripLog = false
                        }.foregroundColor(.red)
                    }
                }
                Section(header: Text("System Configuration")) {
                    SettingsRow("Version", self.version)
                }
                ArrivalLegal().frame(maxWidth: .infinity)
            }.foregroundColor(Color("TextColor")).navigationTitle("Arrival Settings").navigationBarItems(trailing:Button(action: {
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
