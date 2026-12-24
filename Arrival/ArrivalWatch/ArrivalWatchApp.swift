//
//  ArrivalWatchApp.swift
//  ArrivalWatch
//

import SwiftUI

@main
struct ArrivalWatchApp: App {
    @Environment(\.scenePhase) private var scene
    @StateObject private var model = WatchModel.shared
    init() {
        WatchModel.shared.start()
    }
    var body: some Scene {
        WindowGroup {
            WatchHome().environmentObject(self.model)
        }.onChange(of: self.scene, initial: true) {
            if (self.scene == .active) {
                self.model.open()
            } else {
                self.model.close()
            }
        }
    }
}

/// During a trip what to do now, then the stops, then a way to end it, turning the Digital Crown. Otherwise the station.
struct WatchHome: View {
    private enum Page {
        case now, stops, end
    }
    @EnvironmentObject private var model: WatchModel
    @State private var page = Page.now
    var body: some View {
        // Only one stack, because a page can't have its own
        NavigationStack {
            if let trip = self.model.trip {
                TabView(selection: self.$page) {
                    TripView(trip: trip).tag(Page.now)
                    TripStopsView(trip: trip).tag(Page.stops)
                    EndTripView(trip: trip).tag(Page.end)
                }.tabViewStyle(.verticalPage).onChange(of: trip.id) {
                    self.page = .now
                }.onAppear {
                    self.model.isStationShown = false
                }.onDisappear {
                    self.page = .now
                }
            } else {
                StationView().onAppear {
                    self.model.isStationShown = true
                }
            }
        }
    }
}

/// Shows something again as time goes by. Less often while the wrist is down, because the screen is then only updated every minute.
struct Ticking<Content: View>: View {
    @Environment(\.isLuminanceReduced) private var isDimmed
    @ViewBuilder let content: (Date) -> Content
    var body: some View {
        TimelineView(.periodic(from: .now, by: self.isDimmed ? 60 : 5)) {context in
            // It can be a little ahead of or behind the clock
            self.content(max(context.date, .now))
        }
    }
}

enum WatchWords {
    /// Such as "4 min", or the time when that is far away.
    static func until(_ time: Int, at date: Date) -> String {
        let minutes = (time - Int(date.timeIntervalSince1970)) / 60
        return minutes < 1 ? "now" : minutes > 60 ? Self.clock(time) : "\(minutes) min"
    }
    static func clock(_ time: Int) -> String {
        return Countdown.clock(Date(timeIntervalSince1970: TimeInterval(time)))
    }
    /// Says how old something is once that matters, such as "Updated 6 min ago".
    static func age(_ made: Double, at date: Date) -> String? {
        let minutes = Int(date.timeIntervalSince1970 - made) / 60
        guard minutes >= 2 else {
            return nil
        }
        return minutes < 60 ? "Updated \(minutes) min ago" : "Updated at \(Self.clock(Int(made)))"
    }
}
