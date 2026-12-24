//
//  TripStopsView.swift
//  ArrivalWatch
//

import ArrivalLive
import SwiftUI

/// The stops still to come, with every train that is left.
struct TripStopsView: View {
    let trip: WatchTrip
    var body: some View {
        Ticking {date in
            let now = Int(date.timeIntervalSince1970), status = self.trip.status(at: now)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(self.trip.plan.legs.enumerated()).dropFirst(status.leg), id: \.offset) {index, leg in
                        self.train(leg, index: index, status: status, now: now)
                    }
                }.padding(.horizontal, 4)
            }
        }.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WatchCorner(text: "Stops", color: .white).accessibilityAddTraits(.isHeader)
            }
        }
    }
    private func train(_ leg: LiveTripPlan.Leg, index: Int, status: LiveTripStatus, now: Int) -> some View {
        let visits = self.trip.plan.visits(leg: index, train: self.trip.trains.indices.contains(index) ? self.trip.trains[index] : nil, at: now)
        // The ones they have passed don't matter anymore, and there isn't much room
        let isRiding = index == status.leg && status.phase == .riding
        let shown = leg.stops.indices.filter({ !isRiding || $0 == leg.stops.count - 1 || !visits[$0].hasLeft })
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color(line: leg.color)).frame(width: 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(leg.destination) train").font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                ForEach(shown, id: \.self) {stop in
                    self.row(leg.stops[stop].name, time: stop == 0 ? visits[stop].departs : visits[stop].arrives, isSkipped: visits[stop].isSkipped, isBold: stop == 0 || stop == leg.stops.count - 1)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
    private func row(_ name: String, time: Int, isSkipped: Bool, isBold: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(name).strikethrough(isSkipped).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Text(isSkipped ? "skipped" : WatchWords.clock(time)).monospacedDigit().fixedSize()
        }.font(isBold ? .caption2.bold() : .caption2).accessibilityElement(children: .combine)
    }
}

/// The last page of a trip: where it goes, and a way to end it.
struct EndTripView: View {
    let trip: WatchTrip
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var isDimmed
    @State private var isEnding = false
    var body: some View {
        GeometryReader {screen in
            // Only scrolls with large text
            ScrollView {
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    self.route
                    Spacer(minLength: 0)
                    // Asks first, because a trip can only be started again on the phone
                    Button("End Trip", role: .destructive) {
                        self.isEnding = true
                    }
                }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: screen.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }.containerBackground(self.colors[0].opacity(self.isDimmed ? 0 : 0.3).gradient, for: .tabView).confirmationDialog("End this trip?", isPresented: self.$isEnding) {
            Button("End Trip", role: .destructive) {
                self.model.end()
            }
        }
    }
    /// The lines' colors, in the order they are taken.
    private var colors: [Color] {
        return self.trip.plan.legs.map({ Color(line: $0.color) })
    }
    private var route: some View {
        VStack(alignment: .leading, spacing: 10) {
            self.station(self.trip.plan.from.name, color: self.colors[0])
            self.station(self.trip.plan.to.name, color: self.colors[self.colors.count - 1])
        }.frame(maxWidth: .infinity, alignment: .leading).backgroundPreferenceValue(StationDots.self) {dots in
            GeometryReader {space in
                if let first = dots.first, let last = dots.last {
                    // From one dot to the other, changing color like the trip does
                    Path {path in
                        path.move(to: space[first])
                        path.addLine(to: space[last])
                    }.stroke(LinearGradient(colors: self.colors, startPoint: .top, endPoint: .bottom), lineWidth: 4)
                }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel("\(self.trip.plan.from.name) to \(self.trip.plan.to.name)")
    }
    private func station(_ name: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Circle().fill(.white).padding(3).background(color, in: Circle()).frame(width: 14, height: 14).anchorPreference(key: StationDots.self, value: .center, transform: { [$0] })
            Text(name).font(.headline).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Where the dots next to the stations are, for the line between them.
private struct StationDots: PreferenceKey {
    static let defaultValue: [Anchor<CGPoint>] = []
    static func reduce(value: inout [Anchor<CGPoint>], nextValue: () -> [Anchor<CGPoint>]) {
        value += nextValue()
    }
}
