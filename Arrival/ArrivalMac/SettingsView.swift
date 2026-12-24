//
//  SettingsView.swift
//  ArrivalMac
//

import ArrivalCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettings()
            }
            Tab("Menu Bar", systemImage: "menubar.rectangle") {
                MenuBarOptions()
            }
            Tab("Schedule", systemImage: "calendar") {
                ScheduleOptions()
            }
            Tab("Notifications", systemImage: "bell") {
                ReminderOptions()
            }
        }.frame(width: 460).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @AppStorage(TimeSettings.key) private var showsClock = false
    @AppStorage(ArrivalDataManager.extraTransferMinutesKey) private var extraTransferMinutes = 0
    @AppStorage(SiriSharing.key) private var sharesWithSiri = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(TransitService.self) private var service
    var body: some View {
        Form {
            Picker("Show departures as", selection: self.$showsClock) {
                Text("Minutes").tag(false)
                Text("Clock times").tag(true)
            }
            Picker("Extra transfer time", selection: self.$extraTransferMinutes) {
                Text("None").tag(0)
                ForEach([1, 2, 3, 5, 10], id: \.self) {minutes in
                    Text("\(minutes) min").tag(minutes)
                }
            }.onChange(of: self.extraTransferMinutes) {
                Task {
                    await self.service.refresh()
                }
            }
            Toggle("Open at login", isOn: self.$opensAtLogin).onChange(of: self.opensAtLogin) {_, isOn in
                guard isOn != (SMAppService.mainApp.status == .enabled) else {
                    return
                }
                do {
                    try isOn ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                } catch {
                    print("error changing login item", error)
                    self.opensAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
            Toggle("Share with Siri and Spotlight", isOn: self.$sharesWithSiri).onChange(of: self.sharesWithSiri) {_, isOn in
                if (!isOn) {
                    Task {
                        await SiriSharing.forget()
                    }
                }
            }.help("Lets macOS suggest the stations and trips you choose. Turning this off also removes what was already shared.")
        }.formStyle(.grouped)
    }
}

private struct MenuBarOptions: View {
    @AppStorage(MenuBarSettings.key) private var isOn = true
    @AppStorage(MenuBarSettings.minutesKey) private var showsMinutes = false
    @AppStorage(MenuBarSettings.favoriteKey) private var favorite = ""
    @Environment(TransitService.self) private var service
    @Environment(Favorites.self) private var favorites
    var body: some View {
        Form {
            Toggle("Show Arrival in the menu bar", isOn: self.$isOn)
            Group {
                Toggle("Show minutes to the next train", isOn: self.$showsMinutes)
                Picker("Trains from", selection: self.$favorite) {
                    Text("Your usual trip").tag("")
                    ForEach(self.favorites.all) {favorite in
                        Text(self.service.name(favorite.from) + (favorite.to.map({ " to \(self.service.name($0))" }) ?? "")).tag(favorite.id)
                    }
                }
            }.disabled(!self.isOn)
            Text("While it's there, Arrival keeps running when you close its last window.").font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}

private struct ScheduleOptions: View {
    @Environment(TransitService.self) private var service
    private var isWorking: Bool {
        switch self.service.schedule {
        case .loading, .working:
            return true
        case .idle, .failed:
            return false
        }
    }
    var body: some View {
        Form {
            if let status = self.service.summary?.status {
                LabeledContent("Schedule until", value: status.current.lastDay.bayFullDay)
                if let next = status.next {
                    LabeledContent("Next schedule from", value: next.firstDay.bayFullDay)
                }
                LabeledContent("Last checked", value: status.lastChecked?.bayDayAndTime ?? "Never")
            }
            HStack {
                Button("Check Now") {
                    Task {
                        await self.service.updateSchedule(force: true)
                    }
                }.disabled(self.isWorking)
                if case .working(.downloading(let progress)) = self.service.schedule {
                    ProgressView(value: min(max(progress, 0), 1))
                } else if (self.isWorking) {
                    ProgressView().controlSize(.small)
                } else if (self.service.schedule == .failed) {
                    Text("Couldn't reach BART.").foregroundStyle(.secondary)
                }
            }
            Text("Arrival keeps BART's schedule on this Mac, so it works offline too.").font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}

private struct ReminderOptions: View {
    @AppStorage(Reminders.bufferKey) private var buffer = 5
    @AppStorage(Reminders.fixedKey) private var fixed = 15
    var body: some View {
        Form {
            Picker("Extra time to get to the station", selection: self.$buffer) {
                ForEach([0, 2, 5, 10, 15], id: \.self) {minutes in
                    Text(minutes == 0 ? "None" : "\(minutes) min").tag(minutes)
                }
            }
            Picker("Without a location, remind me", selection: self.$fixed) {
                ForEach([5, 10, 15, 20, 30, 45], id: \.self) {minutes in
                    Text("\(minutes) min before").tag(minutes)
                }
            }
            Text("Reminders follow the train's delays while Arrival is open. They can't alert you on time while this Mac is asleep.").font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}
