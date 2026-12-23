//
//  LiveTrips.swift
//  ArrivalCore
//

import Foundation
import ArrivalGTFS
import ArrivalLive

// Turns trips and trains into what Live Activities and the server that updates them use.

public extension ArrivalDataManager {
    /// A trip with every stop on the way. Nil if it isn't in the schedule anymore.
    func livePlan(for trip: TripPlan) async -> LiveTripPlan? {
        var legs: [LiveTripPlan.Leg] = []
        var isConnector = false
        for step in trip.steps {
            switch step {
            case .tranfer(let transfer):
                isConnector = transfer.isConnector
            case .ride(let ride):
                let all = await self.stopTimes(for: ride.trip).sorted(by: { $0.stopSequence < $1.stopSequence })
                guard let first = all.firstIndex(where: { $0.id == ride.startStopTime }), let last = all.firstIndex(where: { $0.id == ride.endStopTime }), first < last, let train = await self.trip(tripId: ride.trip) else {
                    return nil
                }
                let stops = all[first...last].map({stop in
                    LiveTripPlan.Stop(station: stop.stopId, name: self.stations.byStopID(stop.stopId)?.shortName ?? stop.stopId, sequence: stop.stopSequence, arrives: Int(Date(bartTime: stop.arrivalTime, on: ride.serviceDay).timeIntervalSince1970), departs: Int(Date(bartTime: stop.departureTime, on: ride.serviceDay).timeIntervalSince1970), platform: LiveNames.platform(stop.platformId))
                })
                legs.append(.init(trip: ride.trip, day: ride.serviceDay.bartServiceDay, destination: train.destination, color: self.routeColor(id: train.routeId), isConnector: isConnector, stops: stops))
                isConnector = false
            }
        }
        return LiveTripPlan(legs: legs)
    }
    /// What BART is predicting for each train of a trip.
    func liveTrains(for plan: LiveTripPlan) -> [LiveTrain?] {
        return plan.legs.map({leg in
            let day = Date(timeIntervalSince1970: TimeInterval(leg.from.departs))
            guard let isCanceled = self.isCanceled(tripId: leg.trip, on: day) else {
                return nil
            }
            var stops: [String: LiveTrain.Stop] = [:]
            for stop in leg.stops {
                let id = leg.trip + stop.station + String(stop.sequence)
                if let delay = self.delay(of: id, on: day) {
                    stops[stop.station] = .init(arrives: stop.arrives + Int(delay.arrival), departs: stop.departs + Int(delay.departure), isLive: self.isRealtimeLive, platform: self.platform(of: id).flatMap(LiveNames.platform))
                } else if (self.isSkipped(stopTimeId: id, on: day)) {
                    stops[stop.station] = .init(isSkipped: true)
                }
            }
            return LiveTrain(stops: stops, isCanceled: isCanceled)
        })
    }
    /// The next trains at a station.
    func liveStation(_ station: Stop, direction: TrainDirection?) async -> LiveStationStatus {
        let departures = await self.departures(from: station, direction: direction)
        return LiveStationStatus(trains: departures.map({ .init(destination: $0.destination, color: $0.routeColor, departs: Int($0.time.timeIntervalSince1970), isLive: $0.isLive) }))
    }
}
