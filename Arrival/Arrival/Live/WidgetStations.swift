//
//  WidgetStations.swift
//  Arrival
//

import AppIntents
import Foundation
import WidgetKit

// Lets people pick the station of a widget. The app and the widgets both include this file: the widgets to ask, and the app
// to know which ones were picked.

/// The stations to pick from. Widgets can't load the schedule, so the app leaves a list for them.
struct WidgetStations: Codable {
    struct Item: Codable {
        /// Such as "ROCK".
        let id: String
        let name: String
        /// What else people call it, to search for.
        let otherNames: [String]
    }
    let made: Date
    let stations: [Item]
    
    static var directory: URL? {
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.ronanfuruta.arrival")?.appendingPathComponent("Widgets", isDirectory: true)
    }
    static func saved() -> WidgetStations? {
        return self.directory.flatMap({ try? Data(contentsOf: $0.appendingPathComponent("stations.json")) }).flatMap({ try? JSONDecoder().decode(WidgetStations.self, from: $0) })
    }
    func save() throws {
        try Self.write(self, to: Self.directory?.appendingPathComponent("stations.json"))
    }
    static func write(_ value: some Encodable, to file: URL?) throws {
        guard let file = file else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Widgets are also drawn while the phone is locked
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

@available(iOS 17.0, *)
struct WidgetStationEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Station")
    static let defaultQuery = WidgetStationQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.name)")
    }
}

@available(iOS 17.0, *)
struct WidgetStationQuery: EntityStringQuery {
    private var stations: [WidgetStations.Item] {
        return (WidgetStations.saved()?.stations ?? []).sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }
    private func entities(_ stations: [WidgetStations.Item]) -> [WidgetStationEntity] {
        return stations.map({ WidgetStationEntity(id: $0.id, name: $0.name) })
    }
    func entities(for identifiers: [String]) async throws -> [WidgetStationEntity] {
        return self.entities(self.stations.filter({ identifiers.contains($0.id) }))
    }
    func suggestedEntities() async throws -> [WidgetStationEntity] {
        return self.entities(self.stations)
    }
    func entities(matching text: String) async throws -> [WidgetStationEntity] {
        return self.entities(self.stations.filter({station in
            return ([station.id, station.name] + station.otherNames).contains(where: { $0.localizedStandardContains(text) })
        }))
    }
}

@available(iOS 17.0, *)
enum WidgetDirection: String, AppEnum {
    case automatic, both, north, south
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Direction")
    static let caseDisplayRepresentations: [WidgetDirection: DisplayRepresentation] = [
        .automatic: "Automatic", .both: "Both", .north: "Northbound", .south: "Southbound"
    ]
}

/// What someone can change about a station's widget.
@available(iOS 17.0, *)
struct StationWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Station"
    static let description = IntentDescription("Shows the next trains at a station.")
    static let isDiscoverable = false
    
    /// Nil to go by habits.
    @Parameter(title: "Station", description: "Leave this empty to show the one you are likely to need.")
    var station: WidgetStationEntity?
    @Parameter(title: "Direction", default: .automatic)
    var direction: WidgetDirection
    
    /// The trains to show.
    func snapshot() -> WidgetSnapshot? {
        var snapshot = WidgetSnapshot.saved(station: self.station?.id)
        switch self.direction {
        case .automatic:
            break
        case .both:
            snapshot?.station?.direction = nil
        case .north:
            snapshot?.station?.direction = "Northbound"
        case .south:
            snapshot?.station?.direction = "Southbound"
        }
        return snapshot
    }
}

extension WidgetInfo {
    /// The station that someone picked for this widget.
    var chosenStation: String? {
        guard #available(iOS 17.0, *), self.kind == WidgetKind.station else {
            return nil
        }
        return self.widgetConfigurationIntent(of: StationWidgetIntent.self)?.station?.id
    }
}
