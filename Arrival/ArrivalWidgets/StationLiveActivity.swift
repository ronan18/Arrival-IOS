//
//  StationLiveActivity.swift
//  ArrivalWidgets
//

import ActivityKit
import ArrivalLive
import SwiftUI
import WidgetKit

struct StationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StationAttributes.self) {context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(context.attributes.name).font(.headline).lineLimit(1)
                    Spacer()
                    if let filter = context.attributes.filter {
                        Text(filter).font(.caption).lineLimit(1).opacity(0.8)
                    }
                }
                StationTrains(trains: context.trains)
            }.padding().activityBackgroundTint(Color.black.opacity(0.75)).activitySystemActionForegroundColor(.white).foregroundColor(.white).widgetURL(LiveLink.station(context.attributes.station, to: context.attributes.to))
        } dynamicIsland: {context in
            let next = context.trains.first
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.name).font(.headline).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, IslandInset.side).padding(.top, IslandInset.top)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let filter = context.attributes.filter {
                        Text(filter).font(.caption).lineLimit(1).minimumScaleFactor(0.7).padding(.trailing, IslandInset.side).padding(.top, IslandInset.top)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    StationTrains(trains: context.trains).padding(.horizontal, IslandInset.side).padding(.bottom, IslandInset.bottom)
                }
            } compactLeading: {
                Image(systemName: "tram.fill").foregroundColor(Color(line: next?.color))
            } compactTrailing: {
                if let next = next {
                    Countdown(next.departs).foregroundColor(Color(line: next.color))
                }
            } minimal: {
                Image(systemName: "tram.fill").foregroundColor(Color(line: next?.color))
            }.widgetURL(LiveLink.station(context.attributes.station, to: context.attributes.to))
        }
    }
}

private extension ActivityViewContext<StationAttributes> {
    /// Trains that have left are gone even when there haven't been any updates.
    var trains: ArraySlice<LiveStationStatus.Train> {
        return self.state.upcoming(at: Int(Date.now.timeIntervalSince1970)).prefix(LiveStationStatus.shown)
    }
}

private struct StationTrains: View {
    let trains: ArraySlice<LiveStationStatus.Train>
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if (self.trains.isEmpty) {
                Text("Open Arrival for the next trains").font(.subheadline)
            }
            ForEach(Array(self.trains.enumerated()), id: \.offset) {_, train in
                HStack {
                    RoundedRectangle(cornerRadius: 3).frame(width: 6, height: 20).foregroundColor(Color(line: train.color)).accessibilityHidden(true)
                    Text(train.destination).font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    if (train.isLive) {
                        Image(systemName: "wifi").font(.caption2).opacity(0.8).accessibilityLabel("live")
                    }
                    Countdown(train.departs).font(.subheadline.bold()).multilineTextAlignment(.trailing).frame(width: 70, alignment: .trailing)
                }
            }
        }
    }
}
