//
//  LiveUpdates.swift
//  Arrival
//

import ActivityKit
import ArrivalLive
import Foundation

/// Starts, updates and ends Live Activities, and has the server keep them up to date while the app isn't open.
@MainActor
final class LiveUpdates: ObservableObject {
    static let shared = LiveUpdates()
    
    /// The station that is on the Lock Screen, if there is one.
    @Published private(set) var station: StationAttributes? = nil
    
    /// The server's ids, by Live Activity. Kept between launches so that updates can still be stopped.
    private static let key = "liveRegistrations"
    private var registrations: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }
    private var following: [String: Task<Void, Never>] = [:]
    /// What `registrations` calls the trip while it has no Live Activity. The server then sends notifications about it.
    private static let tripKey = "trip"
    /// The server's ids to stop, until it has heard. It would go on about a trip that is over otherwise.
    private static let stopsKey = "liveStops"
    private var stops: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.stopsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.stopsKey) }
    }
    private var isStopping = false
    
    /// Whether they are allowed in Settings, and this device has them.
    var isAvailable: Bool {
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }
    
    /// Picks up the ones that were started before the app was closed.
    /// - Parameter plan: the trip that is still going, if there is one.
    func resume(plan: LiveTripPlan?) {
        for activity in Activity<TripAttributes>.activities where activity.activityState != .dismissed {
            // Its trains can have changed since it started, but not where it goes
            if let plan = plan, activity.attributes.destination == plan.to.name, activity.activityState == .active || activity.activityState == .stale {
                self.tripPlan = plan
                self.follow(activity, request: self.tripRequest(plan))
            } else {
                Task {
                    await self.end(activity, with: nil)
                }
            }
        }
        for activity in Activity<StationAttributes>.activities where activity.activityState == .active || activity.activityState == .stale {
            self.station = activity.attributes
            self.follow(activity, request: Self.request(for: activity.attributes))
        }
        var known = Set(Activity<TripAttributes>.activities.map({ $0.id }) + Activity<StationAttributes>.activities.map({ $0.id }))
        if let plan = plan {
            known.insert(Self.tripKey)
            if (self.tripPlan == nil) {
                // Its Live Activity is gone, but the trip goes on
                self.needsTripActivity = true
                self.changeTrip(plan)
            }
        }
        for id in self.registrations.keys where !known.contains(id) {
            self.unregister(id)
        }
        // From before, if there was no signal
        self.sendStops()
    }
    
    // MARK: Trips
    
    func start(_ plan: LiveTripPlan, status: LiveTripStatus) async {
        await self.endTrips(with: nil)
        self.needsTripActivity = false
        self.tripPlan = plan
        if (!self.start(TripAttributes(plan), content: Self.content(status), request: self.tripRequest(plan))) {
            self.changeTrip(plan)
        }
    }
    /// Whether the app started with a trip that is still going, but without its Live Activity.
    private var needsTripActivity = false
    /// Puts the trip back on the Lock Screen after the app was closed. Only works while the app is on screen.
    func restoreTrip(_ plan: LiveTripPlan, status: LiveTripStatus) {
        guard self.needsTripActivity, self.tripPlan != nil, self.trips.isEmpty else {
            return
        }
        // Not again if someone closes it after this
        self.needsTripActivity = !self.start(TripAttributes(plan), content: Self.content(status), request: self.tripRequest(plan))
    }
    /// - Parameter notice: something to alert someone about, even if nothing else changed.
    func update(_ status: LiveTripStatus, notice: LiveNotice? = nil) async {
        for activity in self.trips {
            let isNow = LiveCountdown.isNewlyNow(status.target, shown: self.shown[activity.id] ?? 0, at: Int(Date.now.timeIntervalSince1970))
            guard notice != nil || isNow || status.change(from: activity.content.state) != .none || activity.activityState == .stale else {
                continue
            }
            self.shown[activity.id] = Int(Date.now.timeIntervalSince1970)
            await activity.update(self.lasting(Self.content(status), for: activity.id), alertConfiguration: notice.map({ AlertConfiguration(title: "\($0.title)", body: "\($0.body)", sound: .default) }))
        }
    }
    private var trips: [Activity<TripAttributes>] {
        return Activity<TripAttributes>.activities.filter({ $0.activityState == .active || $0.activityState == .stale })
    }
    /// When each Live Activity was last updated from here.
    private var shown: [String: Int] = [:]
    var hasTrip: Bool {
        return !self.trips.isEmpty
    }
    /// Whether the server is updating the trip.
    var isTripServed: Bool {
        return self.registrations[Self.tripKey] != nil || self.trips.contains(where: { self.registrations[$0.id] != nil })
    }
    /// Whether the trip on the Lock Screen is already this far along, such as when the server was first.
    func shows(_ status: LiveTripStatus) -> Bool {
        return self.trips.contains(where: {activity in
            let state = activity.content.state
            return status.change(from: state) != .big && state.stopsLeft <= status.stopsLeft && (status.isArriving != true || state.isArriving == true) && abs(state.late - status.late) < 60
        })
    }
    /// What the server should be following. A Live Activity can outlast a few of these.
    private var tripPlan: LiveTripPlan? = nil
    private var isTripUnsent = false
    /// Whether the app says when to get off. Nil until that is known.
    private var isAlertedByApp: Bool? = nil
    func setAlertedByApp(_ isAlerted: Bool) {
        guard self.isAlertedByApp != isAlerted, let plan = self.tripPlan else {
            return
        }
        self.isAlertedByApp = isAlerted
        self.changeTrip(plan)
    }
    private var timedByAppUntil: Int? = nil
    /// Call now and then while the times go by where the phone is. The server doesn't know that, and would change them back. It takes over again a few
    /// minutes after the last call. Nothing about where the phone is gets sent.
    func keepTimes() {
        let now = Int(Date.now.timeIntervalSince1970)
        guard self.hasTrip, let plan = self.tripPlan, (self.timedByAppUntil ?? 0) - now < LiveRequest.longestTimedByApp / 2 else {
            return
        }
        self.timedByAppUntil = now + LiveRequest.longestTimedByApp
        self.changeTrip(plan)
    }
    /// How to say that a train is late. Nil until that is known.
    private var delayAlerts: LiveDelayAlerts? = nil
    func setDelayAlerts(_ alerts: LiveDelayAlerts) {
        guard self.delayAlerts != alerts else {
            return
        }
        self.delayAlerts = alerts
        if let plan = self.tripPlan {
            self.changeTrip(plan)
        }
    }
    private var sending: Task<Void, Never>? = nil
    private func tripRequest(_ plan: LiveTripPlan) -> (String) -> LiveRequest {
        return {[weak self] token in LiveRequest(token: token, isDevelopment: LiveServer.isDevelopment, channel: Usage.channel, trip: self?.tripPlan ?? plan, isAlertedByApp: self?.isAlertedByApp, timedByAppUntil: self?.timedByAppUntil, delays: self?.delayAlerts ?? TripDelays.alerts) }
    }
    /// Has the server follow other trains.
    func changeTrip(_ plan: LiveTripPlan) {
        self.tripPlan = plan
        self.isTripUnsent = true
        self.sendTrip()
    }
    /// Tries to tell the server about the last change, if that hasn't worked yet.
    func sendTrip() {
        guard self.isTripUnsent, self.sending == nil, let plan = self.tripPlan, let server = LiveServer.shared, let target = self.tripTarget else {
            self.sendStops()
            return
        }
        self.sending = Task {
            // The server replaces what it had for the same token
            let request = self.tripRequest(plan)(target.token)
            if let id = try? await server.start(request) {
                if (self.tripPlan == nil) {
                    // Ended meanwhile
                    self.stops.append(id)
                } else {
                    self.registrations[target.key] = id
                    if (target.key != Self.tripKey) {
                        self.registrations.removeValue(forKey: Self.tripKey)
                    }
                }
                // Any of it can have changed meanwhile
                self.isTripUnsent = self.tripPlan.map({ self.tripRequest($0)(self.tripTarget?.token ?? request.token) != request }) ?? false
            }
            self.sending = nil
            self.sendStops()
        }
    }
    /// Where to send updates about the trip: to its Live Activity, or only as notifications without one. Nil if there is
    /// nowhere to send them yet.
    private var tripTarget: (key: String, token: String)? {
        if let activity = self.trips.first {
            return activity.pushToken.map({ (activity.id, Self.text($0)) })
        }
        return TripDelays.alerts.token == nil ? nil : (Self.tripKey, "")
    }
    /// Waits for that, for when the app is about to be paused.
    func finishSending() async {
        await self.sending?.value
        self.sendTrip()
        await self.sending?.value
    }
    func endTrips(with status: LiveTripStatus?) async {
        self.timedByAppUntil = nil
        self.tripPlan = nil
        self.isTripUnsent = false
        self.unregister(Self.tripKey)
        for activity in Activity<TripAttributes>.activities {
            await self.end(activity, with: status.map({ ActivityContent(state: $0, staleDate: nil) }))
        }
    }
    private static func content(_ status: LiveTripStatus) -> ActivityContent<LiveTripStatus> {
        // When the next thing happens, what is on screen is out of date unless someone updates it
        let next = status.phase == .riding ? status.arrives : status.departs
        return ActivityContent(state: status, staleDate: max(Date(timeIntervalSince1970: TimeInterval(next)), .now) + 30, relevanceScore: 100)
    }
    
    // MARK: Stations
    
    func start(_ attributes: StationAttributes, status: LiveStationStatus) async {
        await self.endStation()
        if (self.start(attributes, content: Self.content(status), request: Self.request(for: attributes))) {
            self.station = attributes
        }
    }
    func update(_ status: LiveStationStatus) async {
        for activity in Activity<StationAttributes>.activities where activity.activityState == .active || activity.activityState == .stale {
            guard status.isChanged(from: activity.content.state) || activity.activityState == .stale else {
                continue
            }
            await activity.update(self.lasting(Self.content(status), for: activity.id))
        }
    }
    func endStation() async {
        self.station = nil
        for activity in Activity<StationAttributes>.activities {
            await self.end(activity, with: nil)
        }
    }
    private static func content(_ status: LiveStationStatus) -> ActivityContent<LiveStationStatus> {
        // Once the first train leaves, the ones after it move up
        let next = status.trains.first.map({ Date(timeIntervalSince1970: TimeInterval($0.departs)) })
        return ActivityContent(state: status, staleDate: next.map({ max($0, .now) + 30 }), relevanceScore: 50)
    }
    private static func request(for attributes: StationAttributes) -> (String) -> LiveRequest {
        return { LiveRequest(token: $0, isDevelopment: LiveServer.isDevelopment, channel: Usage.channel, station: .init(station: attributes.station, direction: attributes.direction, trains: attributes.trains)) }
    }
    
    // MARK: Both
    
    /// With the server updating it, what is on screen stays good for as long as the server says.
    private func lasting<State>(_ content: ActivityContent<State>, for id: String) -> ActivityContent<State> {
        guard self.registrations[id] != nil else {
            return content
        }
        return ActivityContent(state: content.state, staleDate: .now + 10 * 60, relevanceScore: content.relevanceScore)
    }
    @discardableResult
    private func start<Attributes: ActivityAttributes>(_ attributes: Attributes, content: ActivityContent<Attributes.ContentState>, request: @escaping (String) -> LiveRequest) -> Bool {
        guard self.isAvailable else {
            return false
        }
        do {
            let activity: Activity<Attributes>
            if (LiveServer.shared != nil) {
                // Without push notifications it still works, only without updates
                activity = try (try? Activity.request(attributes: attributes, content: content, pushType: .token)) ?? Activity.request(attributes: attributes, content: content, pushType: nil)
            } else {
                activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            }
            self.follow(activity, request: request)
            return true
        } catch {
            print("error starting live activity", error)
            Usage.fail(.activity, error)
            return false
        }
    }
    /// Gives the server the push token, and every new one. Cleans up once the Live Activity is over.
    private func follow<Attributes: ActivityAttributes>(_ activity: Activity<Attributes>, request: @escaping (String) -> LiveRequest) {
        self.following[activity.id]?.cancel()
        self.following[activity.id] = Task {
            await withTaskGroup(of: Void.self) { group in
                if (LiveServer.shared != nil) {
                    group.addTask { @MainActor in
                        // iOS often gives the same one a few times
                        var known: Data? = nil
                        for await token in activity.pushTokenUpdates where token != known {
                            if (await self.register(activity.id, token: Self.text(token), request: request)) {
                                known = token
                            }
                        }
                    }
                }
                group.addTask { @MainActor in
                    for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                        if (activity.attributes is TripAttributes), let plan = self.tripPlan, self.trips.isEmpty {
                            // Someone closed it, but the trip goes on
                            self.changeTrip(plan)
                        }
                        self.unregister(activity.id)
                        if (activity.attributes is StationAttributes && Activity<StationAttributes>.activities.allSatisfy({ $0.activityState != .active && $0.activityState != .stale })) {
                            self.station = nil
                        }
                        return
                    }
                }
            }
        }
    }
    private static func text(_ token: Data) -> String {
        return token.map({ String(format: "%02x", $0) }).joined()
    }
    private func register(_ id: String, token: String, request: (String) -> LiveRequest) async -> Bool {
        guard let server = LiveServer.shared else {
            return false
        }
        for attempt in 0..<4 {
            do {
                if let registration = self.registrations[id], (try? await server.change(registration, token: token)) != nil {
                    return true
                }
                self.registrations[id] = try await server.start(request(token))
                if (self.trips.contains(where: { $0.id == id })) {
                    // The server replaced what it had for the trip without a Live Activity
                    self.registrations.removeValue(forKey: Self.tripKey)
                }
                return true
            } catch {
                print("error asking for live updates", error)
                if (attempt == 3) {
                    Usage.fail(.liveServer, error)
                }
                guard (try? await Task.sleep(nanoseconds: UInt64(5 << attempt) * 1_000_000_000)) != nil else {
                    return false
                }
            }
        }
        return false
    }
    private func unregister(_ id: String) {
        guard let registration = self.registrations.removeValue(forKey: id) else {
            return
        }
        self.stops.append(registration)
        self.sendStops()
    }
    /// Has the server stop with what is over. Tried again later if that doesn't work.
    private func sendStops() {
        // A trip that goes on without its Live Activity is sent first, because then the server still knows what it has said
        guard !self.isStopping, !self.stops.isEmpty, self.sending == nil, !(self.isTripUnsent && self.tripTarget != nil), let server = LiveServer.shared else {
            return
        }
        self.isStopping = true
        Task {
            for id in self.stops {
                do {
                    try await server.stop(id)
                } catch let error as URLError where error.code != .badServerResponse {
                    // No signal. Any answer means that the server doesn't have it anymore
                    break
                } catch {}
                self.stops.removeAll(where: { $0 == id })
            }
            self.isStopping = false
        }
    }
    private func end<Attributes: ActivityAttributes>(_ activity: Activity<Attributes>, with content: ActivityContent<Attributes.ContentState>?) async {
        self.unregister(activity.id)
        self.following.removeValue(forKey: activity.id)?.cancel()
        await activity.end(content, dismissalPolicy: content == nil ? .immediate : .after(.now + 5 * 60))
    }
}
