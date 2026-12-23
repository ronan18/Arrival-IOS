//
//  BARTAlert.swift
//  ArrivalCore
//

import Foundation
import ArrivalGTFS

/// A service advisory from BART, such as a delay.
public struct BARTAlert: Identifiable, Equatable, Sendable {
    public let id: String
    /// nil when BART only gives its usual "BART.gov Alert" heading.
    public let title: String?
    public let text: String
    public let link: URL?
    
    /// - Returns: nil if there is nothing to show right now.
    init?(id: String, alert: TransitRealtime_Alert, at date: Date) {
        let time = date.timeIntervalSince1970
        let isActive = alert.activePeriod.isEmpty || alert.activePeriod.contains(where: {period in
            return (!period.hasStart || Double(period.start) <= time) && (!period.hasEnd || time < Double(period.end))
        })
        let title = Self.english(alert.headerText)
        let text = Self.english(alert.descriptionText) ?? title
        // BART's advisories can say that there are none
        guard isActive, let text = text, !text.lowercased().hasPrefix("no delays reported") else {
            return nil
        }
        self.id = id
        self.title = title == "BART.gov Alert" || title == text ? nil : title
        self.text = text
        self.link = Self.english(alert.url).flatMap({ URL(string: $0) })
    }
    
    /// Reads BART's realtime alerts feed.
    static func alerts(in feed: Data, at date: Date = Date()) throws -> [BARTAlert] {
        return try TransitRealtime_FeedMessage(serializedData: feed).entity.compactMap({entity in
            guard entity.hasAlert else {
                return nil
            }
            return BARTAlert(id: entity.id, alert: entity.alert, at: date)
        })
    }
    private static func english(_ string: TransitRealtime_TranslatedString) -> String? {
        let translation = string.translation.first(where: { $0.language.lowercased().hasPrefix("en") }) ?? string.translation.first
        guard let text = translation?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}

/// Remembers which alerts have been looked at. An alert that BART rewrites counts as a new one.
public struct SeenAlerts {
    private static let key = "seenAlerts"
    private let defaults: UserDefaults
    
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
    
    public func hasUnseen(in alerts: [BARTAlert]) -> Bool {
        return !Set(alerts.map(Self.content(of:))).isSubset(of: self.seen)
    }
    public func markSeen(_ alerts: [BARTAlert]) {
        self.defaults.set(Array(self.seen.union(alerts.map(Self.content(of:)))), forKey: Self.key)
    }
    /// Forgets alerts that have ended, so that one with the same words counts as new if it comes back.
    public func forgetAll(except alerts: [BARTAlert]) {
        self.defaults.set(Array(self.seen.intersection(alerts.map(Self.content(of:)))), forKey: Self.key)
    }
    private var seen: Set<String> {
        return Set(self.defaults.stringArray(forKey: Self.key) ?? [])
    }
    private static func content(of alert: BARTAlert) -> String {
        return (alert.title ?? "") + "\n" + alert.text
    }
}
