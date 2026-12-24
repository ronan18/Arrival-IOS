//
//  SiriTrips.swift
//  Arrival
//

import AppIntents
import ArrivalCore
import ArrivalLive

// What people can ask about the trip they're on.

/// The trip someone is on right now.
@available(iOS 27.0, macOS 27.0, *)
struct CurrentTripEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Current BART Trip")
    
    @Property(title: "Destination", description: "The station the trip ends at.")
    var destination: String
    @Property(title: "Arrival Time", description: "When the trip gets to its destination.")
    var arrives: Date
    @Property(title: "Train", description: "The destination of the train to take or that they're on.")
    var train: String
    @Property(title: "Is On Train", description: "Whether they're riding the train, instead of waiting for it.")
    var isRiding: Bool
    @Property(title: "Train Departure Time", description: "When that train leaves the station where they get on.")
    var departs: Date
    @Property(title: "Platform", description: "The platform the train leaves from, while waiting for it.")
    var platform: String?
    @Property(title: "Next Stop", description: "The next station the train stops at, while riding it.")
    var nextStop: String?
    @Property(title: "Get Off At", description: "The station to get off this train at, to change trains or because it's the destination.")
    var getOffAt: String
    @Property(title: "Get Off Time", description: "When the train gets to the station to get off at.")
    var getsOff: Date
    
    init() {}
    init(_ plan: LiveTripPlan, _ status: LiveTripStatus) {
        func date(_ time: Int) -> Date {
            return Date(timeIntervalSince1970: TimeInterval(time))
        }
        let leg = plan.legs[status.leg]
        self.destination = plan.to.name
        self.arrives = date(status.finishes)
        self.train = leg.destination
        self.isRiding = status.phase == .riding
        self.departs = date(status.departs)
        self.platform = status.platform
        self.nextStop = status.nextStop
        self.getOffAt = leg.to.name
        self.getsOff = date(status.arrives)
    }
    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "Trip to \(self.destination)", subtitle: "Arrives at \(self.arrives.bayTime)", image: .init(systemName: "tram.fill"))
    }
}

@available(iOS 27.0, macOS 27.0, *)
struct TripStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get My Trip"
    static let description = IntentDescription("Gets how the BART trip someone is on right now is going: their next stop, where to get off or change trains, the platform, and when they get there. Use this for questions about \"my trip\", \"my stop\" or \"when do I get there\".", categoryName: "Trips")
    static let supportedModes: IntentModes = .background
    
    @MainActor
    func perform() async throws -> some ReturnsValue<CurrentTripEntity> & ProvidesDialog {
        Usage.count(.siriStatus)
        guard let (plan, status) = await ActiveTrip.shared.latest() else {
            throw SiriError.noTrip
        }
        return .result(value: CurrentTripEntity(plan, status), dialog: "\(SpokenAnswer.trip(plan, status))")
    }
}

/// Opens Arrival, because following a trip can only start while it is on screen.
@available(iOS 27.0, macOS 27.0, *)
struct StartTripIntent: AppIntent {
    static let title: LocalizedStringResource = "Start BART Trip"
    static let description = IntentDescription("Starts following a BART trip in Arrival, which tells someone which train to take and when to get off. Leaves now. Use this when they are setting off, and planning a trip when they only want to know the times.", categoryName: "Trips")
    static let supportedModes: IntentModes = .foreground(.immediate)
    
    @Parameter(title: "Destination", description: "The BART station to go to.", requestValueDialog: "Where do you want to go?")
    var destination: StationEntity
    @Parameter(title: "From", description: "The BART station to leave from. Leave this out to use the closest station.")
    var start: StationEntity?
    
    static var parameterSummary: some ParameterSummary {
        Summary("Start a trip to \(\.$destination) from \(\.$start)")
    }
    
    @MainActor
    func perform() async throws -> some ProvidesDialog {
        Usage.count(.siriStart)
        async let realtime: Void = ArrivalDataManager.shared.prepareRealtime()
        let start = try await StationFinder.start(self.start, asking: self.$start)
        let end = try self.destination.stop()
        guard start != end else {
            throw SiriError.sameStation
        }
        if let current = ActiveTrip.shared.plan, ActiveTrip.shared.status?.phase != .arrived {
            try await self.requestConfirmation(dialog: "You're already on a trip to \(current.to.name). End it and start this one?")
        }
        await realtime
        var plans = await ArrivalDataManager.shared.tripPlans(from: start, to: end, time: TripTime(type: .now))
        if (plans.isEmpty) {
            if let problem = await ArrivalDataManager.shared.scheduleProblem(at: .now) {
                throw SiriError.schedule(problem)
            }
            // There can be a new schedule by now
            plans = await ArrivalDataManager.shared.tripPlans(from: start, to: end, time: TripTime(type: .now))
        }
        for case .tripPlan(let trip) in plans.map(\.type) where trip.connections.first!.expectedStartTime > .now {
            guard await ActiveTrip.shared.start(trip), let plan = ActiveTrip.shared.plan, let status = ActiveTrip.shared.status else {
                throw SiriError.notStarted
            }
            return .result(dialog: "\(SpokenAnswer.trip(plan, status))")
        }
        throw SiriError.noWay
    }
}

@available(iOS 27.0, macOS 27.0, *)
struct EndTripIntent: AppIntent {
    static let title: LocalizedStringResource = "End BART Trip"
    static let description = IntentDescription("Stops following the BART trip someone is on in Arrival.", categoryName: "Trips")
    static let supportedModes: IntentModes = .background
    
    @MainActor
    func perform() async throws -> some ProvidesDialog {
        Usage.count(.siriEnd)
        guard let plan = ActiveTrip.shared.plan else {
            throw SiriError.noTrip
        }
        await ActiveTrip.shared.end()
        return .result(dialog: "Ended your trip to \(plan.to.name).")
    }
}

@available(iOS 27.3, macOS 27.3, *)
extension TripStatusIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *)
extension StartTripIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *)
extension EndTripIntent: ToolIntent {}
