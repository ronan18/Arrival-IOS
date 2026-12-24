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

@available(iOS 27.0, macOS 27.0, *)
struct StationEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Station", numericFormat: "\(placeholder: .int) BART stations", synonyms: ["Station", "Train Station", "Stop"])
    static let defaultQuery = StationQuery()
    
    let id: String
    @Property(title: "Name", description: "The station's name.")
    var name: String
    @Property(title: "Lines", description: "The colors of the BART lines that stop at the station.")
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

@available(iOS 27.0, macOS 27.0, *)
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
@available(iOS 27.0, macOS 27.0, *)
struct TrainEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Train", numericFormat: "\(placeholder: .int) BART trains")
    static let defaultQuery = TrainQuery()
    
    let id: String
    @Property(title: "Destination", description: "The last station the train goes to.")
    var destination: String
    @Property(title: "Station", description: "The station the train leaves from.")
    var station: String
    @Property(title: "Departure Time", description: "When the train leaves the station.")
    var departs: Date
    @Property(title: "Is Live", description: "Whether the departure time is a live prediction instead of the schedule.")
    var isLive: Bool
    @Property(title: "Line", description: "The color of the BART line the train is on, which is what the line is called.")
    var line: String?
    let routeColor: String?
    
    init(_ departure: Departure) {
        self.id = departure.id
        self.routeColor = departure.routeColor
        self.destination = departure.destination
        self.station = ArrivalDataManager.shared.stations.byStopID(departure.stationId)?.shortName ?? ""
        self.departs = departure.time
        self.isLive = departure.isLive
        self.line = departure.line?.rawValue.capitalized
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.destination) train", subtitle: "\(self.line.map({ "\($0) line, leaves" }) ?? "Leaves") \(self.station) at \(self.departs.bayTime)", image: .init(systemName: "tram.fill"))
    }
}

@available(iOS 27.0, macOS 27.0, *)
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

@available(iOS 27.0, macOS 27.0, *)
struct AlertEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Alert", numericFormat: "\(placeholder: .int) BART alerts", synonyms: ["Delay", "Service Advisory"])
    static let defaultQuery = AlertQuery()
    
    let id: String
    @Property(title: "Title", description: "The alert's title.")
    var title: String
    @Property(title: "Text", description: "What the alert says.")
    var text: String
    @Property(title: "Link", description: "A page with more about the alert.")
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

@available(iOS 27.0, macOS 27.0, *)
struct AlertQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AlertEntity] {
        return await BARTAlert.current().alerts.filter({ identifiers.contains($0.id) }).map(AlertEntity.init)
    }
    func suggestedEntities() async throws -> [AlertEntity] {
        return await BARTAlert.current().alerts.map(AlertEntity.init)
    }
}

/// A trip that was just planned.
@available(iOS 27.0, macOS 27.0, *)
struct TripEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "BART Trip", numericFormat: "\(placeholder: .int) BART trips")
    
    @Property(title: "From", description: "The station the trip starts at.")
    var from: String
    @Property(title: "To", description: "The station the trip ends at.")
    var to: String
    @Property(title: "Departure Time", description: "When the first train leaves.")
    var departs: Date
    @Property(title: "Arrival Time", description: "When the trip gets to its last station.")
    var arrives: Date
    @Property(title: "First Train", description: "The destination of the first train to take.")
    var train: String
    @Property(title: "Changes", description: "Where to change trains, if anywhere.")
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

@available(iOS 27.0, macOS 27.0, *)
enum DirectionOption: String, AppEnum {
    case north
    case south
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Train Direction"
    static let caseDisplayRepresentations: [DirectionOption: DisplayRepresentation] = [.north: "Northbound", .south: "Southbound"]
    var direction: TrainDirection {
        return self == .north ? .north : .south
    }
}

@available(iOS 27.0, macOS 27.0, *)
enum LineOption: String, AppEnum {
    case yellow
    case orange
    case green
    case red
    case blue
    case beige
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "BART Line"
    static let caseDisplayRepresentations: [LineOption: DisplayRepresentation] = [
        .yellow: DisplayRepresentation(title: "Yellow", synonyms: ["Yellow Line"]),
        .orange: DisplayRepresentation(title: "Orange", synonyms: ["Orange Line"]),
        .green: DisplayRepresentation(title: "Green", synonyms: ["Green Line"]),
        .red: DisplayRepresentation(title: "Red", synonyms: ["Red Line"]),
        .blue: DisplayRepresentation(title: "Blue", synonyms: ["Blue Line"]),
        .beige: DisplayRepresentation(title: "Beige", synonyms: ["Beige Line", "Oakland Airport Connector", "Oakland Airport"])
    ]
    var line: BARTLine {
        return BARTLine(rawValue: self.rawValue)!
    }
}

enum SiriError: Error, CustomLocalizedStringResourceConvertible {
    case noStation
    case noAlerts
    case sameStation
    case tooLate
    case noTrip
    case noWay
    case notStarted
    case schedule(ScheduleProblem)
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
        case .noTrip:
            return "You're not on a trip in Arrival."
        case .noWay:
            return "I couldn't find a trip there right now."
        case .notStarted:
            return "That trip couldn't be started."
        case .schedule(let problem):
            return "\(SpokenAnswer.problem(problem))"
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

// Describes properties to Siri from iOS 27.3, which is the first version that can. Before that they only have a title.
@available(iOS 27.0, macOS 27.0, *)
extension EntityProperty {
    convenience init(title: LocalizedStringResource, description: LocalizedStringResource) where Value.ValueType == String {
        if #available(iOS 27.3, macOS 27.3, *) {
            self.init(title: title, description: description, authenticationPolicy: nil, visibility: nil)
        } else {
            self.init(title: title)
        }
    }
    convenience init(title: LocalizedStringResource, description: LocalizedStringResource) where Value.ValueType == Date {
        if #available(iOS 27.3, macOS 27.3, *) {
            self.init(title: title, description: description, authenticationPolicy: nil, visibility: nil)
        } else {
            self.init(title: title)
        }
    }
    convenience init(title: LocalizedStringResource, description: LocalizedStringResource) where Value.ValueType == Bool {
        if #available(iOS 27.3, macOS 27.3, *) {
            self.init(title: title, description: description, authenticationPolicy: nil, visibility: nil)
        } else {
            self.init(title: title)
        }
    }
    convenience init(title: LocalizedStringResource, description: LocalizedStringResource) where Value.ValueType == URL {
        if #available(iOS 27.3, macOS 27.3, *) {
            self.init(title: title, description: description, authenticationPolicy: nil, visibility: nil)
        } else {
            self.init(title: title)
        }
    }
}
