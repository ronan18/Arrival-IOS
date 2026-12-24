//
//  SiriIntents.swift
//  Arrival
//

import AppIntents
import ArrivalCore
import ArrivalGTFS
import SwiftUI

// What people can ask Arrival for. Titles and descriptions are how Siri works out which one to use.

@available(iOS 27.0, macOS 27.0, *)
struct NextTrainsIntent: AppIntent, PredictableIntent {
    static let title: LocalizedStringResource = "Get Next Trains"
    static let description = IntentDescription("Gets when the next BART trains leave a station, with live delays. Can be only for one line, such as the yellow line, or one direction. Use this for departures, not for planning a trip with changes.", categoryName: "Trains")
    static let supportedModes: IntentModes = .background
    
    @Parameter(title: "Station", description: "The BART station to leave from. Leave this out to use the closest station.")
    var station: StationEntity?
    @Parameter(title: "Toward", description: "Only include trains that go to this BART station without changing.")
    var toward: StationEntity?
    @Parameter(title: "Direction", description: "Only include northbound or southbound trains.")
    var direction: DirectionOption?
    @Parameter(title: "Line", description: "Only include trains on this BART line. People call lines by their color, such as \"the yellow train\".")
    var line: LineOption?
    
    static var parameterSummary: some ParameterSummary {
        Summary("Get the next trains from \(\.$station)") {
            \.$toward
            \.$direction
            \.$line
        }
    }
    static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction(parameters: \.$station) {station in
            DisplayRepresentation(title: "Next trains from \(station?.name ?? "the closest station")", image: .init(systemName: "tram.fill"))
        }
    }
    
    @MainActor
    func perform() async throws -> some ReturnsValue<[TrainEntity]> & ProvidesDialog & ShowsSnippetView {
        Usage.count(.siriTrains)
        async let realtime: Void = ArrivalDataManager.shared.prepareRealtime()
        let start = try await StationFinder.start(self.station, asking: self.$station)
        let toward = try self.toward?.stop()
        guard start != toward else {
            throw SiriError.sameStation
        }
        await realtime
        let look = { await ArrivalDataManager.shared.departures(from: start, toward: toward, direction: self.direction?.direction, line: self.line?.line) }
        var departures = await look()
        var problem: ScheduleProblem?
        if (departures.isEmpty) {
            problem = await ArrivalDataManager.shared.scheduleProblem(at: .now)
            // There can be a new schedule by now
            departures = await look()
        }
        let answer = problem.map(SpokenAnswer.problem) ?? SpokenAnswer.departures(departures, from: start.shortName, toward: toward?.shortName, direction: self.direction?.direction, line: self.line?.line)
        return .result(value: departures.prefix(10).map(TrainEntity.init), dialog: "\(answer)", view: SiriTrainsView(station: start.shortName, departures: Array(departures.prefix(4))))
    }
}

@available(iOS 27.0, macOS 27.0, *)
struct PlanTripIntent: AppIntent, PredictableIntent {
    static let title: LocalizedStringResource = "Plan BART Trip"
    static let description = IntentDescription("Plans a trip between two BART stations, including any changes of train. Can be for now, for leaving at a time, or for arriving by a time.", categoryName: "Trips")
    static let supportedModes: IntentModes = .background
    
    @Parameter(title: "Destination", description: "The BART station to go to.", requestValueDialog: "Where do you want to go?")
    var destination: StationEntity
    @Parameter(title: "From", description: "The BART station to leave from. Leave this out to use the closest station.")
    var start: StationEntity?
    @Parameter(title: "Leave At", description: "The earliest time to leave. Leave this out to go now, or when there is a time to arrive by.")
    var leaveAt: Date?
    @Parameter(title: "Arrive By", description: "The latest time to arrive.")
    var arriveBy: Date?
    
    static var parameterSummary: some ParameterSummary {
        Summary("Plan a trip to \(\.$destination) from \(\.$start)") {
            \.$leaveAt
            \.$arriveBy
        }
    }
    static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction(parameters: (\.$start, \.$destination)) {start, destination in
            DisplayRepresentation(title: "Trip to \(destination.name)", subtitle: "From \(start?.name ?? "the closest station")", image: .init(systemName: "tram.fill"))
        }
    }
    
    @MainActor
    func perform() async throws -> some ReturnsValue<[TripEntity]> & ProvidesDialog & ShowsSnippetView {
        Usage.count(.siriPlan)
        async let realtime: Void = ArrivalDataManager.shared.prepareRealtime()
        let start = try await StationFinder.start(self.start, asking: self.$start)
        let end = try self.destination.stop()
        guard start != end else {
            throw SiriError.sameStation
        }
        let time: TripTime
        if let arriveBy = self.arriveBy {
            guard arriveBy > .now else {
                throw SiriError.tooLate
            }
            time = TripTime(type: .arrive, time: arriveBy)
        } else if let leaveAt = self.leaveAt, leaveAt > .now {
            time = TripTime(type: .leave, time: leaveAt)
        } else {
            time = TripTime(type: .now)
        }
        await realtime
        var journeys = await ArrivalDataManager.shared.journeys(from: start, to: end, time: time)
        var problem: ScheduleProblem?
        if (journeys.isEmpty) {
            problem = await ArrivalDataManager.shared.scheduleProblem(at: time.time)
            journeys = await ArrivalDataManager.shared.journeys(from: start, to: end, time: time)
        }
        let answer = problem.map(SpokenAnswer.problem) ?? SpokenAnswer.journey(journeys.first, from: start.shortName, to: end.shortName)
        return .result(value: journeys.map(TripEntity.init), dialog: "\(answer)", view: SiriTripView(journeys: Array(journeys.prefix(3))))
    }
}

@available(iOS 27.0, macOS 27.0, *)
struct TrainArrivalIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Train Arrival Time"
    static let description = IntentDescription("Gets when one particular BART train, such as the one on screen, gets to a station further along its line.", categoryName: "Trains")
    static let supportedModes: IntentModes = .background
    
    @Parameter(title: "Train", description: "The BART train to look up.")
    var train: TrainEntity
    @Parameter(title: "Station", description: "The BART station the train arrives at.", requestValueDialog: "At which station?")
    var station: StationEntity
    
    static var parameterSummary: some ParameterSummary {
        Summary("Get when \(\.$train) arrives at \(\.$station)")
    }
    
    func perform() async throws -> some ReturnsValue<Date?> & ProvidesDialog {
        Usage.count(.siriArrival)
        try await ArrivalDataManager.shared.prepare()
        await ArrivalDataManager.shared.prepareRealtime()
        let station = try self.station.stop()
        let arrives = await ArrivalDataManager.shared.arrival(ofDeparture: self.train.id, at: station)
        return .result(value: arrives, dialog: "\(SpokenAnswer.arrival(arrives, of: self.train.destination, at: station.shortName))")
    }
}

@available(iOS 27.0, macOS 27.0, *)
struct ServiceAlertsIntent: AppIntent {
    static let title: LocalizedStringResource = "Check BART Alerts"
    static let description = IntentDescription("Gets BART's current service alerts, such as delays and planned track work.", categoryName: "Alerts")
    static let supportedModes: IntentModes = .background
    
    @MainActor
    func perform() async throws -> some ReturnsValue<[AlertEntity]> & ProvidesDialog & ShowsSnippetView {
        Usage.count(.siriAlerts)
        let (alerts, isCurrent, isKnown) = await BARTAlert.current()
        guard isKnown else {
            throw SiriError.noAlerts
        }
        return .result(value: alerts.map(AlertEntity.init), dialog: "\(SpokenAnswer.alerts(alerts, isCurrent: isCurrent))", view: SiriAlertsView(alerts: alerts))
    }
}

/// Siri supports opening things in every app, so this works without the rest of the Siri AI preview.
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenStationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open BART Station"
    static let description = IntentDescription("Opens a BART station's trains in Arrival.", categoryName: "Trains")
    
    @Parameter(title: "Station", description: "The BART station to open.")
    var target: StationEntity
    
    @MainActor
    func perform() async throws -> some IntentResult {
        Usage.count(.siriOpen)
        try await ArrivalDataManager.shared.prepare()
        #if os(macOS)
        TransitService.shared.open(from: try self.target.stop().stopId)
        #else
        await AppState.shared.open(try self.target.stop())
        #endif
        return .result()
    }
}

@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SearchStationsIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search BART Stations"
    static let searchScopes: [StringSearchScope] = [.general]
    var criteria: StringSearchCriteria
    
    @MainActor
    func perform() async throws -> some IntentResult {
        Usage.count(.siriSearch)
        #if os(macOS)
        TransitService.shared.open(search: self.criteria.term)
        #else
        AppState.shared.search(for: self.criteria.term)
        #endif
        return .result()
    }
}

// Actions of Arrival's own, which Siri AI can use from iOS 27.3. This also takes the App Shortcuts away from Siri where
// that is available, so everything they can do has to be here.
@available(iOS 27.3, macOS 27.3, *)
extension NextTrainsIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *)
extension PlanTripIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *)
extension TrainArrivalIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *)
extension ServiceAlertsIntent: ToolIntent {}

@available(iOS 27.0, macOS 27.0, *)
enum StationFinder {
    /// The station that was asked for, or else the closest one. Asks if there is no telling which that is.
    @MainActor
    static func start(_ chosen: StationEntity?, asking parameter: IntentParameter<StationEntity?>) async throws -> Stop {
        let manager = ArrivalDataManager.shared
        if let chosen = chosen {
            try await manager.prepare()
            return try chosen.stop()
        }
        let location = await LocationService().current()
        try await manager.prepare(near: location)
        if let location = location, let closest = StationOrder.origins(manager.stations.all, near: location).first {
            return closest
        }
        return try await parameter.requestValue("Which station are you leaving from?").stop()
    }
}

/// Phrases that work with Siri on every iPhone with iOS 27, and actions for Spotlight and the Action button.
@available(iOS 27.0, macOS 27.0, *)
struct ArrivalShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .blue
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextTrainsIntent(), phrases: [
            "Next train in \(.applicationName)",
            "When is the next train in \(.applicationName)",
            "Next BART train in \(.applicationName)",
            "Next trains from \(\.$station) in \(.applicationName)",
            "When is the next train from \(\.$station) in \(.applicationName)",
            "When is the next \(\.$line) train in \(.applicationName)",
            "Next \(\.$line) line train in \(.applicationName)",
            "Get \(\.$station) trains in \(.applicationName)"
        ], shortTitle: "Next Trains", systemImageName: "tram.fill")
        AppShortcut(intent: PlanTripIntent(), phrases: [
            "Plan a trip in \(.applicationName)",
            "Plan a BART trip with \(.applicationName)",
            "Get me to \(\.$destination) with \(.applicationName)",
            "Plan a trip to \(\.$destination) in \(.applicationName)",
            "How do I get to \(\.$destination) with \(.applicationName)"
        ], shortTitle: "Plan a Trip", systemImageName: "point.topleft.down.to.point.bottomright.curvepath")
        #if !os(macOS)
        // Trips are only followed on an iPhone
        AppShortcut(intent: TripStatusIntent(), phrases: [
            "What's my next stop in \(.applicationName)",
            "When do I get there in \(.applicationName)",
            "Where do I get off in \(.applicationName)",
            "How is my trip in \(.applicationName)"
        ], shortTitle: "My Trip", systemImageName: "location.fill")
        AppShortcut(intent: StartTripIntent(), phrases: [
            "Start a trip in \(.applicationName)",
            "Start a trip to \(\.$destination) in \(.applicationName)",
            "Take me to \(\.$destination) with \(.applicationName)"
        ], shortTitle: "Start a Trip", systemImageName: "play.circle.fill")
        AppShortcut(intent: EndTripIntent(), phrases: [
            "End my trip in \(.applicationName)",
            "Stop my trip in \(.applicationName)"
        ], shortTitle: "End Trip", systemImageName: "stop.circle.fill")
        #endif
        AppShortcut(intent: ServiceAlertsIntent(), phrases: [
            "Check for delays in \(.applicationName)",
            "Are there BART delays in \(.applicationName)",
            "Any BART alerts in \(.applicationName)",
            "Check \(.applicationName) alerts"
        ], shortTitle: "Check Alerts", systemImageName: "exclamationmark.triangle.fill")
        AppShortcut(intent: OpenStationIntent(), phrases: [
            "Open \(\.$target) in \(.applicationName)",
            "Show \(\.$target) in \(.applicationName)"
        ], shortTitle: "Open Station", systemImageName: "mappin.circle.fill")
    }
}
