//
//  Cards.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import SwiftUI

/// A train at a station. The next one of its column stands out.
struct TrainCard: View {
    let arrival: Arrival
    let train: Train
    var isNext = false
    var isSelected = false
    @Environment(TransitService.self) private var service
    @AppStorage(TimeSettings.key) private var showsClock = false
    
    /// Its line, and the time in the way it isn't shown at the end of the card.
    private func details(doors: Bool) -> String {
        let realtime = self.service.realtime
        let departure = self.arrival.departure(with: realtime)
        var details: [String] = []
        if let line = ArrivalDataManager.shared.lineName(of: self.arrival) {
            details.append("\(line.capitalized) line")
        }
        let other = TimeLabel.text(departure, now: self.service.now, showsClock: !self.showsClock)
        if (other != TimeLabel.text(departure, now: self.service.now, showsClock: self.showsClock)) {
            details.append(other)
        }
        if doors, let type = self.arrival.update(in: realtime)?.trainType, type != .unknown {
            details.append(type == .threeDoor ? "3 doors" : "2 doors")
        }
        return details.joined(separator: ", ")
    }
    var body: some View {
        let realtime = self.service.realtime
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(self.train.direction).font(self.isNext ? .title2.weight(.semibold) : .headline).lineLimit(1).help(self.train.direction)
                HStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        Text(self.details(doors: true))
                        Text(self.details(doors: false))
                    }.lineLimit(1)
                    if (self.arrival.update(in: realtime) != nil) {
                        LiveBadge()
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            TimeLabel(date: self.arrival.departure(with: realtime), delay: self.arrival.departureDelay(with: realtime), showsClock: self.showsClock, font: self.isNext ? .largeTitle.bold() : .title3.bold()).fixedSize().contentShape(Rectangle()).onTapGesture {
                self.showsClock.toggle()
            }.help(self.showsClock ? "Click to show minutes" : "Click to show clock times")
        }.monospacedDigit().padding(.leading, 24).padding(.trailing, 16).padding(.vertical, self.isNext ? 16 : 9).foregroundStyle(Color("TextColor")).card(line: Color(bartColor: ArrivalDataManager.shared.lineColor(of: self.arrival))).overlay {
            if (self.isSelected) {
                ArrivalShape.card.strokeBorder(Color.accentColor, lineWidth: 3)
            }
        }.accessibilityElement(children: .combine).accessibilityLabel(TripExport(self.arrival, realtime: realtime, name: self.service.name).text).accessibilityValue(ArrivalDataManager.shared.lineName(of: self.arrival).map({ "\($0) line" }) ?? "")
    }
}

/// A trip, like the iPhone app's card at a size for the Mac.
struct TripCard: View {
    let arrival: Arrival
    var isSelected = false
    @Environment(TransitService.self) private var service
    @AppStorage(TimeSettings.key) private var showsClock = false
    
    private var line: String? {
        return ArrivalDataManager.shared.lineColor(of: self.arrival)
    }
    private var destination: String {
        switch self.arrival.type {
        case .train(let train):
            return train.direction
        case .tripPlan(let trip):
            return self.trainName ?? self.service.name(trip.connections.first?.endStation)
        }
    }
    @State private var trainName: String? = nil
    
    /// - Parameters: which of the less important columns to show.
    private func row(doors: Bool, length: Bool) -> some View {
        let realtime = self.service.realtime
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("direction").font(.caption)
                    if (self.arrival.update(in: realtime) != nil) {
                        LiveBadge()
                    }
                }.foregroundStyle(.secondary)
                Text(self.destination).font(.headline).lineLimit(1).help(self.destination)
                if case .tripPlan(let trip) = self.arrival.type, !trip.changes.isEmpty {
                    let changes = trip.changes.map(self.service.name).joined(separator: " and ")
                    Label("change at \(changes)", systemImage: "arrow.triangle.swap").font(.caption).foregroundStyle(.secondary).lineLimit(1).help("Change trains at \(changes)")
                }
            }.frame(minWidth: 0, idealWidth: 120, maxWidth: .infinity, alignment: .leading) // The same for every name, so that all cards drop columns together
            if doors, let type = self.arrival.update(in: realtime)?.trainType, type != .unknown {
                self.column("doors") {
                    Text(type == .threeDoor ? "3" : "2").font(.headline)
                }.help("Doors on each side of a car")
            }
            self.column("departs", width: 84) {
                TimeLabel(date: self.arrival.departure(with: realtime), delay: self.arrival.departureDelay(with: realtime), showsClock: self.showsClock)
            }.contentShape(Rectangle()).onTapGesture {
                self.showsClock.toggle()
            }.help(self.showsClock ? "Click to show minutes" : "Click to show clock times")
            if case .tripPlan(let trip) = self.arrival.type, let arrives = self.arrival.arrival(with: realtime) {
                self.column("arrives", width: 96) {
                    TimeLabel(date: arrives, delay: trip.connections.last.map({ arrives.timeIntervalSince($0.endTime) }), showsClock: true)
                }
                if (length) {
                    self.column("trip", width: 52) {
                        Text("\(max(1, Int(arrives.timeIntervalSince(self.arrival.departure(with: realtime)) / 60))) min").font(.headline)
                    }
                }
            }
        }
    }
    var body: some View {
        let realtime = self.service.realtime
        ViewThatFits(in: .horizontal) {
            self.row(doors: true, length: true)
            self.row(doors: false, length: true)
            self.row(doors: false, length: false)
        }.monospacedDigit().padding(.leading, 24).padding(.trailing, 14).padding(.vertical, 9).foregroundStyle(Color("TextColor")).card(line: Color(bartColor: self.line)).overlay {
            if (self.isSelected) {
                ArrivalShape.card.strokeBorder(Color.accentColor, lineWidth: 3)
            }
        }.accessibilityElement(children: .combine).accessibilityLabel(TripExport(self.arrival, realtime: realtime, name: self.service.name).text).accessibilityValue(ArrivalDataManager.shared.lineName(of: self.arrival).map({ "\($0) line" }) ?? "").task(id: self.arrival.id) {
            guard case .tripPlan(let trip) = self.arrival.type, let id = trip.connections.first?.tripId else {
                return
            }
            self.trainName = await ArrivalDataManager.shared.trip(tripId: id)?.destination
        }
    }
    /// - Parameter width: at least this, so that the columns of all cards line up.
    private func column<Content: View>(_ title: String, width: CGFloat? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }.fixedSize().frame(minWidth: width, alignment: .trailing)
    }
}

enum TimeSettings {
    static let key = "showsClockTimes"
}

/// Minutes from now or a time, in red with how late it is.
struct TimeLabel: View {
    let date: Date
    var delay: TimeInterval? = nil
    var showsClock = false
    var font = Font.headline
    @Environment(TransitService.self) private var service
    
    static func text(_ date: Date, now: Date, showsClock: Bool) -> String {
        let left = date.timeIntervalSince(now)
        // Far away, such as the first train of the morning, a time is easier to read than hundreds of minutes
        guard !showsClock, left < 100 * 60 else {
            return date.formatted(.bay)
        }
        return left < 60 ? "now" : "\(Int(left / 60)) min"
    }
    var body: some View {
        let late = Lateness.minutes(self.delay)
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(Self.text(self.date, now: self.service.now, showsClock: self.showsClock)).font(self.font)
            if let late = late {
                Text("(+\(late))").font(.caption.bold()).accessibilityLabel("\(late) min late")
            }
        }.foregroundStyle(late == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color("Late"))).lineLimit(1)
    }
}

/// Marks a time that includes what BART says about the train: live, or saved from earlier.
struct LiveBadge: View {
    @Environment(TransitService.self) private var service
    var body: some View {
        let isLive = self.service.source == .live
        Image(systemName: isLive ? "wifi" : "clock.arrow.circlepath").font(.system(size: 9)).accessibilityLabel(isLive ? "live" : "saved").help(isLive ? "BART's live prediction" : "BART's last saved prediction")
    }
}

/// Where the cards will be, while they load.
struct CardSkeleton: View {
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("direction").font(.caption)
                Text("SFO Airport").font(.headline)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("departs").font(.caption)
                Text("10 min").font(.headline)
            }
        }.redacted(reason: .placeholder).padding(.leading, 24).padding(.trailing, 14).padding(.vertical, 9).card(line: .gray).accessibilityHidden(true)
    }
}
