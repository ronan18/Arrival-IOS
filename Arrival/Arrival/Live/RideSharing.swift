//
//  RideSharing.swift
//  Arrival
//

import ArrivalLive
import Foundation

/// Tells Arrival's server how the train someone is on moves, to improve when trains arrive for everyone.
///
/// On unless someone turns it off or doesn't let trips use their location, and only while the server wants it for this kind of build. What is
/// sent is where the train was between two stations. Where someone was before and after it isn't, and nothing says who sent it. What is kept
/// doesn't say that two stretches came from the same phone either. Up to two stretches at each end are left out, because often there is only one phone on a train, and then the
/// first and last would say where someone got on and off. See `RideCover`, `RideStretch`, `RideReport` and `RideScore`.
///
/// There often is no signal underground, so everything here can fail at any time. Nothing ever waits for it.
@MainActor
final class RideSharing: ObservableObject {
    /// The setting to turn this off.
    static let key = "improvePredictions"
    static let shared = RideSharing()
    /// Whether the server wants any of it from this kind of build. Otherwise there is nothing to turn off.
    var isAvailable: Bool {
        return self.settings.use.collects
    }
    /// Whether the phone sends anything.
    static var isOn: Bool {
        return self.shared.isAvailable && TripLocator.isOn && UserDefaults.standard.object(forKey: self.key) as? Bool ?? true
    }
    /// Whether to show someone times by where their own phone is. That doesn't send anything.
    static var isUsingOwn: Bool {
        return self.shared.settings.use.own && TripLocator.isOn
    }
    /// Whether to work out where the train is at all.
    static var isFollowing: Bool {
        return self.isOn || self.isUsingOwn
    }
    
    // MARK: What the server wants
    
    private struct Known: Codable {
        let settings: RideSettings
        let time: Date
    }
    private static let settingsKey = "rideSettings"
    @Published private var known = UserDefaults.standard.data(forKey: settingsKey).flatMap({ try? JSONDecoder().decode(Known.self, from: $0) })
    private var triedSettings = Date.distantPast
    /// Everything is off until the server has said something, and again when it hasn't for a week. That way it can always be turned off.
    var settings: RideSettings {
        guard let known = self.known, abs(known.time.timeIntervalSinceNow) < Double(RideSettings.lasts) else {
            return .none
        }
        return known.settings
    }
    /// Call now and then during a trip.
    /// - Parameter isShown: whether someone is looking at the setting, so that it should be right now.
    func updateSettings(isShown: Bool = false) async {
        guard isShown || (abs(self.triedSettings.timeIntervalSinceNow) > 60 && abs(self.known?.time.timeIntervalSinceNow ?? .infinity) > 15 * 60), let server = LiveServer.shared else {
            return
        }
        self.triedSettings = .now
        guard let settings = try? await server.rideSettings(session: self.session) else {
            return
        }
        let known = Known(settings: settings, time: .now)
        self.known = known
        UserDefaults.standard.set(try? JSONEncoder().encode(known), forKey: Self.settingsKey)
        self.settingChanged()
    }
    
    // MARK: Stretches and scores
    
    /// Something to send once there is a signal.
    private enum Item: Codable {
        case ride(RideStretch)
        case score(RideScore)
        var id: UUID {
            switch self {
            case .ride(let ride): return ride.id
            case .score(let score): return score.id
            }
        }
    }
    private struct Waiting: Codable {
        let item: Item
        let time: Date
    }
    private static let waitingKey = "waitingRideItems"
    private var waiting = UserDefaults.standard.data(forKey: waitingKey).flatMap({ try? JSONDecoder().decode([Waiting].self, from: $0) }) ?? []
    private var follower: RideFollower? = nil
    private var isSending = false
    
    private init() {
        // What older versions had waiting
        UserDefaults.standard.removeObject(forKey: "waitingRides")
    }
    
    /// - Parameter leg: the train someone is on or waits for.
    func add(_ spots: [LiveSpot], on leg: LiveTripPlan.Leg) {
        guard Self.isOn else {
            return
        }
        if (self.follower?.leg.trip != leg.trip || self.follower?.leg.day != leg.day || self.follower?.leg.stops.map(\.station) != leg.stops.map(\.station)) {
            self.finish()
            self.follower = RideFollower(leg: leg)
            _ = self.cover(for: leg)
        }
        for spot in spots {
            if let ride = self.follower?.add(spot) {
                TripLog.add("RIDE \(ride.from) > \(ride.to), \(ride.places.count) points")
                self.send(ride, on: leg)
            }
        }
    }
    /// - Parameter leg: the train that they are about.
    func add(_ scores: [RideScore], on leg: LiveTripPlan.Leg) {
        for score in scores {
            TripLog.add("SCORE \(score.station): \(score.looks.map({ "\($0.made - score.looks[0].made) s: \(TripLog.time($0.base)) or \(TripLog.time($0.own))\($0.isGood ? "" : " carried on")" }).joined(separator: ", "))")
        }
        let cover = self.cover(for: leg)
        self.send(scores.filter({ cover.shares(to: $0.station) }).map({ .score($0) }))
    }
    private func send(_ ride: RideStretch, on leg: LiveTripPlan.Leg) {
        if (self.cover(for: leg).shares(to: ride.to)) {
            self.send([.ride(ride)])
        }
    }
    private static let coversKey = "rideCovers"
    /// Which part of the last few trains to share. Kept, because another part after the app was closed would narrow down where someone got on and off.
    private var covers = UserDefaults.standard.data(forKey: coversKey).flatMap({ try? JSONDecoder().decode([RideCover].self, from: $0) }) ?? []
    private func cover(for leg: LiveTripPlan.Leg) -> RideCover {
        if let known = self.covers.first(where: { $0.isFor(leg) }) {
            return known
        }
        let cover = RideCover(leg: leg)
        self.covers = (self.covers + [cover]).suffix(4)
        UserDefaults.standard.set(try? JSONEncoder().encode(self.covers), forKey: Self.coversKey)
        return cover
    }
    /// Call when the train or the trip is over.
    func finish() {
        if let follower = self.follower, let ride = self.follower?.finish() {
            self.send(ride, on: follower.leg)
        }
        self.follower = nil
        self.stretch = nil
        self.pass = nil
    }
    /// Call when the setting changes.
    func settingChanged() {
        guard !Self.isOn else {
            return
        }
        self.follower = nil
        self.stretch = nil
        self.pass = nil
        if (!self.waiting.isEmpty) {
            self.waiting = []
            self.save()
        }
    }
    
    private func send(_ items: [Item]) {
        guard Self.isOn, !items.isEmpty else {
            return
        }
        self.waiting = Array((self.waiting + items.map({ Waiting(item: $0, time: .now) })).suffix(200))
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
        self.waiting.removeAll(where: { $0.time.timeIntervalSinceNow < -2 * 24 * 60 * 60 })
        // One by one, so that a signal that comes and goes still gets some of them through
        while let next = self.waiting.first?.item, Self.isOn {
            do {
                switch next {
                case .ride(let ride):
                    try await server.sendRide("usage/ride", ride, session: self.session, timeout: 15)
                case .score(let score):
                    try await server.sendRide("usage/ride/score", score, session: self.session, timeout: 15)
                }
            } catch let error as URLError where [400, 413].contains(error.userInfo[LiveServer.statusKey] as? Int) {
                // It would refuse the same again. Anything else is tried again later
            } catch {
                break
            }
            self.waiting.removeAll(where: { $0.item.id == next.id })
            self.save()
        }
    }
    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self.waiting), forKey: Self.waitingKey)
    }
    
    // MARK: Right now
    
    /// The stretch that reports are about, and its made-up id.
    private struct Stretch: Codable {
        let key: String, id: UUID
    }
    private static let stretchKey = "rideStretch"
    /// Kept, or this phone would look like a second one after the app is started again.
    private var stretch: Stretch? = UserDefaults.standard.data(forKey: stretchKey).flatMap({ try? JSONDecoder().decode(Stretch.self, from: $0) }) {
        didSet {
            UserDefaults.standard.set(self.stretch.flatMap({ try? JSONEncoder().encode($0) }), forKey: Self.stretchKey)
        }
    }
    /// Shows the server that this is one phone, to not count it twice. It's only for this train: the next one gets another, and nothing says that they're from the same phone.
    private var pass: (train: String, pass: String)? = nil
    private var isGettingPass = false
    private var nextPass = Date.distantPast
    /// Reports go without one until it's there.
    private func getPass(for report: RideReport, from server: LiveServer) {
        let train = "\(report.trip) \(report.day)"
        guard self.pass?.train != train, !self.isGettingPass, self.nextPass.timeIntervalSinceNow < 0 else {
            return
        }
        self.isGettingPass = true
        Task {
            if let pass = try? await server.trainPass(trip: report.trip, day: report.day) {
                self.pass = (train, pass)
            } else {
                self.nextPass = .now + 60
            }
            self.isGettingPass = false
        }
    }
    private var lastReport = Date.distantPast
    private var isReporting = false
    /// Tells the server where the train is, if that is known. Call when the phone's radio is on anyway. What doesn't get through is of no use
    /// a moment later, so it's never tried again.
    func report(_ estimator: RideEstimator) {
        let now = Int(Date.now.timeIntervalSince1970)
        // Not the ones that wait for a fetch that is a little early
        guard Self.isOn, !self.isReporting, self.lastReport.timeIntervalSinceNow < -Double(RideReport.pace - 5), let server = LiveServer.shared, let found = estimator.report(id: UUID(), at: now), self.cover(for: estimator.leg).shares(to: found.to) else {
            return
        }
        let key = "\(found.trip) \(found.day) \(found.from) \(found.to)"
        if (self.stretch?.key != key) {
            self.stretch = Stretch(key: key, id: found.id)
        }
        guard let id = self.stretch?.id, var report = estimator.report(id: id, at: now) else {
            return
        }
        self.getPass(for: report, from: server)
        report.pass = self.pass.flatMap({ $0.train == "\(report.trip) \(report.day)" ? $0.pass : nil })
        self.lastReport = .now
        self.isReporting = true
        Task {
            try? await server.sendRide("usage/ride/now", report, session: self.session, timeout: 8)
            self.isReporting = false
        }
    }
    
    /// Without cookies or anything else that lasts. In Low Data Mode it doesn't connect, and what is waiting is sent some other time.
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsConstrainedNetworkAccess = false
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}
