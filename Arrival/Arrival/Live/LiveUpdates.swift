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
    
    /// Whether they are allowed in Settings, and this device has them.
    var isAvailable: Bool {
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }
    
    /// Picks up the ones that were started before the app was closed.
    /// - Parameter plan: the trip that is still going, if there is one.
    func resume(plan: LiveTripPlan?) {
        for activity in Activity<TripAttributes>.activities where activity.activityState != .dismissed {
            if let plan = plan, activity.attributes == TripAttributes(plan) {
                self.follow(activity, request: { LiveRequest(token: $0, isDevelopment: LiveServer.isDevelopment, trip: plan) })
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
        let known = Set(Activity<TripAttributes>.activities.map({ $0.id }) + Activity<StationAttributes>.activities.map({ $0.id }))
        for id in self.registrations.keys where !known.contains(id) {
            self.unregister(id)
        }
    }
    
    // MARK: Trips
    
    func start(_ plan: LiveTripPlan, status: LiveTripStatus) async {
        await self.endTrips(with: nil)
        self.start(TripAttributes(plan), content: Self.content(status), request: { LiveRequest(token: $0, isDevelopment: LiveServer.isDevelopment, trip: plan) })
    }
    func update(_ status: LiveTripStatus) async {
        for activity in Activity<TripAttributes>.activities where activity.activityState == .active || activity.activityState == .stale {
            guard status.change(from: activity.content.state) != .none || activity.activityState == .stale else {
                continue
            }
            await activity.update(self.lasting(Self.content(status), for: activity.id))
        }
    }
    func endTrips(with status: LiveTripStatus?) async {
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
        return { LiveRequest(token: $0, isDevelopment: LiveServer.isDevelopment, station: .init(station: attributes.station, direction: attributes.direction)) }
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
                            if (await self.register(activity.id, token: token.map({ String(format: "%02x", $0) }).joined(), request: request)) {
                                known = token
                            }
                        }
                    }
                }
                group.addTask { @MainActor in
                    for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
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
                return true
            } catch {
                print("error asking for live updates", error)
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
        Task {
            // The server also gives up by itself, when Apple says that the Live Activity is gone
            try? await LiveServer.shared?.stop(registration)
        }
    }
    private func end<Attributes: ActivityAttributes>(_ activity: Activity<Attributes>, with content: ActivityContent<Attributes.ContentState>?) async {
        self.unregister(activity.id)
        self.following.removeValue(forKey: activity.id)?.cancel()
        await activity.end(content, dismissalPolicy: content == nil ? .immediate : .after(.now + 5 * 60))
    }
}
