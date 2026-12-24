//
//  AppSignature.swift
//  Arrival
//

import ArrivalLive
import CryptoKit
import DeviceCheck
import Foundation

/// What `AppSignature` needs from the server.
protocol AppSignatureServer: Sendable {
    /// Something new to sign.
    func challenge() async throws -> String
    /// Has the server check what Apple says about this copy of the app.
    func pass(for attestation: AppAttestation) async throws -> Data
    func ticket(for request: SignedShareRequest) async throws -> AppTicket
}

/// Shows the server that this is a real copy of Arrival, with Apple's App Attest. The app and ArrivalWatch both include this file.
///
/// This copy has a key in the security chip. Apple vouches for it once, the server answers with a pass, and after that the key
/// signs every link. For trains and times it signs once a day to get a ticket, which is the same for everyone. It says nothing
/// about who someone is, and the server doesn't keep it.
@MainActor
enum AppSignature {
    private struct Key: Codable {
        let id: String
        /// Nil until the server has checked it.
        var pass: Data?
    }
    /// What the server answered, in the error for that.
    nonisolated static let statusKey = "status"
    
    private static let key = "appSignatureKey"
    private static var saved: Key? {
        get {
            return UserDefaults.standard.data(forKey: self.key).flatMap({ try? JSONDecoder().decode(Key.self, from: $0) })
        }
        set {
            UserDefaults.standard.set(newValue.flatMap({ try? JSONEncoder().encode($0) }), forKey: self.key)
        }
    }
    
    /// Signs a request and sends it. Starts over with a new key, once, if the old one doesn't work anymore: it doesn't come along
    /// to a new phone, and the server can have forgotten what it gives passes with.
    static func send<Answer>(_ body: Data, to server: some AppSignatureServer, _ send: (SignedShareRequest) async throws -> Answer) async throws -> Answer {
        guard DCAppAttestService.shared.isSupported else {
            // Only a server for testing takes this
            return try await send(SignedShareRequest(request: body, signature: nil))
        }
        let known = self.saved?.id
        do {
            return try await send(try await self.signed(body, server: server))
        } catch where self.isKeyBad(error) {
            // Unless something else already has a new one
            if (self.saved?.id == known || self.saved?.pass == nil) {
                self.saved = nil
            }
            return try await send(try await self.signed(body, server: server))
        }
    }
    private static func isKeyBad(_ error: Error) -> Bool {
        if let error = error as? DCError {
            // Apple can't be reached, so the same key is for next time
            return error.code != .serverUnavailable
        }
        return (error as? URLError)?.userInfo[self.statusKey] as? Int == 401
    }
    
    private static func signed(_ body: Data, server: some AppSignatureServer) async throws -> SignedShareRequest {
        let (id, pass) = try await self.checkedKey(server: server)
        let challenge = try await server.challenge()
        let hash = Data(SHA256.hash(data: SignedShareRequest.signed(body, challenge: challenge)))
        let assertion = try await DCAppAttestService.shared.generateAssertion(id, clientDataHash: hash)
        return SignedShareRequest(request: body, signature: .init(challenge: challenge, pass: pass, assertion: assertion))
    }
    private static var checking: Task<(id: String, pass: Data), Error>? = nil
    private static func checkedKey(server: some AppSignatureServer) async throws -> (id: String, pass: Data) {
        if let known = self.saved, let pass = known.pass {
            return (known.id, pass)
        }
        // A link and a ticket can both be first
        if let checking = self.checking {
            return try await checking.value
        }
        let checking = Task { try await self.newKey(server: server) }
        self.checking = checking
        defer {
            self.checking = nil
        }
        return try await checking.value
    }
    private static func newKey(server: some AppSignatureServer) async throws -> (id: String, pass: Data) {
        let id: String
        if let known = self.saved {
            id = known.id
        } else {
            id = try await DCAppAttestService.shared.generateKey()
            self.saved = Key(id: id)
        }
        let challenge = try await server.challenge()
        let attestation = try await DCAppAttestService.shared.attestKey(id, clientDataHash: Data(SHA256.hash(data: Data(challenge.utf8))))
        // Apple only vouches for a key once, so if the server doesn't hear about it, the next try needs a new one
        self.saved = nil
        let pass = try await server.pass(for: AppAttestation(keyID: id, challenge: challenge, attestation: attestation))
        self.saved = Key(id: id, pass: pass)
        return (id, pass)
    }
    
    // MARK: Tickets
    
    private static let ticketKey = "appTicket"
    private static var ticket: AppTicket? {
        get {
            return UserDefaults.standard.data(forKey: self.ticketKey).flatMap({ try? JSONDecoder().decode(AppTicket.self, from: $0) })
        }
        set {
            UserDefaults.standard.set(newValue.flatMap({ try? JSONEncoder().encode($0) }), forKey: self.ticketKey)
        }
    }
    private static var getting: Task<String?, Never>? = nil
    /// Not before then, after it didn't work.
    private static var nextTry = Date.distantPast
    
    /// Goes with everything that is only for real copies of the app. Nil if there is none right now: the server may answer without it.
    static func ticket(from server: some AppSignatureServer) async -> String? {
        let left = self.ticket.map({ Double($0.expires) - Date.now.timeIntervalSince1970 }) ?? 0
        guard let ticket = self.ticket, left > 60 else {
            return await self.newTicket(from: server)
        }
        if (left < 12 * 60 * 60) {
            // Ahead of time, so that nobody has to wait for it
            Task {
                await self.newTicket(from: server)
            }
        }
        return ticket.ticket
    }
    /// The server doesn't take this one anymore.
    static func forget(ticket: String) {
        if (self.ticket?.ticket == ticket) {
            self.ticket = nil
        }
    }
    @discardableResult
    private static func newTicket(from server: some AppSignatureServer) async -> String? {
        if let getting = self.getting {
            return await getting.value
        }
        guard DCAppAttestService.shared.isSupported, self.nextTry.timeIntervalSinceNow < 0 else {
            return nil
        }
        let getting = Task { () -> String? in
            do {
                let ticket = try await self.send(AppTicket.request, to: server, { try await server.ticket(for: $0) })
                self.ticket = ticket
                return ticket.ticket
            } catch {
                print("error getting a ticket", error)
                // Without signal it can work again any moment. Otherwise Apple or the server needs a while
                let isOffline = (error as? URLError).map({ $0.userInfo[self.statusKey] == nil }) ?? false
                self.nextTry = .now + (isOffline ? 15 : 5 * 60)
                return nil
            }
        }
        self.getting = getting
        defer {
            self.getting = nil
        }
        return await getting.value
    }
}
