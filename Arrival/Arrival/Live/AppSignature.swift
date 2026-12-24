//
//  AppSignature.swift
//  Arrival
//

import ArrivalLive
import CryptoKit
import DeviceCheck
import Foundation

/// Shows the server that a link is made by a real copy of Arrival, with Apple's App Attest.
///
/// This copy has a key in the phone's security chip. Apple vouches for it once, the server answers with a pass, and after that
/// the key signs every link. It says nothing about who someone is, and the server doesn't keep it.
@MainActor
enum AppSignature {
    private struct Key: Codable {
        let id: String
        /// Nil until the server has checked it.
        var pass: Data?
    }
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
    static func send<Answer>(_ request: ShareRequest, to server: LiveServer, _ send: (SignedShareRequest) async throws -> Answer) async throws -> Answer {
        let body = try JSONEncoder().encode(request)
        guard DCAppAttestService.shared.isSupported else {
            // Only a server for testing takes this
            return try await send(SignedShareRequest(request: body, signature: nil))
        }
        do {
            return try await send(try await self.signed(body, server: server))
        } catch where self.isKeyBad(error) {
            self.saved = nil
            return try await send(try await self.signed(body, server: server))
        }
    }
    private static func isKeyBad(_ error: Error) -> Bool {
        if let error = error as? DCError {
            // Apple can't be reached, so the same key is for next time
            return error.code != .serverUnavailable
        }
        return (error as? URLError)?.userInfo[LiveServer.statusKey] as? Int == 401
    }
    
    private static func signed(_ body: Data, server: LiveServer) async throws -> SignedShareRequest {
        let (id, pass) = try await self.checkedKey(server: server)
        let challenge = try await server.challenge()
        let hash = Data(SHA256.hash(data: SignedShareRequest.signed(body, challenge: challenge)))
        let assertion = try await DCAppAttestService.shared.generateAssertion(id, clientDataHash: hash)
        return SignedShareRequest(request: body, signature: .init(challenge: challenge, pass: pass, assertion: assertion))
    }
    private static func checkedKey(server: LiveServer) async throws -> (id: String, pass: Data) {
        if let known = self.saved, let pass = known.pass {
            return (known.id, pass)
        }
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
}
