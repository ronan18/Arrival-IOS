//
//  TimeChooserView.swift
//  TimeChooserView
//
//  Created by Ronan Furuta on 8/29/21.
//

import SwiftUI
import ArrivalCore

struct TimeChooserView: View {
    @EnvironmentObject var appState: AppState
    @Binding var chooseDestinationNext: Bool
    @State private var type: TripType = .leave
    @State private var customTime = Date()
    /// Once someone picks a time on the calendar, it stays there.
    @State private var hasCustomTime = false
    @State private var now = Date()
    @State private var leaveTimes = TripTime.leaving()
    /// Empty until it's known how soon someone can get there.
    @State private var arriveTimes: [TripTime] = []
    
    private var times: [TripTime] {
        return self.type == .arrive ? self.arriveTimes : self.leaveTimes
    }
    private func choose(_ time: TripTime) {
        self.appState.timeChooser = false
        Task {
            await self.appState.setTripTime(time)
        }
    }
    private func isChosen(_ time: TripTime) -> Bool {
        let chosen = self.appState.timeConfig
        return chosen.type == time.type && abs(chosen.time.timeIntervalSince(time.time)) < 30
    }
    /// From now until the end of the last schedule on this device.
    private var range: ClosedRange<Date> {
        let status = self.appState.scheduleSummary?.status
        guard let lastDay = (status?.next ?? status?.current)?.lastDay else {
            return self.now...self.now.addingTimeInterval(60*60*24*7)
        }
        return self.now...max(self.now, lastDay.addingTimeInterval(60*60*12 - 60))
    }
    /// Starts the calendar at the first suggestion, until someone changes it.
    private func resetCustomTime() {
        guard !self.hasCustomTime, let first = self.times.first else {
            return
        }
        self.customTime = first.time
    }
    /// Bases the suggestions on the next trips, so that they are all times someone can make.
    private func suggest() async {
        guard let from = self.appState.fromStation, let to = self.appState.toStation else {
            return
        }
        // The trips on screen are the next ones, unless another time is chosen
        let shown = self.appState.timeConfig.type == .now ? self.appState.arrivals : []
        let next = shown.isEmpty ? await ArrivalDataManager.shared.tripPlans(from: from, to: to, time: TripTime(type: .now), count: 3) : shown
        let trips = next.compactMap({arrival -> (leaves: Date, arrives: Date)? in
            guard case .tripPlan(let trip) = arrival.type, let first = trip.connections.first, let last = trip.connections.last else {
                return nil
            }
            return (first.expectedStartTime, last.expectedEndTime)
        })
        // A train that is about to leave is probably too soon to catch
        let catchable = trips.filter({ $0.leaves > Date() + 2 * 60 })
        self.now = Date()
        self.leaveTimes = TripTime.leaving(from: self.now, firstTrain: catchable.map(\.leaves).min())
        self.arriveTimes = TripTime.arriving(earliest: catchable.map(\.arrives).min() ?? self.now + 30 * 60)
        self.resetCustomTime()
    }
    var body: some View {
        NavigationStack {
            Group {
                if (self.appState.toStation == nil) {
                    ChooseADestination(chooseDestinationNext: self.$chooseDestinationNext)
                } else {
                    self.chooser
                }
            }.navigationTitle("Choose Trip Time").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        self.appState.timeChooser = false
                    }.foregroundColor(Color("TextColor"))
                }
                ToolbarItem(placement: .primaryAction) {
                    // Without a destination, the trains are always the next ones
                    if (self.appState.toStation != nil) {
                        Button("Now") {
                            self.choose(TripTime(type: .now))
                        }.bold().accessibilityLabel("Leave now")
                    }
                }
            }
        }
    }
    private var chooser: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Leave or arrive", selection: self.$type) {
                    Text("Leave at").tag(TripType.leave)
                    Text("Arrive by").tag(TripType.arrive)
                }.pickerStyle(.segmented)
                TripTimeOptions(times: self.times, now: self.now, isChosen: self.isChosen, choose: self.choose)
                Text("Or choose another time").font(.subheadline).foregroundColor(Color("TextColor")).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4).padding(.bottom, -8)
                DatePicker("Another time", selection: .init(get: {self.customTime}, set: {
                    self.customTime = $0
                    self.hasCustomTime = true
                }), in: self.range).datePickerStyle(.graphical).environment(\.timeZone, .bayArea)
            }.padding()
        }.safeAreaInset(edge: .bottom) {
            LargeButton(self.customTitle, action: {
                self.choose(TripTime(type: self.type, time: self.customTime))
            }).padding(.horizontal).padding(.vertical, 8)
        }.onAppear {
            let chosen = self.appState.timeConfig
            self.type = chosen.type == .arrive ? .arrive : .leave
            if (chosen.type != .now && chosen.time > Date()) {
                self.customTime = chosen.time
                self.hasCustomTime = true
            }
            self.resetCustomTime()
        }.onChange(of: self.type) {_ in
            self.resetCustomTime()
        }.task {
            await self.suggest()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                self.now = Date()
                // The suggestions only move once the first has gone by, not while someone is about to tap one
                if let first = self.times.first, first.time < self.now + 60 {
                    await self.suggest()
                }
            }
        }
    }
    private var customTitle: String {
        let day = self.customTime.isTodayInBayArea ? "" : " \(self.customTime.bayDay),"
        return "\(self.type == .arrive ? "Arrive by" : "Leave at")\(day) \(self.customTime.bayTime)"
    }
}

struct ChooseADestination: View {
    @EnvironmentObject var appState: AppState
    @Binding var chooseDestinationNext: Bool
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tram.fill").font(.largeTitle).foregroundColor(.accentColor).accessibilityHidden(true)
            Text("Where are you going?").font(.title2).bold()
            Text("Choose a destination station first, then a time for the trip.")
            Button(action: {
                self.chooseDestinationNext = true
                self.appState.timeChooser = false
            }) {
                Label("Choose destination station", systemImage: "list.dash")
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.top, 10)
        }.multilineTextAlignment(.center).foregroundColor(Color("TextColor")).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The suggested times. Tapping one chooses it right away.
struct TripTimeOptions: View {
    let times: [TripTime]
    let now: Date
    let isChosen: (TripTime) -> Bool
    let choose: (TripTime) -> ()
    @Environment(\.dynamicTypeSize) var typeSize
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: self.typeSize.isAccessibilitySize ? 1 : 3), spacing: 10) {
            if (self.times.isEmpty) {
                ForEach(0..<6, id: \.self) {_ in
                    TripTimeOption(time: TripTime(type: .arrive, time: self.now + 30 * 60), now: self.now, isChosen: false, choose: self.choose).redacted(reason: .placeholder).disabled(true).accessibilityHidden(true)
                }
            }
            ForEach(self.times, id: \.time) {time in
                TripTimeOption(time: time, now: self.now, isChosen: self.isChosen(time), choose: self.choose)
            }
        }
    }
}

struct TripTimeOption: View {
    let time: TripTime
    let now: Date
    let isChosen: Bool
    let choose: (TripTime) -> ()
    /// How far away it is, or the day if that's many hours from now and not today.
    private var caption: String {
        let minutes = Int((self.time.time.timeIntervalSince(self.now) / 60).rounded())
        if (minutes < 60) {
            return "in \(max(1, minutes)) min"
        } else if (minutes >= 6 * 60 && !self.time.time.isTodayInBayArea) {
            return self.time.time.bayDay
        }
        return minutes % 60 == 0 ? "in \(minutes / 60) hr" : "in \(minutes / 60) hr \(minutes % 60) min"
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: {self.choose(self.time)}) {
            VStack(spacing: 2) {
                Text(self.time.time.bayTime).font(.headline).monospacedDigit()
                Text(self.caption).font(.caption).opacity(self.isChosen ? 0.9 : 0.7)
            }.lineLimit(1).minimumScaleFactor(0.7).foregroundColor(self.isChosen ? .white : Color("TextColor")).padding(.vertical, 10).padding(.horizontal, 6).frame(maxWidth: .infinity).background(self.isChosen ? Color.accentColor : Color("CardBG"), in: shape).overlay(shape.strokeBorder(self.isChosen ? Color.clear : Color("CardBorder"), lineWidth: 1.5)).contentShape(shape)
        }.buttonStyle(.plain).accessibilityAddTraits(self.isChosen ? .isSelected : [])
    }
}

struct LargeButton: View {
    let text: String
    let action: () -> ()
    init(_ text: String, action: @escaping () -> ()) {
        self.text = text
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(self.text).frame(maxWidth: 400).font(.headline)
        }.tint(.accentColor).buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
    }
}
