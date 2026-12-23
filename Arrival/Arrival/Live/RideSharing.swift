//
//  RideSharing.swift
//  Arrival
//

import ArrivalLive
import Foundation

/// Tells Arrival's server how the train someone is on moves, to improve where it thinks trains are and when they arrive.
///
/// Only for people who test Arrival, unless they turn it off or don't let trips use their location. What is sent is where the train was between two stations. Where
/// someone was before and after it isn't, and nothing says who sent it. See `RideStretch`.
@MainActor
final class RideSharing {
    /// The setting to turn this off.
    static let key = "improvePredictions"
    static let shared = RideSharing()
    /// Not in the App Store.
    static var isAvailable: Bool {
        return Usage.isTesting
    }
    static var isOn: Bool {
        return self.isAvailable && TripLocator.isOn && UserDefaults.standard.object(forKey: self.key) as? Bool ?? true
    }
    
    private static let waitingKey = "waitingRides"
    /// Not sent yet, because there often is no signal underground.
    private var waiting = UserDefaults.standard.data(forKey: waitingKey).flatMap({ try? JSONDecoder().decode([RideStretch].self, from: $0) }) ?? []
    private var follower: RideFollower? = nil
    private var isSending = false
    
    /// - Parameter leg: the train someone is on or waits for.
    func add(_ spots: [LiveSpot], on leg: LiveTripPlan.Leg) {
        guard Self.isOn else {
            return
        }
        if (self.follower?.leg.trip != leg.trip || self.follower?.leg.day != leg.day || self.follower?.leg.stops.map(\.station) != leg.stops.map(\.station)) {
            self.finish()
            self.follower = RideFollower(leg: leg)
        }
        for spot in spots {
            if let ride = self.follower?.add(spot) {
                self.send(ride)
            }
        }
    }
    /// Call when the train or the trip is over.
    func finish() {
        if let ride = self.follower?.finish() {
            self.send(ride)
        }
        self.follower = nil
    }
    /// Call when the setting changes.
    func settingChanged() {
        guard !Self.isOn else {
            return
        }
        self.follower = nil
        self.waiting = []
        self.save()
    }
    
    private func send(_ ride: RideStretch) {
        guard Self.isOn else {
            return
        }
        TripLog.add("RIDE \(ride.from) > \(ride.to), \(ride.places.count) points")
        self.waiting = self.waiting.suffix(99) + [ride]
        self.save()
        Task {
            await self.sendWaiting()
        }
    }
    func sendWaiting() async {
        guard Self.isOn, !self.isSending, let server = LiveServer.shared else {
            return
        }
        self.isSending = true
        defer { self.isSending = false }
        // The server can't do anything with older ones
        self.waiting.removeAll(where: { Double($0.start) < Date.now.timeIntervalSince1970 - 2 * 24 * 60 * 60 })
        while let ride = self.waiting.first {
            var request = URLRequest(url: server.url.appendingPathComponent("usage/ride"), timeoutInterval: 15)
            request.httpMethod = "POST"
            request.httpBody = try? JSONEncoder().encode(ride)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let status = ((try? await self.session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
            // It would refuse the same again. Anything else is tried again later
            guard let status = status, (200..<300).contains(status) || status == 400 || status == 413 else {
                return
            }
            self.waiting.removeAll(where: { $0.id == ride.id })
            self.save()
        }
    }
    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self.waiting), forKey: Self.waitingKey)
    }
    /// Without cookies or anything else that lasts.
    private let session = URLSession(configuration: .ephemeral)
}
