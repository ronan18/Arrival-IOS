//
//  WatchServer.swift
//  ArrivalWatch
//

import ArrivalLive
import Foundation

/// Asks Arrival's server about trains, for when the phone isn't there. It only answers real copies of the app, but doesn't learn who
/// is asking, and keeps nothing.
struct WatchServer: AppSignatureServer {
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
    
    /// Gets a ticket for the next day while there is time, because the first one takes a few seconds.
    static func prepare() async {
        _ = await AppSignature.ticket(from: Self())
    }
    static func board(of station: String, channel: UsageChannel?) async throws -> LiveStationBoard {
        let query = channel.map({ [URLQueryItem(name: "channel", value: $0.rawValue)] }) ?? []
        return try await Self.sendWithTicket(URLRequest(url: Self.url.appending(path: "live/station/\(station)").appending(queryItems: query), timeoutInterval: 10))
    }
    static func trains(of trip: LiveTripPlan, channel: UsageChannel?) async throws -> [LiveTrain?] {
        let answer: LiveTrains = try await Self.sendWithTicket(try Self.post("live/trains", LiveTrainsRequest(trip: trip, channel: channel)))
        return answer.trains
    }
    
    func challenge() async throws -> String {
        let answer: AppChallenge = try await Self.send(try Self.post("live/attest/challenge", String?.none))
        return answer.challenge
    }
    func pass(for attestation: AppAttestation) async throws -> Data {
        let answer: AppPass = try await Self.send(try Self.post("live/attest", attestation))
        return answer.pass
    }
    func ticket(for request: SignedShareRequest) async throws -> AppTicket {
        return try await Self.send(try Self.post("live/attest/ticket", request))
    }
    
    private static func post(_ path: String, _ body: (some Encodable)?) throws -> URLRequest {
        var request = URLRequest(url: Self.url.appending(path: path), timeoutInterval: 10)
        request.httpMethod = "POST"
        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
    private static func sendWithTicket<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        // Without one, only a server for testing answers
        let ticket = await AppSignature.ticket(from: Self())
        do {
            return try await Self.send(request, ticket: ticket)
        } catch let error as URLError where error.userInfo[AppSignature.statusKey] as? Int == 401 {
            guard let ticket = ticket else {
                throw error
            }
            await AppSignature.forget(ticket: ticket)
            return try await Self.send(request, ticket: await AppSignature.ticket(from: Self()))
        }
    }
    private static func send<Value: Decodable>(_ request: URLRequest, ticket: String? = nil) async throws -> Value {
        var request = request
        if let ticket = ticket {
            request.setValue("Bearer \(ticket)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw URLError(.badServerResponse, userInfo: [AppSignature.statusKey: status])
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }
}
