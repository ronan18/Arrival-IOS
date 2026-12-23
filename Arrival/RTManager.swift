//
//  RTManager.swift
//  ArrivalCore
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import ArrivalGTFS

public enum ApiError: Error {
    case not200
}

/// How an attempt to get BART's latest predictions went.
enum RealtimeResult {
    case updated
    case offline
    /// There is a connection, but BART didn't answer or sent something that can't be used.
    case failed
}

public class RTManager {
    var handle: (TransitRealtime_FeedMessage) async ->()
    private var tripUpdateURL = URL(string: "https://api.bart.gov/gtfsrt/tripupdate.aspx")!
    private var alertsURL = URL(string: "https://api.bart.gov/gtfsrt/alerts.aspx")!
    private let session: URLSession
    /// Keeps what BART sent last, for when there is no connection.
    private let directory: URL?
    
    public init(directory: URL? = nil, session: URLSession = .shared) {
        self.handle = {i in}
        self.directory = directory
        self.session = session
    }
    func setHandler(handle: @escaping (TransitRealtime_FeedMessage) async ->()) {
        self.handle = handle
    }
    /// Always asks BART, and gives up before the next refresh is due.
    private func download(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await self.session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
          
            throw ApiError.not200
            }

            return data
     
    }
    func update() async -> RealtimeResult {
        do {
            let data = try await self.download(self.tripUpdateURL)
            let feedMessage = try TransitRealtime_FeedMessage(serializedData: data)
            await self.handle(feedMessage)
            self.save(data, as: "trips.pb")
            return .updated
        } catch let error as URLError where Self.offlineErrors.contains(error.code) {
            return .offline
        } catch {
            print("error getting realtime updates", error)
            return .failed
        }
    }
    private static let offlineErrors: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
    
    /// Uses the predictions that were saved last, however old they are.
    func useSaved() async {
        guard let data = self.saved("trips.pb"), let feedMessage = try? TransitRealtime_FeedMessage(serializedData: data) else {
            return
        }
        await self.handle(feedMessage)
    }
    public func getAlerts() async throws -> [BARTAlert] {
        let data = try await self.download(self.alertsURL)
        let alerts = try BARTAlert.alerts(in: data)
        self.save(data, as: "alerts.pb")
        return alerts
    }
    /// The alerts that were saved last, without ones that have ended since. Nil if they are from too long ago.
    public func savedAlerts() async -> [BARTAlert]? {
        guard let file = self.directory?.appendingPathComponent("alerts.pb"),
              let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              changed.timeIntervalSinceNow > -12 * 60 * 60, let data = self.saved("alerts.pb") else {
            return nil
        }
        return try? BARTAlert.alerts(in: data)
    }
    
    private func save(_ data: Data, as name: String) {
        guard let directory = self.directory else {
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
    private func saved(_ name: String) -> Data? {
        return self.directory.flatMap({ try? Data(contentsOf: $0.appendingPathComponent(name)) })
    }
    
}
