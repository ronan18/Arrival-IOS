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
            TripLockScreen(moment: TripMoment(context)).padding().activityBackgroundTint(Color.black.opacity(0.75)).activitySystemActionForegroundColor(.white).foregroundColor(.white).widgetURL(LiveLink.trip)
        } dynamicIsland: {context in
            let moment = TripMoment(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(moment.title, systemImage: moment.symbol).font(.headline).foregroundColor(moment.tint).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TripCountdown(moment: moment)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TripFooter(moment: moment)
                }
            } compactLeading: {
                Image(systemName: moment.symbol).foregroundColor(moment.tint)
            } compactTrailing: {
                if let target = moment.target {
                    Countdown(target).multilineTextAlignment(.trailing).frame(maxWidth: 48).foregroundColor(moment.tint)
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
        return self.attributes.leg(of: self.status)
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
    var tint: Color {
        return self.status.problem != nil ? .yellow : Color(line: self.leg?.color)
    }
    var title: String {
        if (self.status.phase == .arrived) {
            return "Arrived at \(self.attributes.destination)"
        } else if (self.isRiding) {
            return "Get off at \(self.leg?.to ?? "")"
        }
        return "\(self.leg?.destination ?? "") train"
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
            if let platform = self.status.platform {
                parts.append("platform \(platform)")
            }
            if (self.status.late >= 60) {
                parts.append("\(self.status.late / 60) min late")
            }
            return parts.joined(separator: " · ")
        case .riding:
            return self.status.stopsLeft <= 1 ? "This is the next stop" : "Next stop \(self.status.nextStop ?? "") · \(self.status.stopsLeft) stops left"
        case .arrived:
            return "Your trip is over"
        }
    }
    /// What the countdown is to.
    var target: Int? {
        return self.status.phase == .arrived ? nil : self.isRiding ? self.status.arrives : self.status.departs
    }
    var caption: String {
        return self.isRiding ? "arrives in" : "leaves in"
    }
}

private struct TripCountdown: View {
    let moment: TripMoment
    var body: some View {
        if let target = self.moment.target {
            VStack(alignment: .trailing, spacing: 0) {
                Text(self.moment.caption).font(.caption2).opacity(0.8)
                Countdown(target).font(.title2.bold()).multilineTextAlignment(.trailing).frame(maxWidth: 90, alignment: .trailing)
            }
        }
    }
}

private struct TripFooter: View {
    let moment: TripMoment
    private var status: LiveTripStatus {
        return self.moment.status
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(self.moment.detail).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
            if (self.moment.isRiding && self.status.departs < self.status.arrives) {
                ProgressView(timerInterval: Date(timeIntervalSince1970: TimeInterval(self.status.departs))...Date(timeIntervalSince1970: TimeInterval(self.status.arrives)), countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() }).tint(self.moment.tint)
            }
            if (self.status.phase != .arrived) {
                HStack {
                    Text(self.moment.attributes.destination).lineLimit(1)
                    Spacer()
                    if (self.status.isLive && !self.moment.isStale) {
                        Image(systemName: "wifi").accessibilityLabel("live")
                    }
                    Text(Date(timeIntervalSince1970: TimeInterval(self.status.finishes)), format: Countdown.clock).monospacedDigit()
                }.font(.caption).opacity(0.8)
            }
        }
    }
}

private struct TripLockScreen: View {
    let moment: TripMoment
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Image(systemName: self.moment.symbol).foregroundColor(self.moment.tint).accessibilityHidden(true)
                Text(self.moment.title).font(.headline).lineLimit(2)
                Spacer()
                TripCountdown(moment: self.moment)
            }
            TripFooter(moment: self.moment)
        }
    }
}
