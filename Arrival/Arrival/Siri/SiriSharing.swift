//
//  SiriSharing.swift
//  Arrival
//

import AppIntents
import ArrivalCore
import ArrivalGTFS
import CoreSpotlight

/// Tells iOS about the stations there are and the ones someone uses, so Siri and Spotlight can suggest them.
@MainActor
enum SiriSharing {
    /// Whether to share what someone looks up. The stations themselves are always in Spotlight.
    static let key = "shareWithSiri"
    static var isOn: Bool {
        return UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }
    private static var lastShared: [String: Date] = [:]
    
    /// Call when someone chooses to look at a station's trains.
    static func looked(at station: Stop) {
        guard #available(iOS 27.0, macOS 27.0, *), Self.isWorthSharing(station.stopId) else {
            return
        }
        let intent = NextTrainsIntent()
        intent.station = StationEntity(station)
        intent.donate()
    }
    /// Call when someone chooses a trip.
    static func planned(from: Stop, to: Stop) {
        guard #available(iOS 27.0, macOS 27.0, *), Self.isWorthSharing(from.stopId + to.stopId) else {
            return
        }
        let intent = PlanTripIntent()
        intent.start = StationEntity(from)
        intent.destination = StationEntity(to)
        intent.donate()
    }
    /// iOS ignores apps that share too much, so going back and forth only counts once.
    private static func isWorthSharing(_ choice: String) -> Bool {
        guard Self.isOn, Self.lastShared[choice].map({ $0.timeIntervalSinceNow < -30 * 60 }) ?? true else {
            return false
        }
        Self.lastShared[choice] = .now
        return true
    }
    /// Forgets everything that was shared.
    static func forget() async {
        Self.lastShared = [:]
        guard #available(iOS 27.0, macOS 27.0, *) else {
            return
        }
        do {
            try await IntentDonationManager.shared.deleteDonations(matching: .intentType(NextTrainsIntent.self))
            try await IntentDonationManager.shared.deleteDonations(matching: .intentType(PlanTripIntent.self))
        } catch {
            print("error deleting donations", error)
        }
    }
    
    /// Puts the stations in Spotlight and Siri's phrases. Call when they have loaded or changed.
    static func shareStations(_ stations: [Stop]) async {
        guard #available(iOS 27.0, macOS 27.0, *), !stations.isEmpty else {
            return
        }
        ArrivalShortcuts.updateAppShortcutParameters()
        do {
            let entities = stations.map(StationEntity.init)
            try await CSSearchableIndex.default().deleteAppEntities(ofType: StationEntity.self)
            try await CSSearchableIndex.default().indexAppEntities(entities)
        } catch {
            print("error adding stations to spotlight", error)
        }
    }
}
