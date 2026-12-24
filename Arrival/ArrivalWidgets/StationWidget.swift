//
//  StationWidget.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

/// The next trains at a station: the one someone picks, or else the one they are likely to need.
struct StationWidget: Widget {
    private static let name = "Your Station"
    private static let description = "The next trains at a station you choose, or where you usually get on."
    private static var families: [WidgetFamily] {
        #if os(macOS)
        return [.systemSmall, .systemMedium]
        #else
        return [.systemSmall, .systemMedium, .accessoryRectangular]
        #endif
    }
    
    var body: some WidgetConfiguration {
        // Widgets with something to pick are new in iOS 17
        if #available(iOS 17.0, *) {
            return AppIntentConfiguration(kind: WidgetKind.station, intent: StationWidgetIntent.self, provider: StationProvider()) {entry in
                StationWidgetView(entry: entry)
            }.configurationDisplayName(Self.name).description(Self.description).supportedFamilies(Self.families)
        } else {
            return StaticConfiguration(kind: WidgetKind.station, provider: SnapshotProvider()) {entry in
                StationWidgetView(entry: entry)
            }.configurationDisplayName(Self.name).description(Self.description).supportedFamilies(Self.families)
        }
    }
}

struct StationWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: SnapshotEntry
    /// Only for drawing it outside of a widget.
    var shownFamily: WidgetFamily? = nil
    private var family: WidgetFamily {
        return self.shownFamily ?? self.environmentFamily
    }
    /// Whether it's on the Lock Screen, which Macs don't have widgets on.
    private var isAccessory: Bool {
        #if os(macOS)
        return false
        #else
        return self.family == .accessoryRectangular
        #endif
    }
    var body: some View {
        let trains = self.entry.snapshot?.trains(at: self.entry.date) ?? []
        Group {
            if (self.isAccessory) {
                self.list(trains.prefix(2)).accessoryBackground()
            } else {
                self.list(trains.prefix(self.family == .systemSmall ? 3 : 4)).widgetBackground()
            }
        }.widgetURL(self.entry.snapshot?.station.map({ LiveLink.station($0.id, to: nil, tapped: [.widgetStation]) }))
    }
    @ViewBuilder private func list(_ trains: ArraySlice<WidgetSnapshot.Train>) -> some View {
        let isAccessory = self.isAccessory
        if let station = self.entry.snapshot?.station {
            VStack(alignment: .leading, spacing: isAccessory ? 1 : 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(station.name).font(isAccessory ? .caption.bold() : .headline).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable().privacySensitive()
                    if let direction = station.direction, self.family == .systemMedium {
                        Spacer()
                        Text(direction).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let direction = station.direction, self.family == .systemSmall {
                    Text(direction).font(.caption).foregroundStyle(.secondary).padding(.top, -6)
                }
                if (trains.isEmpty) {
                    Text("Open Arrival for the next trains").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(trains.enumerated()), id: \.offset) {_, train in
                    HStack(spacing: 6) {
                        if (!isAccessory) {
                            LineBar(color: train.color).frame(height: 18)
                        }
                        Text(train.destination).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 2)
                        WidgetTime(time: train.departs, entry: self.entry).fontWeight(.bold).lineLimit(1).layoutPriority(1)
                    }.font(self.family == .systemMedium ? .subheadline : .caption)
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            WidgetHint(isNew: true)
        }
    }
}
