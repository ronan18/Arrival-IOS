//
//  LiveServer.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import Foundation

/// The server that updates Live Activities while the app isn't open. Everything else works without it: a Live Activity
/// then keeps the times from when the app was last open.
struct LiveServer {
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
        let data = try await self.send("live", method: "POST", body: request)
        return try JSONDecoder().decode(LiveRegistration.self, from: data).id
    }
    func change(_ id: String, token: String) async throws {
        _ = try await self.send("live/\(id)", method: "PUT", body: LiveTokenChange(token: token))
    }
    func stop(_ id: String) async throws {
        _ = try await self.send("live/\(id)", method: "DELETE", body: String?.none)
    }
    
    private static var triedCorrection = Date.distantPast
    /// Gets what to add to BART's times. That's nothing when the admin app turned it off for this kind of build.
    @MainActor
    static func updateCorrection() async {
        guard let server = self.shared, self.triedCorrection.timeIntervalSinceNow < -2 * 60, ArrivalDataManager.shared.isCorrectionOld else {
            return
        }
        self.triedCorrection = .now
        if let data = try? await server.send("live/corrections", query: [.init(name: "channel", value: Usage.channel.rawValue)], method: "GET", body: String?.none) {
            ArrivalDataManager.shared.setCorrection(data)
        }
    }
    
    private func send(_ path: String, query: [URLQueryItem] = [], method: String, body: (some Encodable)?) async throws -> Data {
        let url = self.url.appendingPathComponent(path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query), timeoutInterval: 15)
        request.httpMethod = method
        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
