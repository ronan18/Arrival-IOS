//
//  ScheduleSettings.swift
//  Arrival
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS

/// Shows which BART schedule is stored on this device.
struct ScheduleSettings: View {
    @EnvironmentObject var appState: AppState
    
    var updateStatus: String {
        switch self.appState.scheduleUpdate {
        case .loading:
            return "Loading schedule"
        case .working(.checking):
            return "Checking with BART"
        case .working(.downloading(let progress)):
            return "Downloading \(Int(progress * 100))%"
        case .working(.installing):
            return "Updating schedule"
        case .updated:
            return "Schedule updated"
        case .failed:
            return self.appState.scheduleSummary?.status.current.hasEnded() == true ? "Couldn't reach BART." : "Couldn't reach BART. The saved schedule is still in use."
        case .idle:
            guard let checked = self.appState.scheduleSummary?.status.lastChecked else {
                return "Not checked yet"
            }
            return "Last checked \(checked.bayDayAndTime)"
        }
    }
    var body: some View {
        Form {
            if let summary = self.appState.scheduleSummary {
                FeedSection(title: "Downloaded Schedule", feed: summary.status.current)
                if let next = summary.status.next {
                    FeedSection(title: "Next Schedule", feed: next)
                }
            }
            Section(footer: Text(self.updateStatus).foregroundColor(.gray)) {
                Button(action: {
                    Task {
                        await self.appState.updateSchedule(force: true)
                    }
                }) {
                    HStack {
                        Text("Check for updates")
                        Spacer()
                        if (self.appState.scheduleUpdate.isWorking) {
                            ProgressView()
                        }
                    }
                }.foregroundColor(.accentColor).disabled(self.appState.scheduleUpdate.isWorking)
                if case .working(.downloading(let progress)) = self.appState.scheduleUpdate {
                    ProgressView(value: min(max(progress, 0), 1))
                }
            }
            if let summary = self.appState.scheduleSummary {
                Section(header: Text("Contents")) {
                    SettingsRow("Stations", summary.stations.formatted())
                    SettingsRow("Routes", summary.routes.formatted())
                    SettingsRow("Trips", summary.trips.formatted())
                    SettingsRow("Stop times", summary.stopTimes.formatted())
                }
            }
        }.foregroundColor(Color("TextColor")).navigationTitle("Schedule")
    }
}

private struct FeedSection: View {
    let title: String
    let feed: GTFSFeedStatus.Feed
    var body: some View {
        Section(header: Text(title), footer: Text(feed.name ?? "Included with the app until BART's current schedule is downloaded.").foregroundColor(.gray)) {
            SettingsRow("Starts", feed.firstDay.bayFullDay)
            SettingsRow("Ends", feed.lastDay.bayFullDay)
            if let downloaded = feed.downloaded {
                SettingsRow("Downloaded", downloaded.bayDayAndTime)
            }
            if let size = feed.size {
                SettingsRow("Size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            }
        }
    }
}
