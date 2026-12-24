//
//  SiriViews.swift
//  Arrival
//

import AppIntents
import ArrivalCore
import SwiftUI

// Shown along with what Siri says. These can't use AppState, because the app may not be open.

struct SiriTrainsView: View {
    let station: String
    let departures: [Departure]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(self.station).font(.headline)
            ForEach(self.departures) {departure in
                SiriTrainRow(destination: departure.destination, routeColor: departure.routeColor, time: departure.time, isLive: departure.isLive)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
    }
}

/// These stay on screen without being updated, so they have times rather than a number of minutes.
struct SiriTrainRow: View {
    let destination: String
    let routeColor: String?
    let time: Date
    let isLive: Bool
    var body: some View {
        HStack {
            RoundedRectangle(cornerRadius: 3).frame(width: 6, height: 28).foregroundColor(Color(bartColor: self.routeColor)).accessibilityHidden(true)
            Text(self.destination).font(.subheadline.bold()).lineLimit(1)
            Spacer()
            if (self.isLive) {
                Image(systemName: "wifi").font(.caption2).foregroundColor(.secondary).accessibilityLabel("live")
            }
            Text(self.time.bayTime).font(.subheadline).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
}

struct SiriTripView: View {
    let journeys: [Journey]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let first = self.journeys.first {
                Text("\(first.from) to \(first.to)").font(.headline)
            }
            ForEach(self.journeys) {journey in
                HStack {
                    RoundedRectangle(cornerRadius: 3).frame(width: 6, height: 34).foregroundColor(Color(bartColor: journey.routeColor)).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text("\(journey.destination) train").font(.subheadline.bold()).lineLimit(1)
                        Text(journey.changes.isEmpty ? "No changes" : "Change at \(journey.changes.joined(separator: ", "))").font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text("\(journey.departs.bayTime) – \(journey.arrives.bayTime)").font(.subheadline).monospacedDigit().lineLimit(1)
                }.accessibilityElement(children: .combine)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
    }
}

struct SiriAlertsView: View {
    let alerts: [BARTAlert]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if (self.alerts.isEmpty) {
                Label("No Delays Reported", systemImage: "clock.badge.checkmark.fill").font(.headline)
            }
            ForEach(self.alerts) {alert in
                VStack(alignment: .leading, spacing: 4) {
                    if let title = alert.title {
                        Text(title).font(.headline)
                    }
                    Text(alert.text).font(.subheadline)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
    }
}

/// How a train looks in Siri AI's answers.
@available(iOS 27.3, macOS 27.3, *)
extension TrainEntity: SnippetRepresentableEntity {
    static var snippet: some EntitySnippetContent<Self> {
        CardSnippet(supportedFamilies: [.compact, .standard]) {train, _ in
            SiriTrainRow(destination: train.destination, routeColor: train.routeColor, time: train.departs, isLive: train.isLive)
        }
    }
}

extension View {
    /// Tells Siri which station this shows, so people can ask about "this station".
    @ViewBuilder
    func siriStation(_ id: String?) -> some View {
        if #available(iOS 27.0, macOS 27.0, *) {
            self.appEntityIdentifier(id.map({ EntityIdentifier(for: StationEntity.self, identifier: $0) }))
        } else {
            self
        }
    }
    /// Tells Siri which train this shows, so people can ask about "this train".
    @ViewBuilder
    func siriTrain(_ stopTimeId: String?, on day: Date?) -> some View {
        if #available(iOS 27.0, macOS 27.0, *) {
            self.appEntityIdentifier(stopTimeId.map({ EntityIdentifier(for: TrainEntity.self, identifier: ArrivalDataManager.departureId($0, on: day ?? .now)) }))
        } else {
            self
        }
    }
    @ViewBuilder
    func siriAlert(_ id: String) -> some View {
        if #available(iOS 27.0, macOS 27.0, *) {
            self.appEntityIdentifier(EntityIdentifier(for: AlertEntity.self, identifier: id))
        } else {
            self
        }
    }
}
