//
//  SharedTripSheet.swift
//  Arrival
//

import ArrivalLive
import SwiftUI

/// Gets a trip that someone shared, for as long as it's on screen.
@MainActor
private final class SharedTripFollower: ObservableObject {
    let id: String
    @Published private(set) var trip: SharedTrip? = nil
    /// Whether it isn't shared anymore, or never was.
    @Published private(set) var isGone = false
    @Published private(set) var isFailing = false
    /// When the server last answered.
    @Published private(set) var heard: Date? = nil
    private var isCounted = false
    
    init(id: String) {
        self.id = id
    }
    
    func follow() async {
        while (!Task.isCancelled && !self.isGone) {
            // Following someone's own trip can keep the app running while nobody looks
            if (UIApplication.shared.applicationState != .background) {
                await self.refresh()
            }
            // Arriving can turn out to be wrong, when they missed the train, but that's rare
            try? await Task.sleep(nanoseconds: self.trip?.hasArrived == true ? 60_000_000_000 : 10_000_000_000)
        }
    }
    func refresh() async {
        guard !self.isGone, let server = LiveServer.shared else {
            return
        }
        do {
            let trip = try await server.sharedTrip(self.id)
            withAnimation {
                self.trip = trip
                self.isFailing = false
            }
            self.heard = .now
        } catch {
            guard !Task.isCancelled else {
                return
            }
            withAnimation {
                if ((error as? URLError)?.userInfo[LiveServer.statusKey] as? Int == 404) {
                    // Someone who still has it open after the trip can go on looking at how it went
                    self.isGone = self.trip?.hasArrived != true
                } else {
                    self.isFailing = true
                }
            }
        }
    }
    /// The website counts someone who looks for a moment too.
    func count() async {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled, !self.isCounted, Usage.isOn, let server = LiveServer.shared else {
            return
        }
        self.isCounted = true
        try? await server.countView(self.id)
    }
}

/// Someone else's trip, from a link they shared. The same as its page on the website (Arrival-Share), for people who have the app.
struct SharedTripSheet: View {
    @StateObject private var follower: SharedTripFollower
    private let close: () -> ()
    private init(id: String, close: @escaping () -> ()) {
        self._follower = StateObject(wrappedValue: SharedTripFollower(id: id))
        self.close = close
    }
    
    private static weak var shown: UIViewController? = nil
    /// Goes on top of whatever is open, which SwiftUI's own sheets can't, so that nobody loses what they were doing.
    static func show(_ id: String, appState: AppState) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let root = window.rootViewController else {
            return
        }
        if let shown = self.shown, let below = shown.presentingViewController {
            // Another trip takes its place
            self.shown = nil
            below.dismiss(animated: false)
        }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        var close = {}
        let sheet = UIHostingController(rootView: SharedTripSheet(id: id, close: { close() }).environmentObject(appState))
        close = {[weak sheet] in sheet?.dismiss(animated: true) }
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        self.shown = sheet
        top.present(sheet, animated: true)
    }
    
    var body: some View {
        NavigationStack {
            Group {
                if (self.follower.isGone) {
                    self.message("This trip is no longer shared", symbol: "link")
                } else if let trip = self.follower.trip, let plan = trip.plan {
                    ScrollView {
                        // Counts down even when nothing else changes
                        TimelineView(.periodic(from: .now, by: 1)) {context in
                            self.content(trip, plan: plan, at: Int(context.date.timeIntervalSince1970)).padding()
                        }
                    }
                } else if (self.follower.isFailing) {
                    self.message("Can't load this trip", symbol: "wifi.exclamationmark", isRetrying: true)
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).foregroundColor(Color("TextColor")).navigationTitle("Shared trip").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        self.close()
                    }
                }
            }
        }.task {
            await self.follower.follow()
        }.task {
            await self.follower.count()
        }.onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) {_ in
            Task {
                await self.follower.refresh()
            }
        }
    }
    
    private func message(_ text: String, symbol: String, isRetrying: Bool = false) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.largeTitle).foregroundColor(.secondary).accessibilityHidden(true)
            Text(text).font(.title3.bold()).multilineTextAlignment(.center)
            if (isRetrying) {
                Button("Try again") {
                    Task {
                        await self.follower.refresh()
                    }
                }.buttonStyle(TripButtonStyle(isProminent: true))
            }
        }.padding()
    }
    
    private func content(_ trip: SharedTrip, plan: LiveTripPlan, at now: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            self.summary(trip, at: now)
            if let problem = trip.status.problem, !trip.hasArrived {
                Label("\(Self.explanation(problem)). The arrival time may change.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold()).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.yellow.opacity(0.2), in: ArrivalShape.inner)
            }
            ForEach(plan.legs.indices, id: \.self) {index in
                if (index > 0 && index > trip.status.leg && !trip.hasArrived), let connection = trip.legs[index - 1].connection {
                    TripChangeText(leg: plan.legs[index], connection: connection).frame(maxWidth: .infinity)
                }
                if (trip.hasArrived || index < trip.status.leg) {
                    TripDoneStep(leg: plan.legs[index], visits: trip.visits(leg: index))
                } else if (index == trip.status.leg) {
                    SharedTripStep(leg: plan.legs[index], visits: trip.visits(leg: index), isRiding: trip.status.phase == .riding)
                } else {
                    TripLaterStep(leg: plan.legs[index], visits: trip.visits(leg: index))
                }
            }
            Text(self.updated(trip, at: now)).font(.footnote).foregroundColor(.secondary).frame(maxWidth: .infinity)
        }
    }
    /// When they get there, and what they're doing now.
    private func summary(_ trip: SharedTrip, at now: Int) -> some View {
        let late = Lateness.minutes(trip.status.finishesLate.map(TimeInterval.init))
        let time = Date(timeIntervalSince1970: TimeInterval(trip.status.finishes)).bayTime
        return VStack(alignment: .leading, spacing: 0) {
            Text(trip.hasArrived ? "Arrived at" : "Arriving at").font(.headline)
            Text(trip.destination).font(.title.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.6)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(time.filter({ $0.isNumber || $0 == ":" })).font(.system(size: 64, weight: .heavy)).monospacedDigit()
                Text(time.filter(\.isLetter).lowercased()).font(.title2.weight(.heavy))
            }.lineLimit(1).minimumScaleFactor(0.6).foregroundColor(late == nil ? Color("TextColor") : Lateness.color).accessibilityElement(children: .ignore).accessibilityLabel(time)
            HStack(spacing: 12) {
                if (!trip.hasArrived) {
                    Text("\(SharedTrip.duration(trip.status.finishes - now)) left").bold()
                }
                if let late = late {
                    Text("\(late) min late").bold().foregroundColor(Lateness.color)
                } else if (trip.status.problem == nil && (trip.status.isLive || !trip.hasArrived)) {
                    Text(trip.status.isLive ? "on time" : "as scheduled").foregroundColor(.secondary)
                }
            }.font(.headline.weight(.regular)).monospacedDigit()
            TripProgressBar(parts: TripProgressBar.Part.filling(trip.legs.map({leg in
                .init(color: Color(bartColor: leg.color), starts: Double(leg.stops.first?.departs ?? 0), ends: Double(leg.stops.last?.arrives ?? 0))
            }), since: trip.began.map(Double.init)), now: Double(trip.hasArrived ? max(now, trip.status.finishes) : now)).padding(.vertical, 14)
            if (!trip.hasArrived) {
                let activity = trip.activity(at: now)
                Text(activity.title).font(.headline)
                Text(activity.detail).foregroundColor(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func updated(_ trip: SharedTrip, at now: Int) -> String {
        if (self.follower.isFailing) {
            return "Can't refresh. Last updated \((self.follower.heard ?? .now).bayTime)"
        }
        guard !trip.hasArrived else {
            return ""
        }
        return trip.updated > 0 && now - trip.updated > 120 ? "BART hasn't updated its times since \(Date(timeIntervalSince1970: TimeInterval(trip.updated)).bayTime)" : "Refreshes automatically"
    }
    private static func explanation(_ problem: LiveTripStatus.Problem) -> String {
        switch problem {
        case .canceled:
            return "A train on this trip was canceled"
        case .skipped:
            return "A train is skipping a stop on this trip"
        case .missed:
            return "They may miss their next train"
        }
    }
}

/// The train they're on or take next, with where it is.
private struct SharedTripStep: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    let isRiding: Bool
    var body: some View {
        // The stop the train gets to next
        let next = self.isRiding ? self.visits.indices.dropFirst().first(where: { !self.visits[$0].hasLeft && !self.visits[$0].isSkipped }) : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                TripTrainName(leg: self.leg)
                Spacer()
                LiveLabel(isPredicted: TripWords.isPredicted(self.visits))
            }
            Text(TripWords.ride(self.visits)).font(.subheadline).foregroundColor(.secondary)
            ForEach(self.leg.stops.indices, id: \.self) {index in
                let visit = self.visits[index], isEnd = index == 0 || index == self.visits.count - 1, hasLeft = self.isRiding && visit.hasLeft
                HStack {
                    Image(systemName: index == self.visits.count - 1 ? "arrow.forward.circle.fill" : hasLeft ? "checkmark.circle" : index == next ? "circle.fill" : "circle").font(.subheadline).foregroundColor(Color(bartColor: self.leg.color)).frame(width: 22, alignment: .leading).accessibilityHidden(true)
                    Text(self.leg.stops[index].name).font(isEnd || index == next ? .headline : .subheadline).strikethrough(visit.isSkipped).lineLimit(1)
                    Spacer()
                    TripStopTime(visit: visit, time: index == 0 ? visit.departs : visit.arrives, planned: index == 0 ? self.leg.stops[index].departs : self.leg.stops[index].arrives, font: isEnd || index == next ? .headline : .subheadline, isEnd: isEnd)
                }.opacity(hasLeft ? 0.5 : 1).accessibilityElement(children: .combine).accessibilityValue(hasLeft ? "passed" : index == next ? "next stop" : "")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).modifier(TripStepCard(color: Color(bartColor: self.leg.color), isCurrent: true))
    }
}
