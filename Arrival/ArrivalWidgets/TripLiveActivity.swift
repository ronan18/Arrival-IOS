//
//  TripLiveActivity.swift
//  ArrivalWidgets
//

import ActivityKit
import ArrivalLive
import SwiftUI
import WidgetKit

struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripAttributes.self) {context in
            let moment = TripMoment(context)
            TripLockScreen(moment: moment).padding().activityBackgroundTint(moment.isLit ? moment.lineColor : Color.black.opacity(0.75)).activitySystemActionForegroundColor(moment.textColor).foregroundColor(moment.textColor).widgetURL(LiveLink.trip)
        } dynamicIsland: {context in
            let moment = TripMoment(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // Next to the camera there is only room for a few words. The station gets a line of its own
                    Label(moment.lead, systemImage: moment.symbol).font(.subheadline.bold()).foregroundColor(moment.tint).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, IslandInset.side).padding(.top, IslandInset.top)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TripCountdown(moment: moment).padding(.trailing, IslandInset.side).padding(.top, IslandInset.top)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(moment.place).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        TripFooter(moment: moment)
                        TripDestination(moment: moment)
                    }.padding(.horizontal, IslandInset.side).padding(.bottom, IslandInset.bottom)
                }
            } compactLeading: {
                Image(systemName: moment.symbol).foregroundColor(moment.tint)
            } compactTrailing: {
                if let target = moment.target {
                    Countdown(target).foregroundColor(moment.tint)
                }
            } minimal: {
                Image(systemName: moment.symbol).foregroundColor(moment.tint)
            }.widgetURL(LiveLink.trip)
        }
    }
}

/// A trip's status in words.
struct TripMoment {
    let attributes: TripAttributes
    let status: LiveTripStatus
    let isStale: Bool
    
    init(_ context: ActivityViewContext<TripAttributes>) {
        self.attributes = context.attributes
        self.status = context.state
        self.isStale = context.isStale
    }
    private var leg: TripAttributes.Leg? {
        // Someone can be on another train than when this started. Older servers don't say which
        if let destination = self.status.destination {
            return TripAttributes.Leg(destination: destination, color: self.status.color, from: self.status.from ?? "", to: self.status.to ?? "")
        }
        return self.attributes.leg(of: self.status)
    }
    /// Whether to ask if they got on.
    var isAsking: Bool {
        return self.status.isUnsure == true && self.status.problem == nil
    }
    /// Whether to offer saying that they're on the train that is about to leave.
    var isBoarding: Bool {
        return self.status.isBoarding == true && !self.isRiding && self.status.problem == nil
    }
    /// Whether the stop to get off at is next, which fills the Lock Screen with the line's color. The same rule as in the app,
    /// also when there's a problem.
    var isLit: Bool {
        return self.status.phase == .riding && self.status.stopsLeft <= 1
    }
    /// What can be read on the line's color.
    var textColor: Color {
        return self.isLit ? self.onLineColor : .white
    }
    /// Black or white, whichever is easier to see on the line's color.
    var onLineColor: Color {
        guard let value = self.leg?.color.flatMap({ UInt32($0, radix: 16) }) else {
            return .black
        }
        return 0.299 * Double(value >> 16 & 0xFF) + 0.587 * Double(value >> 8 & 0xFF) + 0.114 * Double(value & 0xFF) > 150 ? .black : .white
    }
    /// Without updates, a train that should have left by now probably has.
    var isRiding: Bool {
        return self.status.phase == .riding || (self.isStale && self.status.phase != .arrived && Date.now.timeIntervalSince1970 > Double(self.status.departs))
    }
    var symbol: String {
        if (self.status.problem != nil) {
            return "exclamationmark.triangle.fill"
        }
        switch self.status.phase {
        case .arrived:
            return "flag.checkered"
        case .changing where !self.isRiding:
            return "arrow.triangle.swap"
        default:
            return "tram.fill"
        }
    }
    var lineColor: Color {
        return Color(line: self.leg?.color)
    }
    var tint: Color {
        return self.status.problem != nil ? .yellow : self.lineColor
    }
    /// What to do, in the same words as in the app.
    var title: String {
        if (self.isLit) {
            return "Get off at the next stop"
        }
        return self.lead == "Change to" ? "Change to the \(self.place)" : "\(self.lead) \(self.place)"
    }
    /// What to do, without where.
    var lead: String {
        return self.status.phase == .arrived ? "You're at" : self.isRiding ? (self.status.stopsLeft <= 1 ? "Next stop" : "Get off at") : self.status.phase == .changing ? "Change to" : "Take the"
    }
    var place: String {
        if (self.status.phase == .arrived) {
            return self.attributes.destination
        }
        return self.isRiding ? self.leg?.to ?? "" : "\(self.leg?.destination ?? "") train"
    }
    var detail: String {
        switch self.status.problem {
        case .canceled:
            return "This train was canceled"
        case .skipped:
            return "Skipping a stop you need"
        case .missed:
            return "You may miss your next train"
        case nil:
            break
        }
        if (self.isStale && self.status.phase != .arrived) {
            return "Open Arrival for the latest times"
        }
        switch self.status.phase {
        case .waiting, .changing:
            var parts = [self.leg?.from ?? ""]
            if let place = self.status.connection?.place ?? self.status.platform.map({ "platform \($0)" }) {
                parts.append(place)
            }
            return parts.joined(separator: ", ")
        case .riding:
            guard self.status.stopsLeft <= 1 else {
                return "\(self.status.stopsLeft) stops, next is \(self.status.nextStop ?? "")"
            }
            // Where to go once they're off
            let next: [String?] = self.status.connection.map({ $0.isTight ? ["change quickly", $0.place] : ["then change", $0.place] }) ?? []
            return ([self.leg?.to] + next).compactMap({ $0 }).joined(separator: ", ")
        case .arrived:
            return "Your trip is over"
        }
    }
    /// How many minutes late what the countdown is to is. Old news and trains that won't come aren't just late.
    var late: Int? {
        return self.isStale || self.status.problem != nil || self.status.phase == .arrived ? nil : LateMinutes.of(self.status.late)
    }
    /// How many minutes late the trip is over.
    var finishesLate: Int? {
        return self.isStale || self.status.problem != nil ? nil : LateMinutes.of(self.status.finishesLate)
    }
    /// For a time, red if it's late. That can't be read on every line's color, which only the Lock Screen is filled with.
    func timeColor(late: Int?, isOnLine: Bool) -> Color {
        return self.isLit && isOnLine ? self.textColor : late == nil ? .white : LateMinutes.color
    }
    /// What the countdown is to.
    var target: Int? {
        return self.status.phase == .arrived ? nil : self.isRiding ? self.status.arrives : self.status.departs
    }
    var caption: String {
        let isNow = Double(self.target ?? 0) - Date.now.timeIntervalSince1970 < 60
        return (self.isRiding ? "arrives" : "leaves") + (isNow ? "" : " in")
    }
}

private struct TripCountdown: View {
    let moment: TripMoment
    var isOnLine = false
    var body: some View {
        if let target = self.moment.target {
            VStack(alignment: .trailing, spacing: 0) {
                Text(self.moment.caption).font(.caption2).opacity(0.8)
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Countdown(target).font(.title2.bold()).fixedSize()
                    if let late = self.moment.late {
                        LateMinutes(minutes: late)
                    }
                }.foregroundColor(self.moment.timeColor(late: self.moment.late, isOnLine: self.isOnLine))
            }
        }
    }
}

/// How far the train is, with a dot for every stop on the way. The ones still to come are fainter. The bar fills with time, so the dots are as far apart as the
/// ride between their stops is long.
private struct TripProgress: View {
    let moment: TripMoment
    var isOnLine = false
    private static let dot: CGFloat = 4
    private static let lastDot: CGFloat = 7
    private var isFilled: Bool {
        return self.moment.isLit && self.isOnLine
    }
    private func dotColor(isPassed: Bool) -> Color {
        guard isPassed else {
            return (self.isFilled ? self.moment.textColor : .white).opacity(0.6)
        }
        return self.isFilled ? self.moment.lineColor : self.moment.status.problem != nil ? .black : self.moment.onLineColor
    }
    /// Where the stops are, from 0 to 1.
    private var places: [Double] {
        let status = self.moment.status
        return (status.between ?? []).map({ Double($0 - status.departs) / Double(status.arrives - status.departs) })
    }
    var body: some View {
        let status = self.moment.status
        ProgressView(timerInterval: Date(timeIntervalSince1970: TimeInterval(status.departs))...Date(timeIntervalSince1970: TimeInterval(status.arrives)), countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() }).tint(self.isFilled ? self.moment.textColor : self.moment.tint).overlay {
            GeometryReader {bar in
                ForEach(Array(self.places.enumerated()), id: \.offset) {index, place in
                    Circle().fill(self.dotColor(isPassed: index < status.passed)).frame(width: Self.dot, height: Self.dot).position(x: bar.size.width * place, y: bar.size.height / 2)
                }
                // Where to get off. A little bigger, or it would only look like the end of the bar
                Circle().fill(self.isFilled ? self.moment.textColor : .white).frame(width: Self.lastDot, height: Self.lastDot).position(x: bar.size.width - Self.lastDot / 2, y: bar.size.height / 2)
            }.accessibilityHidden(true)
        }
    }
}

private struct TripFooter: View {
    let moment: TripMoment
    var isOnLine = false
    private var status: LiveTripStatus {
        return self.moment.status
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if #available(iOS 17.0, *), self.moment.isAsking {
                HStack {
                    Text("Did you get on?").font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer()
                    Button("Yes", intent: TripAnswer(isOnTrain: true))
                    Button("Missed it", intent: TripAnswer(isOnTrain: false))
                }.font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(.white)
            } else {
                HStack {
                    Text(self.moment.detail).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                    if #available(iOS 17.0, *), self.moment.isBoarding {
                        Spacer()
                        Button("I'm on", intent: TripAnswer(isOnTrain: true)).font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(.white)
                    }
                }
            }
            if (self.moment.isRiding && self.status.departs < self.status.arrives) {
                TripProgress(moment: self.moment, isOnLine: self.isOnLine)
            }
        }
    }
}

/// Where the trip goes, and when it gets there.
private struct TripDestination: View {
    let moment: TripMoment
    var isOnLine = false
    private var status: LiveTripStatus {
        return self.moment.status
    }
    var body: some View {
        if (self.status.phase != .arrived) {
            HStack {
                Text(self.moment.attributes.destination).lineLimit(1)
                Spacer()
                if (self.status.isLive && !self.moment.isStale) {
                    Image(systemName: "wifi").accessibilityLabel("live")
                }
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text("arrives")
                    HStack(alignment: .lastTextBaseline, spacing: 3) {
                        Text(Countdown.clock(Date(timeIntervalSince1970: TimeInterval(self.status.finishes)))).monospacedDigit()
                        if let late = self.moment.finishesLate {
                            LateMinutes(minutes: late)
                        }
                    }.foregroundColor(self.moment.timeColor(late: self.moment.finishesLate, isOnLine: self.isOnLine))
                }.fixedSize()
            }.font(.caption).opacity(self.moment.finishesLate == nil ? 0.8 : 1)
        }
    }
}

private struct TripLockScreen: View {
    let moment: TripMoment
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TripDestination(moment: self.moment, isOnLine: true)
            HStack(alignment: .center) {
                Image(systemName: self.moment.symbol).foregroundColor(self.moment.isLit ? self.moment.textColor : self.moment.tint).accessibilityHidden(true)
                Text(self.moment.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                Spacer()
                TripCountdown(moment: self.moment, isOnLine: true)
            }
            TripFooter(moment: self.moment, isOnLine: true)
        }
    }
}
