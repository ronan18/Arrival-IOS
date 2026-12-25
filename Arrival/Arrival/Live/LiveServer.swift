//
//  LiveServer.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import Foundation

/// The server that updates Live Activities while the app isn't open. Everything else works without it: a Live Activity
/// then keeps the times from when the app was last open.
struct LiveServer: AppSignatureServer {
    /// Where Arrival-Recorder can be reached.
    private static let address = URL(string: "https://gtfs.arrival.city")
    
    static let shared: LiveServer? = {
        #if DEBUG
        // For trying a server on this Mac from the simulator
        if let address = ProcessInfo.processInfo.environment["LIVE_SERVER"].flatMap(URL.init(string:)) {
            return LiveServer(url: address)
        }
        #endif
        return Self.address.map(LiveServer.init(url:))
    }()
    
    /// Apps from Xcode get their updates through a push server of their own.
    static var isDevelopment: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
    
    let url: URL
    
    /// Asks for updates, and returns the id to change or stop them with.
    func start(_ request: LiveRequest) async throws -> String {
        let data = try await self.send("live", method: "POST", needsTicket: true, body: request)
        return try JSONDecoder().decode(LiveRegistration.self, from: data).id
    }
    func change(_ id: String, token: String) async throws {
        _ = try await self.send("live/\(id)", method: "PUT", body: LiveTokenChange(token: token))
    }
    func stop(_ id: String) async throws {
        _ = try await self.send("live/\(id)", method: "DELETE", body: String?.none)
    }
    
    /// Makes a link to a trip.
    func share(_ request: ShareRequest) async throws -> ShareRegistration {
        return try await AppSignature.send(try JSONEncoder().encode(request), to: self) {signed in
            try JSONDecoder().decode(ShareRegistration.self, from: try await self.send("live/share", method: "POST", body: signed))
        }
    }
    /// Something new for the app to sign.
    func challenge() async throws -> String {
        return try JSONDecoder().decode(AppChallenge.self, from: try await self.send("live/attest/challenge", method: "POST", body: String?.none)).challenge
    }
    /// Has the server check what Apple says about this copy of the app.
    func pass(for attestation: AppAttestation) async throws -> Data {
        return try JSONDecoder().decode(AppPass.self, from: try await self.send("live/attest", method: "POST", body: attestation)).pass
    }
    func ticket(for request: SignedShareRequest) async throws -> AppTicket {
        return try JSONDecoder().decode(AppTicket.self, from: try await self.send("live/attest/ticket", method: "POST", body: request))
    }
    /// Something that shows that reports about a train are from one phone. See `TrainPass`.
    func trainPass(trip: String, day: String) async throws -> String {
        return try await AppSignature.send(TrainPass.request(trip: trip, day: day), to: self) {signed in
            try JSONDecoder().decode(TrainPass.self, from: try await self.send("live/attest/train", method: "POST", body: signed)).pass
        }
    }
    func changeShare(_ share: ShareRegistration, to request: ShareRequest) async throws {
        _ = try await self.send("live/share/\(share.id)", method: "PUT", key: share.key, body: request)
    }
    /// A trip that someone else shared, as it is now.
    func sharedTrip(_ id: String) async throws -> SharedTrip {
        return try JSONDecoder().decode(SharedTrip.self, from: try await self.send("live/share/\(id)", method: "GET", body: String?.none))
    }
    /// Counts that someone looked at it, like the website does.
    func countView(_ id: String) async throws {
        _ = try await self.send("live/share/\(id)/view", method: "POST", body: String?.none)
    }
    func stopSharing(_ share: ShareRegistration) async throws {
        _ = try await self.send("live/share/\(share.id)", method: "DELETE", key: share.key, body: String?.none)
    }
    
    private static var triedCorrection = Date.distantPast
    /// Gets what to add to BART's times. That's nothing when the admin app turned it off for this kind of build.
    @MainActor
    static func updateCorrection() async {
        async let trains: () = self.updateLiveCorrections()
        await self.updateTable()
        await trains
    }
    private static var nextLiveCorrections = Date.distantPast
    /// The same for each train that is running, which only helps for a few minutes.
    @MainActor
    private static func updateLiveCorrections() async {
        guard let server = self.shared, self.nextLiveCorrections.timeIntervalSinceNow < 0 else {
            return
        }
        // At every other turn of the timer, so once a minute. Trains on December 22 and 23, 2026 were 0.1 seconds further off with
        // numbers from a minute before than with new ones, and it's half the requests
        self.nextLiveCorrections = .now + 50
        let data = try? await server.send("live/corrections/now", query: [.init(name: "channel", value: Usage.channel.rawValue)], method: "GET", needsTicket: true, body: String?.none)
        // A server that has none won't for a while
        if (data.map({ ArrivalDataManager.shared.setLiveCorrections($0) }) != true) {
            self.nextLiveCorrections = .now + 5 * 60
        }
    }
    @MainActor
    private static func updateTable() async {
        guard let server = self.shared, self.triedCorrection.timeIntervalSinceNow < -2 * 60, ArrivalDataManager.shared.isCorrectionOld else {
            return
        }
        self.triedCorrection = .now
        if let data = try? await server.send("live/corrections", query: [.init(name: "channel", value: Usage.channel.rawValue)], method: "GET", needsTicket: true, body: String?.none) {
            ArrivalDataManager.shared.setCorrection(data)
        }
    }
    
    /// What the app should do with where trains are.
    func rideSettings(session: URLSession) async throws -> RideSettings {
        return try JSONDecoder().decode(RideSettings.self, from: try await self.send("usage/ride/settings", query: [.init(name: "channel", value: Usage.channel.rawValue)], method: "GET", body: String?.none, session: session))
    }
    /// Sends something about the train someone is on. See `RideSharing`.
    func sendRide(_ path: String, _ body: some Encodable, session: URLSession, timeout: TimeInterval) async throws {
        _ = try await self.send(path, query: [.init(name: "channel", value: Usage.channel.rawValue)], method: "POST", needsTicket: true, body: body, session: session, timeout: timeout)
    }
    
    /// - Parameter needsTicket: whether it is only for real copies of the app.
    private func send(_ path: String, query: [URLQueryItem] = [], method: String, needsTicket: Bool, body: (some Encodable)?, session: URLSession = .shared, timeout: TimeInterval = 15) async throws -> Data {
        guard needsTicket, let ticket = await AppSignature.ticket(from: self) else {
            return try await self.send(path, query: query, method: method, body: body, session: session, timeout: timeout)
        }
        do {
            return try await self.send(path, query: query, method: method, key: ticket, body: body, session: session, timeout: timeout)
        } catch let error as URLError where error.userInfo[Self.statusKey] as? Int == 401 {
            await AppSignature.forget(ticket: ticket)
            return try await self.send(path, query: query, method: method, key: await AppSignature.ticket(from: self), body: body, session: session, timeout: timeout)
        }
    }
    private func send(_ path: String, query: [URLQueryItem] = [], method: String, key: String? = nil, body: (some Encodable)?, session: URLSession = .shared, timeout: TimeInterval = 15) async throws -> Data {
        let url = self.url.appendingPathComponent(path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query), timeoutInterval: timeout)
        request.httpMethod = method
        if let key = key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw URLError(.badServerResponse, userInfo: [Self.statusKey: status])
        }
        return data
    }
    /// What the server answered, in the error for that.
    static let statusKey = AppSignature.statusKey
}
