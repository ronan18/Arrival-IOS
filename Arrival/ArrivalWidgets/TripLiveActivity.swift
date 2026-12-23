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
        return self.status.phase == .arrived || self.isRiding ? "\(self.lead) \(self.place)" : self.place
    }
    /// What to do, without where.
    var lead: String {
        return self.status.phase == .arrived ? "Arrived at" : self.isRiding ? (self.status.stopsLeft <= 1 ? "Next stop" : "Get off at") : self.status.phase == .changing ? "Change to" : "Take the"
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
            if let platform = self.status.platform {
                parts.append("platform \(platform)")
            }
            if (self.status.late >= 60) {
                parts.append("\(self.status.late / 60) min late")
            }
            return parts.joined(separator: " · ")
        case .riding:
            return self.status.stopsLeft <= 1 ? "Get off at the next stop" : "Next stop \(self.status.nextStop ?? "") · \(self.status.stopsLeft) stops left"
        case .arrived:
            return "Your trip is over"
        }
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
            if #available(iOS 17.0, *), self.moment.isAsking {
                HStack {
                    Text("Did you get on?").font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer()
                    Button("Yes", intent: TripAnswer(isOnTrain: true))
                    Button("Missed it", intent: TripAnswer(isOnTrain: false))
                }.font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(.white)
            } else {
                Text(self.moment.detail).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
            }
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
