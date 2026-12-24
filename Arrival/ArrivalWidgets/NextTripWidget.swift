//
//  NextTripWidget.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

/// The trip someone is likely to take next, with the trains for it.
struct NextTripWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.nextTrip, provider: SnapshotProvider()) {entry in
            NextTripView(entry: entry)
        }.configurationDisplayName("Next Trip").description("The trip you usually take around this time, and when to leave.").supportedFamilies(Self.families)
    }
    private static var families: [WidgetFamily] {
        #if os(macOS)
        return [.systemSmall, .systemMedium]
        #else
        return [.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular]
        #endif
    }
}

struct NextTripView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: SnapshotEntry
    /// Only for drawing it outside of a widget.
    var shownFamily: WidgetFamily? = nil
    private var family: WidgetFamily {
        return self.shownFamily ?? self.environmentFamily
    }
    private var trip: WidgetSnapshot.Trip? {
        return self.entry.snapshot?.trips(at: self.entry.date).first
    }
    private var journeys: [WidgetSnapshot.Journey] {
        return self.trip.flatMap({ self.entry.snapshot?.suggested(for: $0, at: self.entry.date) }) ?? []
    }
    private func clock(_ time: WidgetSnapshot.Time) -> String {
        return Countdown.clock(self.entry.snapshot?.time(time, at: self.entry.date) ?? time.scheduled)
    }
    private func day(_ trip: WidgetSnapshot.Trip) -> String? {
        return WidgetSnapshot.day(of: trip.usual, at: self.entry.date)
    }
    private func shortDay(_ trip: WidgetSnapshot.Trip) -> String? {
        return WidgetSnapshot.shortDay(of: trip.usual, at: self.entry.date)
    }
    var body: some View {
        Group {
            switch self.family {
            #if !os(macOS)
            case .accessoryInline:
                self.inline
            case .accessoryCircular:
                self.circular.accessoryBackground()
            case .accessoryRectangular:
                self.rectangular.accessoryBackground()
            #endif
            default:
                self.home.widgetBackground()
            }
        }.widgetURL(self.trip.map({ LiveLink.station($0.from, to: $0.to, tapped: $0.isReturn ? [.widgetTrip, .widgetReturn] : [.widgetTrip]) }))
    }
    
    #if !os(macOS)
    @ViewBuilder private var inline: some View {
        if let trip = self.trip, let next = self.journeys.first {
            Text("\(self.shortDay(trip).map({ $0 + " " }) ?? "")\(self.clock(next.departs)) to \(trip.toName)").privacySensitive()
        } else {
            Text("No trips yet")
        }
    }
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: "tram.fill").font(.caption).widgetAccentable()
                if let trip = self.trip, let next = self.journeys.first {
                    Text(self.clock(next.departs)).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.6)
                    Text(self.shortDay(trip) ?? trip.to).font(.caption2).lineLimit(1).minimumScaleFactor(0.6).privacySensitive()
                }
            }.padding(4)
        }
    }
    @ViewBuilder private var rectangular: some View {
        if let trip = self.trip, let next = self.journeys.first {
            VStack(alignment: .leading, spacing: 1) {
                Label("\(trip.fromName) to \(trip.toName)", systemImage: "tram.fill").font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable().privacySensitive()
                HStack(spacing: 4) {
                    if let day = self.day(trip) {
                        Text(day)
                    }
                    WidgetTime(time: next.departs, entry: self.entry)
                }.font(.headline).lineLimit(1)
                Text("arrives \(self.clock(next.arrives))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Choose destinations in Arrival to see trips here").font(.caption)
        }
    }
    #endif
    @ViewBuilder private var home: some View {
        if let trip = self.trip, let next = self.journeys.first {
            let isSmall = self.family == .systemSmall
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(self.day(trip) ?? (trip.isReturn ? "Ride back" : "Next trip")).font(.caption.bold()).foregroundStyle(.blue).widgetAccentable()
                    Text(trip.toName).font(.headline).lineLimit(2).minimumScaleFactor(0.7).privacySensitive()
                    Text("from \(trip.fromName)").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
                    Spacer(minLength: 4)
                    HStack(spacing: 8) {
                        LineBar(color: next.color)
                        VStack(alignment: .leading, spacing: 0) {
                            WidgetTime(time: next.departs, entry: self.entry).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.6)
                            Text(isSmall ? "arrives \(self.clock(next.arrives))" : "\(next.destination) train").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if (!isSmall) {
                    self.table.frame(maxWidth: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            WidgetHint(isNew: self.entry.snapshot == nil)
        }
    }
    /// The next few ways to go, by the clock.
    private var table: some View {
        VStack(spacing: 6) {
            HStack {
                Text("departs")
                Spacer()
                Text("arrives")
            }.font(.caption2).foregroundStyle(.secondary)
            ForEach(Array(self.journeys.prefix(4).enumerated()), id: \.offset) {_, journey in
                HStack(spacing: 6) {
                    LineBar(color: journey.color).frame(height: 16)
                    Text(self.clock(journey.departs)).bold()
                    Spacer(minLength: 2)
                    if (!journey.changes.isEmpty) {
                        Image(systemName: "arrow.triangle.swap").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("change at \(journey.changes.joined(separator: " and "))")
                    }
                    Text(self.clock(journey.arrives)).foregroundStyle(.secondary)
                }.font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
    }
}
