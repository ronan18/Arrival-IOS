//
//  WatchServer.swift
//  ArrivalWatch
//

import ArrivalLive
import Foundation

/// Asks Arrival's server about trains, for when the phone isn't there. It doesn't learn who is asking, and keeps nothing.
struct WatchServer {
    private static let url: URL = {
        #if DEBUG
        // For trying a server on this Mac from the simulator
        if let address = ProcessInfo.processInfo.environment["LIVE_SERVER"].flatMap(URL.init(string:)) {
            return address
        }
        #endif
        return URL(string: "https://gtfs.arrival.city")!
    }()
    /// Without cookies or anything else that lasts.
    private static let session = URLSession(configuration: .ephemeral)
    
    static func board(of station: String, channel: UsageChannel?) async throws -> LiveStationBoard {
        let query = channel.map({ [URLQueryItem(name: "channel", value: $0.rawValue)] }) ?? []
        return try await Self.send(URLRequest(url: Self.url.appending(path: "live/station/\(station)").appending(queryItems: query), timeoutInterval: 10))
    }
    static func trains(of trip: LiveTripPlan, channel: UsageChannel?) async throws -> [LiveTrain?] {
        var request = URLRequest(url: Self.url.appending(path: "live/trains"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(LiveTrainsRequest(trip: trip, channel: channel))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let answer: LiveTrains = try await Self.send(request)
        return answer.trains
    }
    private static func send<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }
}
