//
//  ActiveTrip.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import Foundation
import SwiftUI

/// The trip someone is on. It stays until it is over or they end it, even if the app is closed.
@MainActor
final class ActiveTrip: ObservableObject {
    static let shared = ActiveTrip()
    
    private struct Saved: Codable {
        let plan: LiveTripPlan
        let trains: [LiveTrain?]
    }
    private static let key = "activeTrip"
    
    @Published private(set) var plan: LiveTripPlan? = nil
    @Published private(set) var status: LiveTripStatus? = nil
    /// Whether the trip is on screen, instead of the home screen.
    @Published var isShowing = false
    /// What BART has said about each train. Kept, because BART stops mentioning a stop once the train has left it.
    private(set) var trains: [LiveTrain?] = []
    private var timer: Timer? = nil
    
    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            LiveUpdates.shared.resume(plan: nil)
            return
        }
        let status = saved.plan.status(trains: saved.trains, at: Self.now)
        guard status.finishes > Self.now - 10 * 60 else {
            self.forget()
            LiveUpdates.shared.resume(plan: nil)
            return
        }
        self.plan = saved.plan
        self.trains = saved.trains
        self.status = status
        self.isShowing = true
        LiveUpdates.shared.resume(plan: saved.plan)
    }
    private static var now: Int {
        return Int(Date.now.timeIntervalSince1970)
    }
    
    func start(_ trip: TripPlan) async -> Bool {
        guard let plan = await ArrivalDataManager.shared.livePlan(for: trip) else {
            return false
        }
        self.trains = ArrivalDataManager.shared.liveTrains(for: plan)
        let status = plan.status(trains: self.trains, at: Self.now)
        withAnimation {
            self.plan = plan
            self.status = status
            self.isShowing = true
        }
        self.save()
        self.startTimer()
        // The trip says when its first train comes
        await LiveUpdates.shared.endStation()
        await LiveUpdates.shared.start(plan, status: status)
        return true
    }
    func end() async {
        self.stopTimer()
        self.forget()
        withAnimation {
            self.isShowing = false
            self.plan = nil
            self.status = nil
        }
        self.trains = []
        await LiveUpdates.shared.endTrips(with: nil)
    }
    /// Call while the app is open.
    func startTimer() {
        self.stopTimer()
        guard self.plan != nil else {
            return
        }
        self.timer = .scheduledTimer(withTimeInterval: 5, repeats: true, block: {[weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        })
        Task {
            await self.refresh()
        }
    }
    func stopTimer() {
        self.timer?.invalidate()
        self.timer = nil
    }
    private func refresh() async {
        guard let plan = self.plan, let old = self.status, old.phase != .arrived else {
            return
        }
        // Right after the app opens, what was saved is better than what there is so far
        let latest = ArrivalDataManager.shared.isLoadingTrains ? self.trains : ArrivalDataManager.shared.liveTrains(for: plan)
        let trains = latest == self.trains ? latest : plan.legs.indices.map({index -> LiveTrain? in
            let known = self.trains.indices.contains(index) ? self.trains[index] : nil
            guard let newer = latest[index] else {
                // Nothing recent, so nothing is live anymore
                return known?.updated(with: LiveTrain(isCanceled: known?.isCanceled ?? false))
            }
            return known?.updated(with: newer) ?? newer
        })
        if (trains != self.trains) {
            self.trains = trains
            self.save()
        }
        let status = plan.status(trains: trains, at: Self.now)
        guard status != old else {
            return
        }
        withAnimation {
            self.status = status
        }
        if (status.phase == .arrived) {
            self.forget()
            await LiveUpdates.shared.endTrips(with: status)
        } else {
            await LiveUpdates.shared.update(status)
        }
    }
    /// When a train is expected at each of its stops.
    func visits(leg: Int) -> [LiveTripPlan.Visit] {
        return self.plan?.visits(leg: leg, train: self.trains.indices.contains(leg) ? self.trains[leg] : nil, at: Self.now) ?? []
    }
    /// Where to look for another way from, if this trip doesn't work out: where someone is, or gets off next.
    var nextStation: String? {
        guard let plan = self.plan, let status = self.status else {
            return nil
        }
        let leg = plan.legs[status.leg]
        return status.phase == .riding ? leg.to.station : leg.from.station
    }
    private func save() {
        guard let plan = self.plan, let data = try? JSONEncoder().encode(Saved(plan: plan, trains: self.trains)) else {
            return
        }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
    private func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
