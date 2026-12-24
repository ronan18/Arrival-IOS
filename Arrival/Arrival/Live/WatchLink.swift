//
//  WatchLink.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import UIKit
import WatchConnectivity

/// Keeps the watch up to date, and does what someone chooses there. The watch can wake up the app for that.
@MainActor
final class WatchLink: NSObject {
    static let shared = WatchLink()
    
    /// What the watch was told last.
    private var sent: WatchState? = nil
    private var notice: WatchNotice? = nil
    
    /// Call as soon as the app starts, because iOS can start it only for a message from the watch.
    func start() {
        // An iPad has no watch
        guard WCSession.isSupported() else {
            return
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }
    /// Remembers something that was said about the trip, for the watch to show too.
    func tell(_ notice: LiveNotice) {
        // The watch finds out by itself when the stop is next
        guard !notice.isNextStop else {
            return
        }
        self.notice = WatchNotice(title: notice.title, body: notice.body, time: Date.now.timeIntervalSince1970)
    }
    /// Tells the watch if something changed that it can't work out itself. This can be called often.
    func update() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else {
            return
        }
        let state = self.state()
        guard self.sent.map({ Self.isChanged(state, from: $0) }) ?? true else {
            return
        }
        do {
            try WCSession.default.updateApplicationContext(WatchCoding.pack(state))
            self.sent = state
        } catch {
            print("error updating the watch", error)
        }
    }
    /// New predictions come in every few seconds, and most of them change nothing.
    private static func isChanged(_ new: WatchState, from old: WatchState) -> Bool {
        guard new.trip?.id == old.trip?.id, new.trip?.plan == old.trip?.plan, new.notice == old.notice, new.stations == old.stations, new.station == old.station else {
            return true
        }
        guard let trip = new.trip, let before = old.trip else {
            return false
        }
        let now = Int(new.made)
        // Or the watch would go by the server after a while, although nothing has changed
        if let located = trip.located, located.leg != before.located?.leg || (before.located?.until ?? 0) - now < LiveRequest.longestTimedByApp / 2 {
            return true
        }
        return trip.status(at: now).change(from: before.status(at: now)) != .none
    }
    private func state() -> WatchState {
        let manager = ArrivalDataManager.shared
        let places = manager.places
        var stations = manager.stations.all.compactMap({station in
            places[station.stopId].map({ WatchStation(id: station.stopId, name: station.shortName, place: $0) })
        })
        if (stations.isEmpty) {
            // The schedule isn't there yet. The watch shouldn't forget what it knows because of that
            let known = self.sent ?? WatchCoding.unpack(WatchState.self, from: WCSession.default.applicationContext)
            stations = known?.stations ?? []
        }
        let app = AppState.shared
        let trip = ActiveTrip.shared.watchTrip
        return WatchState(made: Date.now.timeIntervalSince1970, trip: trip, notice: trip == nil ? nil : self.notice.flatMap({ $0.time >= Double(trip?.id ?? 0) ? $0 : nil }), stations: stations, station: (app.closestStation ?? app.fromStation)?.stopId, channel: Usage.channel)
    }
    
    // MARK: From the watch
    
    private func answer(_ request: WatchRequest) async -> WatchReply {
        let application = UIApplication.shared
        var time = UIBackgroundTaskIdentifier.invalid
        time = application.beginBackgroundTask(expirationHandler: {
            application.endBackgroundTask(time)
            time = .invalid
        })
        defer {
            application.endBackgroundTask(time)
        }
        switch request {
        case .state:
            // While a trip is being followed, everything is there already. Loading it again can take longer than the watch waits
            if (!ActiveTrip.shared.isFollowing) {
                _ = await ActiveTrip.shared.latest()
            }
        case .board(let station):
            return WatchReply(board: await self.board(of: station))
        case .answer(let answer):
            guard let trip = ActiveTrip.shared.watchTrip, answer.isStillGood(for: trip, at: Date.now.timeIntervalSince1970) else {
                break
            }
            await ActiveTrip.shared.answer(isOnTrain: answer.isOnTrain)
        case .end(let trip):
            guard ActiveTrip.shared.watchTrip?.id == trip else {
                break
            }
            await ActiveTrip.shared.end()
        }
        let state = self.state()
        return WatchReply(state: state)
    }
    private func board(of id: String) async -> LiveStationBoard? {
        let manager = ArrivalDataManager.shared
        guard (try? await manager.prepare()) != nil else {
            return nil
        }
        // The watch asks the server if this takes too long
        await manager.prepareRealtime(atMost: 2.5)
        guard let station = manager.stations.byStopID(id) else {
            return nil
        }
        let north = await manager.liveStation(station, direction: .north), south = await manager.liveStation(station, direction: .south)
        return LiveStationBoard(station: id, made: Int(Date.now.timeIntervalSince1970), north: north, south: south, likely: await SuggestionService.shared.likelyDirection(from: id)?.live)
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.update()
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// Someone switched to another watch, which knows nothing yet.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
        Task { @MainActor in
            self.sent = nil
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.sent = nil
            self.update()
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let request = WatchCoding.unpack(WatchRequest.self, from: message) else {
            // From a newer watch app
            replyHandler([:])
            return
        }
        Task { @MainActor in
            replyHandler(WatchCoding.pack(await self.answer(request)))
        }
    }
    /// What someone chose while the phone wasn't around.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let request = WatchCoding.unpack(WatchRequest.self, from: userInfo) else {
            return
        }
        Task { @MainActor in
            _ = await self.answer(request)
            self.update()
        }
    }
}
