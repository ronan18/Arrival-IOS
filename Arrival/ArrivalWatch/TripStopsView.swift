//
//  TripStopsView.swift
//  ArrivalWatch
//

import ArrivalLive
import SwiftUI

/// Every step of the trip, short enough to see where to get off without scrolling through all the stops: where they are, how many
/// stops that takes, and where to get off. The rest shows when they tap a train.
struct TripStopsView: View {
    let trip: WatchTrip
    /// The trains whose stops all show, by their place in the trip.
    @State private var open: Set<Int> = []
    var body: some View {
        Ticking {date in
            let now = Int(date.timeIntervalSince1970), status = self.trip.status(at: now)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(self.trip.plan.legs.enumerated()), id: \.offset) {index, leg in
                        if (index >= status.leg && status.phase != .arrived) {
                            self.train(leg, index: index, status: status, now: now)
                        } else if (status.phase != .riding || self.open.contains(status.leg)) {
                            // While riding they are with the other stops that were passed
                            self.finished(leg, index: index, isOpen: self.open.contains(status.leg), now: now)
                        }
                    }
                }.padding(.horizontal, 4)
            }
        }.onChange(of: self.trip.id) {
            self.open = []
        }.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WatchCorner(text: "Steps", color: .white).accessibilityAddTraits(.isHeader)
            }
        }
    }
    private func visits(_ index: Int, now: Int) -> [LiveTripPlan.Visit] {
        return self.trip.plan.visits(leg: index, train: self.trip.trains.indices.contains(index) ? self.trip.trains[index] : nil, at: now)
    }
    /// A train they were on before. Only where from and to, unless they want to see the stops.
    @ViewBuilder
    private func finished(_ leg: LiveTripPlan.Leg, index: Int, isOpen: Bool, now: Int) -> some View {
        let visits = self.visits(index, now: now), last = visits.count - 1
        let stops = isOpen ? Array(0...last) : [0, last]
        VStack(alignment: .leading, spacing: 0) {
            ForEach(stops, id: \.self) {stop in
                StepRow(step: TripStep(kind: .passed, stops: [stop]), leg: leg, visits: visits, color: Color(line: leg.color), isFirst: stop == 0, isLast: stop == last)
            }
        }
    }
    private func train(_ leg: LiveTripPlan.Leg, index: Int, status: LiveTripStatus, now: Int) -> some View {
        let visits = self.visits(index, now: now), isRiding = index == status.leg && status.phase == .riding
        // Trains before this one end where the next one starts, so that station counts once
        let before = isRiding ? self.trip.plan.legs.prefix(index).reduce(0, { $0 + $1.stops.count - 1 }) : 0
        let isOpen = self.open.contains(index), color = Color(line: leg.color)
        let steps = TripStep.steps(of: visits, isRiding: isRiding, isOpen: isOpen, before: before)
        // With only a stop or two there is nothing to unfold
        let canOpen = isOpen || steps.contains(where: \.isFolded)
        return VStack(alignment: .leading, spacing: 0) {
            if (!isRiding) {
                Text("\(index == 0 ? "Take" : "Change to") \(leg.destination) train").font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(steps.enumerated()), id: \.element.id) {place, step in
                let row = StepRow(step: step, leg: leg, visits: visits, color: color, isFirst: place == 0, isLast: place == steps.count - 1)
                if (step.isFolded) {
                    Button(action: {
                        self.toggle(index)
                    }) {
                        row
                    }.buttonStyle(.plain).accessibilityHint("Shows every stop")
                } else {
                    row
                }
            }
        }.contentShape(Rectangle()).onTapGesture {
            if (canOpen) {
                self.toggle(index)
            }
        }.accessibilityAction(named: isOpen ? "Show fewer stops" : "Show every stop") {
            if (canOpen) {
                self.toggle(index)
            }
        }
    }
    private func toggle(_ index: Int) {
        withAnimation {
            self.open.formSymmetricDifference([index])
        }
    }
}

/// A line on the page of steps: one stop, or a few that don't matter much right now.
private struct TripStep: Identifiable {
    enum Kind {
        case passed, next, later, off
        /// Where to get off, and there are no more stops before that.
        case offNext
    }
    let kind: Kind
    /// By their place on the train's way.
    let stops: [Int]
    /// How many were passed on other trains.
    var before = 0
    var id: Int {
        return self.stops[0]
    }
    var isFolded: Bool {
        return self.stops.count + self.before > 1
    }
    
    static func steps(of visits: [LiveTripPlan.Visit], isRiding: Bool, isOpen: Bool, before: Int) -> [TripStep] {
        let last = visits.count - 1
        let next = isRiding ? visits.indices.dropFirst().first(where: { !visits[$0].hasLeft && !visits[$0].isSkipped }) ?? last : nil
        // Before that they get on at the first stop. On the train that is behind them, or about to be
        let passed = Array(0..<(next ?? 0)), later = Array(((next ?? 0) + 1)..<max(last, (next ?? 0) + 1))
        func group(_ stops: [Int], _ kind: Kind, before: Int = 0) -> [TripStep] {
            // One stop takes as much room as saying that there is one
            guard !isOpen, stops.count + before > 1 else {
                return stops.map({ TripStep(kind: kind, stops: [$0]) })
            }
            return [TripStep(kind: kind, stops: stops, before: before)]
        }
        var steps = group(passed, .passed, before: before)
        if (!isRiding) {
            steps.append(TripStep(kind: .later, stops: [0]))
        } else if let next = next, next != last {
            steps.append(TripStep(kind: .next, stops: [next]))
        }
        return steps + group(later, .later) + [TripStep(kind: next == last ? .offNext : .off, stops: [last])]
    }
}

private struct StepRow: View {
    /// How wide the train's line and its stops are.
    static let rail: CGFloat = 14
    let step: TripStep
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    let color: Color
    let isFirst: Bool
    let isLast: Bool
    
    private var isPassed: Bool {
        return self.step.kind == .passed
    }
    /// Says what to do there. Where they get on is clear from the line above it.
    private var label: String? {
        switch self.step.kind {
        case .next:
            return "Next stop"
        case .off:
            return "Get off"
        case .offNext:
            return "Get off next"
        default:
            return nil
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            self.line
            if (self.step.isFolded) {
                // Ones that the train doesn't stop at don't count
                let count = self.step.stops.filter({ !self.visits[$0].isSkipped }).count + self.step.before
                Text(self.isPassed ? "\(count) stops passed" : "\(count) \(self.isFirst ? "" : "more ")stops").lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
            } else {
                self.stop(self.step.stops[0])
            }
        }.font(.caption2).foregroundStyle(self.isPassed || self.step.isFolded ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)).padding(.vertical, self.step.isFolded ? 6 : 3).background(alignment: .leading) {
            self.track
        }.contentShape(Rectangle()).accessibilityElement(children: .combine).accessibilityValue(self.isPassed && !self.step.isFolded ? "passed" : "")
    }
    @ViewBuilder
    private func stop(_ stop: Int) -> some View {
        let name = Text(self.leg.stops[stop].name).strikethrough(self.visits[stop].isSkipped)
        if let label = self.label {
            // The time is above the name, which then has all the room it needs
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(label).foregroundStyle(self.color).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    self.time(stop).bold()
                }
                ViewThatFits(in: .horizontal) {
                    name.font(.body.bold()).lineLimit(1)
                    name.font(.footnote.bold()).lineLimit(1)
                    name.font(.footnote.bold()).lineLimit(2)
                }.fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                name.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                self.time(stop)
            }.fontWeight(self.isPassed || stop > 0 ? .regular : .bold)
        }
    }
    /// Without "am", because all of them are soon and the names need the room. Red if the train is late there, unless that is over.
    private func time(_ stop: Int) -> some View {
        let visit = self.visits[stop], planned = self.leg.stops[stop], isLeaving = stop == 0 || (self.isPassed && stop < self.visits.count - 1)
        let time = isLeaving ? visit.departs : visit.arrives
        let late = self.isPassed || visit.isSkipped ? nil : LateMinutes.of(time - (isLeaving ? planned.departs : planned.arrives))
        let words = visit.isSkipped ? "skipped" : WatchWords.clock(time).trimmingCharacters(in: .letters.union(.whitespaces))
        return Text(words).monospacedDigit().foregroundStyle(late == nil ? AnyShapeStyle(.foreground) : AnyShapeStyle(LateMinutes.color)).fixedSize().accessibilityLabel(late.map({ "\(words), \($0) min late" }) ?? words)
    }
    /// The dot of a stop. None for a few at once.
    private var line: some View {
        ZStack {
            switch self.step.kind {
            case _ where self.step.isFolded:
                Color.clear
            case .next:
                Circle().fill(.black).overlay {
                    Circle().strokeBorder(.white, lineWidth: 3)
                }.frame(width: 14, height: 14)
            case .off, .offNext:
                Circle().fill(.white).padding(3).background(self.color, in: Circle()).frame(width: 14, height: 14)
            default:
                Circle().fill(self.isPassed ? Color(white: 0.45) : self.color).frame(width: 9, height: 9)
            }
        }.frame(width: Self.rail, height: 14).accessibilityHidden(true)
    }
    /// The part of the train's line next to this, gray where they have been. It starts and ends at a dot.
    private var track: some View {
        VStack(spacing: 0) {
            (self.isFirst && !self.step.isFolded ? .clear : self.isPassed || self.step.kind == .next ? Color(white: 0.45) : self.color)
            (self.isLast ? .clear : self.isPassed ? Color(white: 0.45) : self.color)
        }.frame(width: 4).frame(width: Self.rail).accessibilityHidden(true)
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
