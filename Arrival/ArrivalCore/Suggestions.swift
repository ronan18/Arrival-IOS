//
//  Suggestions.swift
//  ArrivalCore
//

import Foundation
import CoreLocation
import ArrivalGTFS
import ArrivalLive
#if canImport(CreateML) && !targetEnvironment(simulator)
import CoreML
import CreateML
import TabularData
#endif

public enum TrainDirection: String, Codable, Sendable {
    case north
    case south
}

/// Learns which destination and train direction someone usually chooses. Everything stays on this device.
public actor SuggestionService {
    public static let shared = SuggestionService(directory: ArrivalDataManager.sharedDirectory)
    
    struct Event: Codable, Equatable {
        let from: String
        /// The destination station, or the direction.
        let choice: String
        let date: Date
        /// Direction choices only: one is kept for each station each time the app is opened.
        var session: String? = nil
    }
    
    /// One of the two things being learned.
    private struct Memory {
        let file: URL
        var events: [Event]
        var classifier: ChoiceClassifier?
        var needsTraining = true
        
        mutating func train() {
            guard self.needsTraining else {
                return
            }
            self.classifier = ChoiceClassifier(self.events)
            self.needsTraining = false
        }
        mutating func replace(_ events: [Event]) {
            // Recent habits matter most, and this keeps training quick
            self.events = events.suffix(1000)
            self.needsTraining = true
            try? JSONEncoder().encode(self.events).write(to: self.file, options: .atomic)
        }
    }
    
    private var destinations: Memory
    private var directions: Memory
    /// What works best for how this person travels.
    private var settings: TripHabits.Settings
    private let settingsFile: URL
    
    init(directory: URL) {
        self.settingsFile = directory.appendingPathComponent("habitSettings.json")
        self.settings = (try? Data(contentsOf: self.settingsFile)).flatMap({ try? JSONDecoder().decode(TripHabits.Settings.self, from: $0) }) ?? TripHabits.Settings()
        let destinations = directory.appendingPathComponent("destinationChoices.json")
        let directions = directory.appendingPathComponent("directionChoices.json")
        // The first time, start from what earlier versions of Arrival learned. Their files are only read.
        self.destinations = Memory(file: destinations, events: Self.events(in: destinations) ?? Self.earlierEvents(in: directory.appendingPathComponent("tripEvents.json")))
        self.directions = Memory(file: directions, events: Self.events(in: directions) ?? Self.earlierEvents(in: directory.appendingPathComponent("directionFilterEvents.json")))
    }
    
    public var destinationCount: Int {
        return self.destinations.events.count
    }
    public var directionCount: Int {
        return self.directions.events.count
    }
    
    public func logDestination(from: String, to: String, date: Date = Date()) {
        self.destinations.replace(self.destinations.events + [Event(from: from, choice: to, date: date)])
    }
    public func logDirection(from: String, direction: TrainDirection, session: UUID, date: Date = Date()) {
        let earlier = self.directions.events.filter({ $0.from != from || $0.session != session.uuidString })
        self.directions.replace(earlier + [Event(from: from, choice: direction.rawValue, date: date, session: session.uuidString)])
    }
    
    /// Destinations chosen before, with the most likely first.
    public func likelyDestinations(from: String, at date: Date = Date()) -> [String] {
        self.destinations.train()
        let chances = self.destinations.classifier?.chances(from: from, at: date) ?? [:]
        return chances.filter({ $0.key != from }).sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).map({ $0.key })
    }
    /// The direction someone is likely to want, or nil if they haven't chosen one at this station before.
    public func likelyDirection(from: String, at date: Date = Date()) -> TrainDirection? {
        guard self.directions.events.contains(where: { $0.from == from }) else {
            return nil
        }
        self.directions.train()
        let chances = self.directions.classifier?.chances(from: from, at: date) ?? [:]
        return chances.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }).flatMap({ TrainDirection(rawValue: $0.key) })
    }
    
    /// The trips someone is likely to take soon, soonest first. Empty until there are habits to go by.
    public func forecast(from now: Date = .now, days: Int = 4) -> [TripForecast] {
        return TripHabits(self.destinations.events, directions: self.directions.events, settings: self.settings).forecast(from: now, days: days)
    }
    
    /// How good the forecasts for the days before today were. Every day only has to be reviewed once.
    public func reviews(after last: Date?, now: Date = .now) -> [TripReview] {
        return TripHabits.reviews(self.destinations.events, directions: self.directions.events, settings: self.settings, after: last, now: now, atMost: 13)
    }
    /// Learns from how good the forecasts were. Call after `reviews(after:)`, so that those are about what was really used.
    /// Takes a moment, so nothing waits for it, and once a day is enough.
    public func tune(now: Date = .now) async {
        let events = self.destinations.events, directions = self.directions.events, current = self.settings
        let tuned = await Task.detached(priority: .utility) {
            TripHabits.tuned(events, directions: directions, current: current, now: now)
        }.value
        // Not if everything was reset in the meantime
        guard !self.destinations.events.isEmpty, tuned != current else {
            return
        }
        self.use(tuned)
    }
    private func use(_ settings: TripHabits.Settings) {
        self.settings = settings
        try? JSONEncoder().encode(settings).write(to: self.settingsFile, options: .atomic)
    }
    /// Goes up when forecasts are made differently.
    public static let forecastVersion = TripHabits.version
    
    public func resetDestinations() {
        self.destinations.replace([])
        self.use(TripHabits.Settings())
    }
    public func resetDirections() {
        self.directions.replace([])
    }
    
    private static func events(in file: URL) -> [Event]? {
        guard let data = try? Data(contentsOf: file) else {
            return nil
        }
        return try? JSONDecoder().decode([Event].self, from: data)
    }
    private static func earlierEvents(in file: URL) -> [Event] {
        struct EarlierEvent: Decodable {
            struct Station: Decodable {
                let abbr: String
            }
            let fromStation: Station
            let toStation: Station?
            let direction: String?
            let date: Date
            let sessionID: String?
        }
        guard let data = try? Data(contentsOf: file), let events = try? JSONDecoder().decode([EarlierEvent].self, from: data) else {
            return []
        }
        return events.compactMap({event in
            guard let choice = event.toStation?.abbr ?? event.direction else {
                return nil
            }
            return Event(from: event.fromStation.abbr, choice: choice, date: event.date, session: event.sessionID)
        })
    }
}

/// Predicts a choice from the station, month, day of the week and hour.
///
/// Uses a logistic regression trained on this device. When there is too little to train on, and in the simulator
/// where Create ML isn't available, it counts past choices instead and favors ones made in similar circumstances.
struct ChoiceClassifier {
    private struct Moment {
        let month: Int
        let weekday: Int
        let hour: Int
        var isWeekend: Bool {
            return self.weekday == 1 || self.weekday == 7
        }
        init(_ date: Date) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            let parts = calendar.dateComponents([.month, .weekday, .hour], from: date)
            self.month = parts.month!
            self.weekday = parts.weekday!
            self.hour = parts.hour!
        }
    }
    
    private let events: [(from: String, choice: String, moment: Moment)]
    
    init?(_ events: [SuggestionService.Event]) {
        guard !events.isEmpty else {
            return nil
        }
        self.events = events.map({ ($0.from, $0.choice, Moment($0.date)) })
        #if canImport(CreateML) && !targetEnvironment(simulator)
        self.model = Self.train(self.events)
        #endif
    }
    
    /// How likely each choice is, adding up to 1.
    func chances(from: String, at date: Date) -> [String: Double] {
        let moment = Moment(date)
        #if canImport(CreateML) && !targetEnvironment(simulator)
        if let chances = self.modelChances(from: from, at: moment) {
            return chances
        }
        #endif
        var scores: [String: Double] = [:]
        for event in self.events {
            let hours = abs(event.moment.hour - moment.hour)
            var score = event.from == from ? 4.0 : 1.0
            score *= min(hours, 24 - hours) <= 2 ? 3 : 1
            score *= event.moment.isWeekend == moment.isWeekend ? 2 : 1
            scores[event.choice, default: 0] += score
        }
        let total = scores.values.reduce(0, +)
        return scores.mapValues({ $0 / total })
    }
    
    #if canImport(CreateML) && !targetEnvironment(simulator)
    private let model: MLModel?
    private static let minimumEvents = 10
    
    private static func train(_ events: [(from: String, choice: String, moment: Moment)]) -> MLModel? {
        guard events.count >= Self.minimumEvents, Set(events.map({ $0.choice })).count > 1 else {
            return nil
        }
        var table = DataFrame()
        table.append(column: Column(name: "month", contents: events.map({ $0.moment.month })))
        table.append(column: Column(name: "dayOfWeek", contents: events.map({ $0.moment.weekday })))
        table.append(column: Column(name: "hour", contents: events.map({ $0.moment.hour })))
        table.append(column: Column(name: "fromStation", contents: events.map({ $0.from })))
        table.append(column: Column(name: "choice", contents: events.map({ $0.choice })))
        // Every event is used to learn from, since holding some back could hide a rarely chosen station
        let parameters = MLLogisticRegressionClassifier.ModelParameters(validation: .none)
        return try? MLLogisticRegressionClassifier(trainingData: table, targetColumn: "choice", parameters: parameters).model
    }
    private func modelChances(from: String, at moment: Moment) -> [String: Double]? {
        guard let model = self.model,
              let input = try? MLDictionaryFeatureProvider(dictionary: ["month": moment.month, "dayOfWeek": moment.weekday, "hour": moment.hour, "fromStation": from]),
              let output = try? model.prediction(from: input),
              let name = model.modelDescription.predictedProbabilitiesName,
              let chances = output.featureValue(for: name)?.dictionaryValue as? [String: NSNumber] else {
            return nil
        }
        return chances.mapValues({ $0.doubleValue })
    }
    #endif
}

public extension Stop {
    /// The name to use where there isn't much room, such as "SFO Airport".
    var shortName: String {
        return LiveNames.station(self.stopId, name: self.stopName)
    }
    /// What else people call it, such as "Bay Point" for "Pittsburg / Bay Point".
    var otherNames: [String] {
        switch self.stopId {
        case "SFIA":
            return ["SFO", "San Francisco Airport", "San Francisco International Airport"]
        case "OAKL":
            return ["OAK", "Oakland Airport", "Oakland International Airport"]
        default:
            let parts = self.stopName.components(separatedBy: "/").map({ $0.trimmingCharacters(in: .whitespaces) })
            return parts.count > 1 ? parts.filter({ !$0.isEmpty }) : []
        }
    }
}

public extension Trip {
    /// Where the train is going, such as "SFO Airport". BART's name for it can list places on the way first.
    var destination: String {
        return LiveNames.destination(headsign: self.tripHeadsign)
    }
}

public enum StationSearch {
    /// The stations that match, in the same order, except that the station someone typed the abbreviation of is first.
    /// Finds names, airport codes and BART's own abbreviations, such as "EMBR".
    public static func results(_ stations: [Stop], for text: String) -> [Stop] {
        let text = Self.simplified(text)
        guard !text.isEmpty else {
            return stations
        }
        let exact = stations.filter({ Self.abbreviations(of: $0).contains(text) })
        return exact + stations.filter({station in
            return !exact.contains(station) && (station.otherNames.contains(where: { Self.simplified($0).contains(text) }) || Self.simplified(station.stopName).contains(text) || Self.simplified(station.shortName).contains(text) || Self.abbreviations(of: station).contains(where: { $0.hasPrefix(text) }))
        })
    }
    /// The stations someone could mean when they say a name, such as "the Embarcadero station".
    public static func spoken(_ stations: [Stop], _ text: String) -> [Stop] {
        let filler: Set<String> = ["the", "bart", "station", "stop"]
        let words = text.split(whereSeparator: { $0.isWhitespace }).filter({ !filler.contains($0.lowercased()) }).joined(separator: " ")
        let results = Self.simplified(words).isEmpty ? [] : Self.results(stations, for: words)
        // "SFO" is also in other names, but someone who says exactly that means the airport
        guard let first = results.first, Self.abbreviations(of: first).contains(Self.simplified(words)) || Self.simplified(first.stopName) == Self.simplified(words) else {
            return results
        }
        return [first]
    }
    private static func abbreviations(of station: Stop) -> [String] {
        let airports = ["SFIA": "sfo", "OAKL": "oak"]
        return [Self.simplified(station.stopId)] + [airports[station.stopId]].compactMap({ $0 })
    }
    /// Ignores case, accents, spaces and punctuation, so "pittsburg/bay" finds "Pittsburg / Bay Point".
    private static func simplified(_ text: String) -> String {
        return String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter({ $0.isLetter || $0.isNumber }))
    }
}

public extension TripTime {
    /// Times to offer for leaving, on the clock's 5 minutes: close together at first, then on the quarter and half hours.
    /// Starts around the first train, so that none of them are before there is one.
    static func leaving(from now: Date = .now, firstTrain: Date? = nil) -> [TripTime] {
        let soon = Self.rounded(now + 5 * 60, up: true, to: 5)
        let first = max(soon, firstTrain.map({ Self.rounded($0, up: false, to: 5) }) ?? soon)
        return Self.spread(from: first, steps: [(10, 5), (10, 15), (15, 15), (30, 30), (30, 30)]).map({ TripTime(type: .leave, time: $0) })
    }
    /// Times to offer for arriving, starting with the first one that can be made.
    static func arriving(earliest: Date) -> [TripTime] {
        return Self.spread(from: Self.rounded(earliest, up: true, to: 5), steps: [(10, 15), (15, 15), (15, 15), (30, 30), (30, 30)]).map({ TripTime(type: .arrive, time: $0) })
    }
    /// Each time is at least `gap` minutes after the one before, moved up to the clock's next multiple of `mark` minutes.
    private static func spread(from first: Date, steps: [(gap: Double, mark: Double)]) -> [Date] {
        return steps.reduce(into: [first], {times, step in
            times.append(Self.rounded(times.last! + step.gap * 60, up: true, to: step.mark))
        })
    }
    /// The Bay Area is whole hours from UTC, so this lines up with its clocks.
    private static func rounded(_ date: Date, up: Bool, to minutes: Double) -> Date {
        let parts = date.timeIntervalSince1970 / (minutes * 60)
        return Date(timeIntervalSince1970: parts.rounded(up ? .up : .down) * minutes * 60)
    }
}

/// The order stations are suggested in.
public enum StationOrder {
    /// Where to start: the closest station, or a fixed one without a location.
    public static func start(_ stations: [Stop], near location: CLLocation?) -> Stop? {
        guard location != nil else {
            return stations.first(where: { $0.stopId == "ROCK" }) ?? stations.first
        }
        return Self.origins(stations, near: location).first
    }
    /// Closest first, or unchanged if the location isn't known.
    public static func origins(_ stations: [Stop], near location: CLLocation?) -> [Stop] {
        guard let location = location else {
            return stations
        }
        return Self.sorted(stations, by: location)
    }
    /// Likely destinations first, then the stations around the likeliest one.
    /// With nothing to go on, stations further away come first since they are likelier to be worth a train.
    public static func destinations(_ stations: [Stop], from: Stop?, likely: [String], near location: CLLocation?) -> [Stop] {
        let others = stations.filter({ $0.stopId != from?.stopId })
        let suggested = likely.compactMap({ id in others.first(where: { $0.stopId == id }) })
        guard let first = suggested.first else {
            return location.map({ Self.sorted(others, by: $0).reversed() }) ?? others
        }
        let rest = others.filter({ !likely.contains($0.stopId) })
        return suggested + (first.location.map({ Self.sorted(rest, by: $0) }) ?? rest)
    }
    private static func sorted(_ stations: [Stop], by location: CLLocation) -> [Stop] {
        return stations.map({ ($0, $0.location?.distance(from: location) ?? .infinity) }).sorted(by: { $0.1 < $1.1 }).map({ $0.0 })
    }
}
