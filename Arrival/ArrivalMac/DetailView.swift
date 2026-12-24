//
//  DetailView.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

/// A train or trip in its own window.
struct DetailWindow: View {
    let id: String?
    /// Kept here, because it is still worth looking at once the train has left the list.
    @State private var arrival: Arrival? = nil
    @State private var failure: Reminders.Failure? = nil
    @Environment(TransitService.self) private var service
    @Environment(Reminders.self) private var reminders
    
    private var title: String {
        switch self.arrival?.type {
        case .train(let train):
            return train.direction
        case .tripPlan(let trip):
            return "\(self.service.name(trip.connections.first?.startStation)) to \(self.service.name(trip.connections.last?.endStation))"
        case nil:
            return "Details"
        }
    }
    var body: some View {
        Group {
            if let arrival = self.arrival {
                DetailView(arrival: arrival)
            } else {
                ContentUnavailableView("This Train Is Gone", systemImage: "tram")
            }
        }.navigationTitle(self.title).navigationSubtitle(self.service.note ?? "").frame(minWidth: 260, minHeight: 240).toolbar {
            if let arrival = self.arrival {
                Menu {
                    ReminderButton(arrival: arrival, reminders: self.reminders, failure: self.$failure)
                } label: {
                    Label("Reminder", systemImage: self.reminders.reminder(for: arrival) == nil ? "bell" : "bell.fill")
                }.help("Be reminded when to leave")
                ShareLink(item: TripExport(arrival, realtime: self.service.realtime, name: self.service.name).text)
            }
        }.onAppear {
            self.arrival = self.id.flatMap({ self.service.details[$0] })
        }.onChange(of: self.service.now) {
            self.arrival = self.id.flatMap({ self.service.details[$0] }) ?? self.arrival
        }.modifier(ReminderAlert(failure: self.$failure))
    }
}

/// Every stop of a train, or the steps of a trip.
struct DetailView: View {
    let arrival: Arrival
    @Environment(TransitService.self) private var service
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch self.arrival.type {
                case .train(let train):
                    RideStops(ride: .init(trip: train.trip.tripId, day: train.stopTime.serviceDay ?? .now, first: train.stopTime.id, last: nil))
                case .tripPlan(let trip):
                    ForEach(trip.steps) {step in
                        switch step {
                        case .ride(let ride):
                            RideStops(ride: .init(trip: ride.trip, day: ride.serviceDay, first: ride.startStopTime, last: ride.endStopTime))
                        case .tranfer(let transfer):
                            Label(transfer.isConnector ? "change trains at \(self.service.name(transfer.station))" : "wait for \(Int(transfer.duration / 60)) min at \(self.service.name(transfer.station))", systemImage: "arrow.triangle.swap").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
                        }
                    }
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Color("BoardBackground"))
    }
}

/// One train from where someone gets on.
struct RideStops: View {
    struct Ride: Hashable {
        let trip: String
        let day: Date
        let first: String
        /// Nil to go on to the train's last stop.
        let last: String?
    }
    let ride: Ride
    @State private var stops: [StopTime] = []
    @State private var direction = ""
    @State private var route: Route? = nil
    @Environment(TransitService.self) private var service
    
    private func delay(at stop: StopTime) -> TimeInterval {
        let realtime = self.service.realtime
        if let update = Arrival.update(stop.id, on: self.ride.day, in: realtime) {
            return stop.id == self.ride.first ? update.departure : update.arrival
        }
        // BART doesn't predict every stop, but a late train stays late
        return self.stops.reversed().first(where: { $0.stopSequence < stop.stopSequence && Arrival.update($0.id, on: self.ride.day, in: realtime) != nil }).flatMap({ Arrival.update($0.id, on: self.ride.day, in: realtime)?.departure }) ?? 0
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text("direction").font(.caption).foregroundStyle(.secondary)
                Text(self.direction).font(.headline)
                if let line = self.route.flatMap({ ArrivalDataManager.shared.lineName(ofRoute: $0.routeId) }) {
                    Text("\(line) line").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.bottom, 6)
            ForEach(self.stops) {stop in
                let delay = self.delay(at: stop)
                let isEnd = stop.id == self.ride.first || stop.id == self.ride.last
                Divider()
                HStack {
                    Text(self.service.name(stop.stopId)).fontWeight(isEnd ? .semibold : .regular).lineLimit(1).help(self.service.name(stop.stopId))
                    Spacer()
                    TimeLabel(date: Date(bartTime: stop.id == self.ride.first ? stop.departureTime : stop.arrivalTime, on: self.ride.day) + delay, delay: delay, showsClock: true, font: isEnd ? .body.weight(.semibold) : .body)
                }.padding(.vertical, 5).accessibilityElement(children: .combine)
            }
        }.monospacedDigit().padding(.leading, 22).padding(.trailing, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).card(line: Color(bartColor: self.route?.routeColor)).task(id: self.ride) {
            let manager = ArrivalDataManager.shared
            let all = await manager.stopTimes(for: self.ride.trip).sorted(by: { $0.stopSequence < $1.stopSequence })
            let trip = await manager.trip(tripId: self.ride.trip)
            let route = await manager.route(id: trip?.routeId ?? "")
            guard !Task.isCancelled else {
                return
            }
            let first = all.first(where: { $0.id == self.ride.first })?.stopSequence ?? 0
            let last = self.ride.last.flatMap({id in all.first(where: { $0.id == id })?.stopSequence }) ?? .max
            // Trains that turn around at SFO have two stops there in the schedule
            self.stops = all.filter({stop in
                (first...last).contains(stop.stopSequence) && (stop.stopSequence == first || !all.contains(where: { $0.stopId == stop.stopId && $0.stopSequence == stop.stopSequence - 1 }))
            })
            self.direction = trip?.destination ?? ""
            self.route = route
        }
    }
}
