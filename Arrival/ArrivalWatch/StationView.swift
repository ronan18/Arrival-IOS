//
//  StationView.swift
//  ArrivalWatch
//

import ArrivalLive
import SwiftUI

/// The next trains at the closest station, or another one.
struct StationView: View {
    @EnvironmentObject private var model: WatchModel
    @State private var isChoosing = false
    var body: some View {
        Group {
            if let station = self.model.station {
                Ticking {date in
                    // A list has so much space around everything that hardly one train fits
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(station.name).font(.title3.weight(.bold)).lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                            self.trains(at: date)
                        }.padding(.horizontal, 4)
                    }
                }
            } else if (self.model.stations.isEmpty) {
                WatchHint(symbol: "iphone", title: "Open Arrival on your iPhone", text: "Your stations show up here after that.")
            } else {
                VStack(spacing: 10) {
                    WatchHint(symbol: "location.slash", title: self.model.isLocationDenied ? "Location is off" : "Finding your station", text: nil)
                    Button("Choose a station") {
                        self.isChoosing = true
                    }
                }
            }
        }.toolbar {
            if (self.model.station != nil) {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: {
                        self.isChoosing = true
                    }) {
                        // Shows whether this is the closest one
                        Image(systemName: self.model.chosen == nil ? "location.fill" : "mappin")
                    }.accessibilityLabel("Choose another station")
                }
            }
        }.sheet(isPresented: self.$isChoosing) {
            StationPicker()
        }
    }
    @ViewBuilder
    private func trains(at date: Date) -> some View {
        let now = Int(date.timeIntervalSince1970)
        if let board = self.model.board {
            let directions = board.directions(at: now)
            if (directions.isEmpty) {
                Text("No trains for now").foregroundStyle(.secondary)
            }
            ForEach(directions, id: \.self) {direction in
                VStack(alignment: .leading, spacing: 6) {
                    Text(direction == .north ? "Northbound" : "Southbound").font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    ForEach(StationLine.all(board.status(direction).upcoming(at: now))) {line in
                        StationLineView(line: line, isLive: board.isLive(at: now), date: date)
                    }
                }
            }
            if let age = WatchWords.age(Double(board.made), at: date) {
                Text(age).font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            HStack {
                ProgressView().frame(width: 24)
                Text("Finding trains").foregroundStyle(.secondary)
            }
        }
    }
}

/// The next trains to the same place, together like on the signs in the station. There isn't room for one row each.
private struct StationLine: Identifiable {
    let id: String
    let destination: String
    let color: String?
    var trains: [LiveStationStatus.Train]
    /// In the order of their first trains.
    static func all(_ trains: [LiveStationStatus.Train]) -> [StationLine] {
        var found: [StationLine] = []
        for train in trains {
            let id = "\(train.destination) \(train.color ?? "")"
            if let index = found.firstIndex(where: { $0.id == id }) {
                found[index].trains.append(train)
            } else {
                found.append(StationLine(id: id, destination: train.destination, color: train.color, trains: [train]))
            }
        }
        return found
    }
}

private struct StationLineView: View {
    let line: StationLine
    let isLive: Bool
    let date: Date
    private var first: LiveStationStatus.Train {
        return self.line.trains[0]
    }
    var body: some View {
        let late = LateMinutes.of(self.first.late)
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color(line: self.line.color)).frame(width: 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(self.line.destination).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    HStack(alignment: .lastTextBaseline, spacing: 3) {
                        WatchMinutes(time: self.first.departs, date: self.date, font: .system(.title3, design: .rounded, weight: .bold))
                        if let late = late {
                            LateMinutes(minutes: late)
                        }
                    }.foregroundStyle(late == nil ? .white : LateMinutes.color)
                    if (self.isLive && self.first.isLive) {
                        Image(systemName: "wifi").font(.footnote).imageScale(.small).foregroundStyle(.secondary).accessibilityLabel("live")
                    }
                    Spacer(minLength: 0)
                    if (!self.later.isEmpty) {
                        Text(self.later).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).accessibilityLabel("then \(self.later)")
                    }
                }
            }
        }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }
    /// Two more, such as "26, 45".
    private var later: String {
        return self.line.trains.dropFirst().prefix(2).map({ WatchWords.until($0.departs, at: self.date).replacingOccurrences(of: " min", with: "") }).joined(separator: ", ")
    }
}

struct StationPicker: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Button(action: {
                self.model.choose(nil)
                self.dismiss()
            }) {
                Label("Closest", systemImage: self.model.chosen == nil ? "checkmark" : "location.fill")
            }
            ForEach(self.model.stationsToChoose) {station in
                Button(action: {
                    self.model.choose(station)
                    self.dismiss()
                }) {
                    HStack {
                        Text(station.name)
                        Spacer(minLength: 0)
                        if (station.id == self.model.chosen) {
                            Image(systemName: "checkmark").accessibilityLabel("chosen")
                        }
                    }
                }
            }
        }.navigationTitle("Station")
    }
}

struct WatchHint: View {
    let symbol: String
    let title: String
    let text: String?
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: self.symbol).font(.title2).foregroundStyle(.blue).accessibilityHidden(true)
            Text(self.title).font(.headline)
            if let text = self.text {
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        }.multilineTextAlignment(.center)
    }
}
