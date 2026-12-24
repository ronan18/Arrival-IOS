//
//  TripsAheadWidget.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

/// The trips someone is likely to take over the next few days, and what could get in their way.
struct TripsAheadWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.tripsAhead, provider: SnapshotProvider()) {entry in
            TripsAheadView(entry: entry)
        }.configurationDisplayName("Trips Ahead").description("The trips you are likely to take today and in the next few days, with BART's alerts.").supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct TripsAheadView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: SnapshotEntry
    /// Only for drawing it outside of a widget.
    var shownFamily: WidgetFamily? = nil
    private var isLarge: Bool {
        return (self.shownFamily ?? self.environmentFamily) == .systemLarge
    }
    /// By time, unlike in the snapshot, since these are all shown.
    private var trips: [WidgetSnapshot.Trip] {
        return (self.entry.snapshot?.trips(at: self.entry.date) ?? []).sorted(by: { $0.usual < $1.usual })
    }
    var body: some View {
        let alerts = self.entry.snapshot?.alerts(at: self.entry.date) ?? []
        Group {
            if (self.trips.isEmpty) {
                WidgetHint(isNew: self.entry.snapshot == nil)
            } else {
                VStack(alignment: .leading, spacing: self.isLarge ? 12 : 8) {
                    HStack {
                        Text("Trips ahead").font(.caption.bold()).foregroundStyle(.blue).widgetAccentable()
                        Spacer()
                        if (!alerts.isEmpty && !self.isLarge) {
                            Label("\(alerts.count) \(alerts.count == 1 ? "alert" : "alerts")", systemImage: "exclamationmark.triangle.fill").font(.caption.bold()).foregroundStyle(.orange)
                        }
                    }
                    if let alert = alerts.first, self.isLarge {
                        Label(alert, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).lineLimit(3)
                    }
                    ForEach(Array(self.trips.prefix(self.isLarge ? (alerts.isEmpty ? 6 : 5) : 2).enumerated()), id: \.offset) {_, trip in
                        Link(destination: LiveLink.station(trip.from, to: trip.to, tapped: trip.isReturn ? [.widgetAhead, .widgetReturn] : [.widgetAhead])) {
                            // Links are blue otherwise
                            self.row(trip).foregroundStyle(Color.primary)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }.widgetBackground()
    }
    @ViewBuilder private func row(_ trip: WidgetSnapshot.Trip) -> some View {
        if let snapshot = self.entry.snapshot, let next = snapshot.suggested(for: trip, at: self.entry.date).first {
            HStack(spacing: 8) {
                LineBar(color: next.color)
                VStack(alignment: .leading, spacing: 0) {
                    Text(trip.toName).font(.subheadline.bold()).lineLimit(1)
                    Text("from \(trip.fromName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.privacySensitive()
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 0) {
                    WidgetTime(time: next.departs, entry: self.entry).font(.subheadline.bold())
                    Text(WidgetSnapshot.day(of: trip.usual, at: self.entry.date) ?? "arrives \(Countdown.clock(snapshot.time(next.arrives, at: self.entry.date)))").font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
