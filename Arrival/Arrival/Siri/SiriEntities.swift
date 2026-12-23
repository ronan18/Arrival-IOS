//
//  SiriEntities.swift
//  Arrival
//

import AppIntents
import ArrivalCore
import ArrivalGTFS
import CoreLocation
import CoreSpotlight

// What Siri, Spotlight and Shortcuts know about BART.

@available(iOS 27.0, *)
struct StationEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Station", numericFormat: "\(placeholder: .int) BART stations", synonyms: ["Station", "Train Station", "Stop"])
    static let defaultQuery = StationQuery()
    
    let id: String
    @Property(title: "Name")
    var name: String
    @Property(title: "Lines")
    var lines: [String]
    private let otherNames: [String]
    private let latitude: Double?
    private let longitude: Double?
    
    init(_ station: Stop) {
        self.id = station.stopId
        self.otherNames = station.otherNames
        self.latitude = station.location?.coordinate.latitude
        self.longitude = station.location?.coordinate.longitude
        self.name = station.shortName
        self.lines = ArrivalDataManager.shared.lines(stopId: station.stopId).compactMap({ $0.lineName })
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.name)", subtitle: "BART station", image: .init(systemName: "tram.fill"), synonyms: self.otherNames.map({ "\($0)" }))
    }
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = self.defaultAttributeSet
        attributes.contentDescription = self.lines.isEmpty ? "BART station" : "BART station on the \(self.lines.joined(separator: ", ")) \(self.lines.count == 1 ? "line" : "lines")"
        attributes.keywords = self.otherNames + ["BART", "train", self.id]
        attributes.latitude = self.latitude.map({ NSNumber(value: $0) })
        attributes.longitude = self.longitude.map({ NSNumber(value: $0) })
        return attributes
    }
    /// The station itself. It can be gone if BART's schedule changed.
    func stop() throws -> Stop {
        guard let stop = ArrivalDataManager.shared.stations.byStopID(self.id) else {
            throw SiriError.noStation
        }
        return stop
    }
}

@available(iOS 27.0, *)
struct StationQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [StationEntity] {
        try await ArrivalDataManager.shared.prepare()
        return identifiers.compactMap({ ArrivalDataManager.shared.stations.byStopID($0) }).map(StationEntity.init)
    }
    func entities(matching string: String) async throws -> [StationEntity] {
        try await ArrivalDataManager.shared.prepare()
        return StationSearch.spoken(ArrivalDataManager.shared.stations.all, string).map(StationEntity.init)
    }
    func suggestedEntities() async throws -> [StationEntity] {
        try await ArrivalDataManager.shared.prepare()
        return ArrivalDataManager.shared.stations.all.map(StationEntity.init)
    }
}

/// A train that is about to leave a station.
@available(iOS 27.0, *)
struct TrainEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Train", numericFormat: "\(placeholder: .int) BART trains")
    static let defaultQuery = TrainQuery()
    
    let id: String
    @Property(title: "Destination")
    var destination: String
    @Property(title: "Station")
    var station: String
    @Property(title: "Departure Time")
    var departs: Date
    @Property(title: "Is Live")
    var isLive: Bool
    let routeColor: String?
    
    init(_ departure: Departure) {
        self.id = departure.id
        self.routeColor = departure.routeColor
        self.destination = departure.destination
        self.station = ArrivalDataManager.shared.stations.byStopID(departure.stationId)?.shortName ?? ""
        self.departs = departure.time
        self.isLive = departure.isLive
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.destination) train", subtitle: "Leaves \(self.station) at \(self.departs.bayTime)", image: .init(systemName: "tram.fill"))
    }
}

@available(iOS 27.0, *)
struct TrainQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TrainEntity] {
        try await ArrivalDataManager.shared.prepare()
        var trains: [TrainEntity] = []
        for id in identifiers {
            if let departure = await ArrivalDataManager.shared.departure(id: id) {
                trains.append(TrainEntity(departure))
            }
        }
        return trains
    }
}

@available(iOS 27.0, *)
struct AlertEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Alert", numericFormat: "\(placeholder: .int) BART alerts", synonyms: ["Delay", "Service Advisory"])
    static let defaultQuery = AlertQuery()
    
    let id: String
    @Property(title: "Title")
    var title: String
    @Property(title: "Text")
    var text: String
    @Property(title: "Link")
    var link: URL?
    
    init(_ alert: BARTAlert) {
        self.id = alert.id
        self.title = alert.title ?? "BART Alert"
        self.text = alert.text
        self.link = alert.link
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.title)", subtitle: "\(self.text)", image: .init(systemName: "exclamationmark.triangle.fill"))
    }
}

@available(iOS 27.0, *)
struct AlertQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AlertEntity] {
        return await BARTAlert.current().alerts.filter({ identifiers.contains($0.id) }).map(AlertEntity.init)
    }
    func suggestedEntities() async throws -> [AlertEntity] {
        return await BARTAlert.current().alerts.map(AlertEntity.init)
    }
}

/// A trip that was just planned.
@available(iOS 27.0, *)
struct TripEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Trip", numericFormat: "\(placeholder: .int) BART trips")
    
    @Property(title: "From")
    var from: String
    @Property(title: "To")
    var to: String
    @Property(title: "Departure Time")
    var departs: Date
    @Property(title: "Arrival Time")
    var arrives: Date
    @Property(title: "First Train")
    var train: String
    @Property(title: "Changes")
    var changes: [String]
    
    init() {}
    init(_ journey: Journey) {
        self.from = journey.from
        self.to = journey.to
        self.departs = journey.departs
        self.arrives = journey.arrives
        self.train = journey.destination
        self.changes = journey.changes
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.from) to \(self.to)", subtitle: "\(self.departs.bayTime) to \(self.arrives.bayTime)", image: .init(systemName: "tram.fill"))
    }
}

@available(iOS 27.0, *)
enum DirectionOption: String, AppEnum {
    case north
    case south
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Train Direction"
    static let caseDisplayRepresentations: [DirectionOption: DisplayRepresentation] = [.north: "Northbound", .south: "Southbound"]
    var direction: TrainDirection {
        return self == .north ? .north : .south
    }
}

enum SiriError: Error, CustomLocalizedStringResourceConvertible {
    case noStation
    case noAlerts
    case sameStation
    case tooLate
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noStation:
            return "BART's schedule doesn't have that station."
        case .noAlerts:
            return "I couldn't reach BART to check for alerts."
        case .sameStation:
            return "That trip starts and ends at the same station."
        case .tooLate:
            return "That time has already passed."
        }
    }
}

extension BARTAlert {
    /// The alerts right now, or the last ones known if BART can't be reached.
    static func current() async -> (alerts: [BARTAlert], isCurrent: Bool, isKnown: Bool) {
        if let alerts = try? await ArrivalDataManager.shared.rt.getAlerts() {
            return (alerts, true, true)
        }
        let saved = await ArrivalDataManager.shared.rt.savedAlerts()
        return (saved ?? [], false, saved != nil)
    }
}
private extension Route {
    /// For example "Yellow". BART has one route for each direction, such as "Yellow-N".
    var lineName: String? {
        return self.routeShortName?.split(separator: "-").first.map(String.init)
    }
}
