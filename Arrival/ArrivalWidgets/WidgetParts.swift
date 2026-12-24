//
//  WidgetParts.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

// What the Home Screen and Lock Screen widgets have in common.

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// Nil until the app has been opened.
    let snapshot: WidgetSnapshot?
}

/// Plays back what the app left. Widgets are drawn ahead of time, so everything goes by the entry's date, not by now.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        return SnapshotEntry(date: .now, snapshot: .example)
    }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let saved = WidgetSnapshot.saved()
        // The gallery should show what it could look like, even without any habits yet
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview && saved?.trips(at: .now).isEmpty != false ? .example : saved))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Self.timeline(WidgetSnapshot.saved()))
    }
    static func timeline(_ snapshot: WidgetSnapshot?) -> Timeline<SnapshotEntry> {
        guard let snapshot = snapshot else {
            // The app says when there is one
            return Timeline(entries: [SnapshotEntry(date: .now, snapshot: nil)], policy: .never)
        }
        let dates = snapshot.changes(from: .now)
        return Timeline(entries: dates.map({ SnapshotEntry(date: $0, snapshot: snapshot) }), policy: dates.count > 1 ? .atEnd : .never)
    }
}

/// The same for a station that someone can pick.
@available(iOS 17.0, *)
struct StationProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        return SnapshotEntry(date: .now, snapshot: .example)
    }
    func snapshot(for configuration: StationWidgetIntent, in context: Context) async -> SnapshotEntry {
        let saved = configuration.snapshot()
        return SnapshotEntry(date: .now, snapshot: context.isPreview && saved?.trains(at: .now).isEmpty != false ? .example : saved)
    }
    func timeline(for configuration: StationWidgetIntent, in context: Context) async -> Timeline<SnapshotEntry> {
        return SnapshotProvider.timeline(configuration.snapshot())
    }
}

extension WidgetSnapshot {
    /// For the widget gallery.
    static let example: WidgetSnapshot = {
        let now = Date.now
        func time(_ minutes: Double) -> Time {
            return Time(scheduled: now + minutes * 60 + 30, delay: 0, isLive: minutes < 60)
        }
        func trip(_ from: (String, String), _ to: (String, String), in minutes: Double, takes: Double, train: String, color: String) -> Trip {
            let usual = now + minutes * 60
            return Trip(from: from.0, to: to.0, fromName: from.1, toName: to.1, usual: usual, chance: 1, starts: usual - 90 * 60, ends: usual + 45 * 60, journeys: [0, 15, 30, 45].map({
                Journey(departs: time(minutes + $0), arrives: time(minutes + $0 + takes), destination: train, color: color, changes: [])
            }))
        }
        let rockridge = ("ROCK", "Rockridge"), embarcadero = ("EMBR", "Embarcadero")
        return WidgetSnapshot(made: now, trips: [
            trip(rockridge, embarcadero, in: 6, takes: 18, train: "SFO Airport", color: "FFFF33"),
            trip(embarcadero, rockridge, in: 9 * 60, takes: 18, train: "Antioch", color: "FFFF33"),
            trip(rockridge, ("DBRK", "Downtown Berkeley"), in: 26 * 60, takes: 16, train: "Millbrae", color: "FFFF33")
        ], station: Station(id: "MCAR", name: "MacArthur", direction: "Southbound", trains: [
            Train(destination: "SFO Airport", color: "FFFF33", departs: time(4), direction: "Southbound"),
            Train(destination: "Millbrae", color: "FF0000", departs: time(9), direction: "Southbound"),
            Train(destination: "Berryessa", color: "FF9933", departs: time(13), direction: "Southbound"),
            Train(destination: "SFO Airport", color: "FFFF33", departs: time(24), direction: "Southbound")
        ]))
    }()
}

extension View {
    /// iOS 17 wants to know what is behind a widget, so it can take it away on the Lock Screen and in StandBy.
    @ViewBuilder
    func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(.background, for: .widget)
        } else {
            self.padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
        }
    }
    /// The same for the round one on the Lock Screen, which has no room for padding.
    @ViewBuilder
    func accessoryBackground() -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(.clear, for: .widget)
        } else {
            self
        }
    }
}

/// A line's color. BART's own yellow can't be seen on white.
struct LineBar: View {
    @Environment(\.colorScheme) private var scheme
    let color: String?
    var body: some View {
        RoundedRectangle(cornerRadius: 3).fill(self.color == "FFFF33" && self.scheme == .light ? Color(red: 0.93, green: 0.78, blue: 0) : Color(line: self.color)).frame(width: 6).widgetAccentable().accessibilityHidden(true)
    }
}

/// When something leaves: a countdown if that is soon, and otherwise the time.
struct WidgetTime: View {
    let time: WidgetSnapshot.Time
    let entry: SnapshotEntry
    var body: some View {
        if let snapshot = self.entry.snapshot {
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                if (snapshot.isLive(self.time, at: self.entry.date)) {
                    Image(systemName: "wifi").font(.caption2).opacity(0.8).accessibilityLabel("live")
                }
                Countdown(Int(snapshot.time(self.time, at: self.entry.date).timeIntervalSince1970), now: self.entry.date)
                if let late = LateMinutes.of(snapshot.late(self.time, at: self.entry.date).map({ Int($0) })) {
                    LateMinutes(minutes: late).foregroundStyle(.red)
                }
            }
        }
    }
}

/// What to show when there is nothing to recommend.
struct WidgetHint: View {
    let isNew: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "tram.fill").foregroundStyle(.blue).accessibilityHidden(true)
            Text(self.isNew ? "Open Arrival to get started" : "Choose destinations in Arrival, and the trips you usually take show up here").font(.caption).foregroundStyle(.secondary).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
