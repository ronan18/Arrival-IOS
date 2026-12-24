//
//  ArrivalCoreTests.swift
//  ArrivalCoreTests
//
//  Created by Ronan Furuta on 8/10/23.
//

import XCTest
import CoreLocation
import ArrivalGTFS
import ArrivalLive
@testable import ArrivalCore

/// Stands in for BART, so tests can go offline.
private final class StubBART: URLProtocol {
    static var feed = Data()
    static var error: URLError.Code? = nil
    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBART.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if let error = Self.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.feed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ArrivalCoreTests: XCTestCase {
    private static let schedule = GTFSDB(from: GTFS())
    private var stations: [Stop] { Self.schedule.stations.all }
    private let nearRockridge = CLLocation(latitude: 37.8440, longitude: -122.2520)
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testOriginsAreClosestFirst() {
        XCTAssertEqual(StationOrder.origins(stations, near: nearRockridge).prefix(2).map(\.stopId), ["ROCK", "ASHB"])
        XCTAssertEqual(StationOrder.origins(stations, near: nil), stations)
    }

    func testDestinationsPutLikelyOnesFirst() {
        let rockridge = Self.schedule.stations.byStopID("ROCK")
        let order = StationOrder.destinations(stations, from: rockridge, likely: ["EMBR", "ROCK", "BERY", "GONE"], near: nearRockridge).map(\.stopId)
        XCTAssertEqual(Array(order.prefix(3)), ["EMBR", "BERY", "MONT"])
        XCTAssertFalse(order.contains("ROCK"))
        XCTAssertEqual(Set(order).count, stations.count - 1)

        // Nothing learned yet, so far away stations come first
        let unknown = StationOrder.destinations(stations, from: rockridge, likely: [], near: nearRockridge).map(\.stopId)
        XCTAssertEqual(unknown.count, stations.count - 1)
        XCTAssertEqual(unknown.last, "ASHB")
    }

    func testDistance() throws {
        let miles = try XCTUnwrap(Self.schedule.stations.byStopID("ROCK")?.miles(from: nearRockridge))
        XCTAssertLessThan(miles, 0.2)
    }

    func testDirectionComesFromTheRoute() throws {
        var checked = 0
        for trip in Self.schedule.trips.all {
            let route = try XCTUnwrap(Self.schedule.routes.byRouteID(trip.routeId))
            guard let stopTime = Self.schedule.stopTimes.byTripID(trip.tripId)?.first else { continue }
            let direction = Train(stopTime: stopTime, trip: trip, route: route).trainDirection
            XCTAssertNotNil(direction)
            if route.routeShortName == "Yellow-N" { XCTAssertEqual(direction, .north) }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1000)
    }

    func testOvernightTrainsAreInTheMorning() async throws {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        let rockridge = try XCTUnwrap(Self.schedule.stations.byStopID("ROCK"))
        let calendar = Calendar(identifier: .gregorian)
        let twoAM = try XCTUnwrap(calendar.date(from: DateComponents(timeZone: TimeZone(identifier: "America/Los_Angeles"), year: 2026, month: 12, day: 23, hour: 2)))
        let trains = await manager.trains(from: rockridge, at: twoAM)
        XCTAssertFalse(trains.isEmpty)
        for train in trains {
            let wait = train.arrivalTime.timeIntervalSince(twoAM)
            XCTAssertTrue(wait > 2 * 3600 && wait < 14 * 3600, "\(wait)")
        }
    }

    func testShowsTheNightBetweenTheLastAndFirstTrains() async throws {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        let rockridge = try XCTUnwrap(Self.schedule.stations.byStopID("ROCK"))
        let calendar = Calendar(identifier: .gregorian)
        func trains(_ hour: Int, _ minute: Int = 0) async throws -> [Arrival] {
            let time = try XCTUnwrap(calendar.date(from: DateComponents(timeZone: TimeZone(identifier: "America/Los_Angeles"), year: 2026, month: 12, day: 24, hour: hour, minute: minute)))
            return await manager.trains(from: rockridge, at: time)
        }
        let late = try await trains(0, 30)
        let nights = Arrival.nights(in: late, departure: \.arrivalTime)
        let first = try XCTUnwrap(late.firstIndex(where: { nights[$0.id] != nil }))
        XCTAssertEqual(nights.count, 1)
        XCTAssertGreaterThan(first, 0)
        XCTAssertEqual(nights[late[first].id], late[first].arrivalTime.timeIntervalSince(late[first - 1].arrivalTime))
        XCTAssertGreaterThan(nights[late[first].id] ?? 0, 3 * 3600)
        // Once the last one has left, there is nothing before the morning's
        for trains in [try await trains(2), try await trains(10)] {
            XCTAssertFalse(trains.isEmpty)
            XCTAssertTrue(Arrival.nights(in: trains, departure: \.arrivalTime).isEmpty)
        }
    }

    func testMatchesTrainsThatArentInTheSchedule() async throws {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        let antioch = try XCTUnwrap(Self.schedule.stations.byStopID("ANTC"))
        let next = await manager.trains(from: antioch, at: .now).first
        guard case .train(let train) = next?.type else {
            return XCTFail("no trains")
        }
        guard train.stopTime.serviceDay?.isInCurrentServiceDay == true else {
            throw XCTSkip("No more trains today")
        }
        let leaves = Date(bartTime: train.stopTime.departureTime) + 90
        var stop = TransitRealtime_TripUpdate.StopTimeUpdate()
        stop.stopID = train.stopTime.platformId
        stop.departure.time = Int64(leaves.timeIntervalSince1970)
        stop.departure.delay = 0
        var entity = TransitRealtime_FeedEntity()
        entity.id = "1"
        entity.tripUpdate.trip.tripID = "684"
        entity.tripUpdate.vehicle.label = "2-door"
        entity.tripUpdate.stopTimeUpdate = [stop]
        // The train after the change is reported under the number in the schedule
        let change = try XCTUnwrap(Self.schedule.stopTimes.byTripID(train.trip.tripId)?.first { $0.stopId == "PITT" })
        var other = TransitRealtime_FeedEntity()
        other.id = "2"
        other.tripUpdate.trip.tripID = train.trip.tripId
        other.tripUpdate.vehicle.label = "3-door"
        var changeStop = TransitRealtime_TripUpdate.StopTimeUpdate()
        changeStop.stopID = change.platformId
        changeStop.departure.delay = 0
        other.tripUpdate.stopTimeUpdate = [changeStop]
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "1.0"
        message.header.timestamp = UInt64(Date().timeIntervalSince1970)
        message.entity = [entity, other]
        
        var states: [RealtimeState] = []
        manager.rtUpdateHandler = { states.append($0) }
        await manager.handleRTUpdate(message)
        XCTAssertEqual(states.first?.stopTimes[train.stopTime.id]?.departure, 90)
        XCTAssertEqual(states.first?.stopTimes[change.id]?.trainType, .threeDoor)
        XCTAssertEqual(states.first?.stopTimes[train.stopTime.id]?.trainType, .twoDoor)
    }

    /// BART's delays are from its own timetable, so the times it gives are what counts.
    func testGoesByTheTimesBARTGives() throws {
        let day = Date(timeIntervalSince1970: 1_798_056_000) // noon on December 23, 2026
        func delay(_ time: String, after seconds: Int64, reported: Int32, on day: Date = day, isScheduled: Bool = true) -> Int32 {
            ArrivalDataManager.delay(Int64(Date(bartTime: time, on: day).timeIntervalSince1970) + seconds, from: time, on: day, reported: reported, isScheduled: isScheduled)
        }
        XCTAssertEqual(delay("12:10:00", after: 59, reported: 0), 59)
        XCTAssertEqual(delay("12:10:00", after: 359, reported: 300), 359)
        // After midnight it's still the day of service before
        let night = Date(timeIntervalSince1970: 1_798_056_000 + 12 * 3600 + 20 * 60)
        XCTAssertEqual(delay("24:30:00", after: 70, reported: 0, on: night), 70)
        XCTAssertEqual(Date(bartTime: "24:30:00", on: night).timeIntervalSince(night), 600)
        // No time, and one from another day
        XCTAssertEqual(ArrivalDataManager.delay(0, from: "12:10:00", on: day, reported: 120, isScheduled: true), 120)
        XCTAssertEqual(delay("12:10:00", after: 24 * 3600, reported: 60), 60)
        // For a train that isn't in the schedule its own delay says nothing
        XCTAssertEqual(delay("12:10:00", after: 900, reported: 0, isScheduled: false), 900)
    }

    func testAddsWhatTrainsUsuallyTakeLonger() async throws {
        let file = directory.appendingPathComponent("Live/correction.json")
        let manager = ArrivalDataManager(directory: directory, correctionFile: file)
        XCTAssertEqual(manager.correction, .standard)
        XCTAssertTrue(manager.isCorrectionOld)
        XCTAssertFalse(manager.setCorrection(Data("{}".utf8)))
        XCTAssertFalse(manager.setCorrection(try JSONEncoder().encode(PredictionCorrection(all: [1, 2]))))
        XCTAssertTrue(manager.isCorrectionOld)
        let table = PredictionCorrection(all: [0, 30, 30, 30, 30, 30])
        XCTAssertTrue(manager.setCorrection(try JSONEncoder().encode(table)))
        XCTAssertFalse(manager.isCorrectionOld)
        XCTAssertEqual(ArrivalDataManager(directory: directory, correctionFile: file).correction, table)
        await manager.loadData()

        // A train that comes through a while from now, whatever time this runs
        let now = Date.now
        let stops = try XCTUnwrap(Self.schedule.trips.all.lazy.compactMap({ Self.schedule.stopTimes.byTripID($0.tripId) }).first(where: { stops in
            stops.count > 3 && Set(stops.map(\.stopId)).count == stops.count && stops.allSatisfy({ (240...5400).contains(Date(bartTime: $0.departureTime, on: now).timeIntervalSince(now)) })
        }) ?? nil, "no trains")
        var entity = TransitRealtime_FeedEntity()
        entity.id = "1"
        entity.tripUpdate.trip.tripID = stops[0].tripId
        entity.tripUpdate.stopTimeUpdate = stops.enumerated().map { index, stop in
            var update = TransitRealtime_TripUpdate.StopTimeUpdate()
            update.stopID = stop.platformId
            if (index == 2) {
                update.scheduleRelationship = .skipped
                return update
            }
            update.arrival.time = Int64(Date(bartTime: stop.arrivalTime, on: now).timeIntervalSince1970) + 59
            update.departure.time = Int64(Date(bartTime: stop.departureTime, on: now).timeIntervalSince1970) + 59
            return update
        }
        var canceled = TransitRealtime_FeedEntity()
        canceled.id = "2"
        canceled.tripUpdate.trip.tripID = try XCTUnwrap(Self.schedule.trips.all.first(where: { $0.tripId != stops[0].tripId })).tripId
        canceled.tripUpdate.trip.scheduleRelationship = .canceled
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "1.0"
        message.header.timestamp = UInt64(now.timeIntervalSince1970)
        message.entity = [entity, canceled]
        await manager.handleRTUpdate(message)
        let found = try XCTUnwrap(manager.recentRealtime)
        // Not where it starts
        XCTAssertEqual(found.delays[stops[0].id], .init(arrival: 59, departure: 59))
        XCTAssertEqual(found.delays[stops[1].id], .init(arrival: 89, departure: 89))
        XCTAssertNil(found.delays[stops[2].id])
        XCTAssertEqual(found.skippedStops, [stops[2].id])
        XCTAssertEqual(found.cancelledTrips, [canceled.tripUpdate.trip.tripID])

        // Its last stop has a number of its own, for this line only
        let end = try XCTUnwrap(stops.last), line = try XCTUnwrap(Self.schedule.trips.byTripID(end.tripId).flatMap({ Self.schedule.routes.byRouteID($0.routeId)?.routeShortName }))
        for (name, expected) in [(line, 89 + 20), ("None-N", 89)] {
            XCTAssertTrue(manager.setCorrection(try JSONEncoder().encode(PredictionCorrection(all: table.all, stations: [PredictionCorrection.key(line: name, station: end.stopId): 20]))))
            message.header.timestamp += 1
            await manager.handleRTUpdate(message)
            XCTAssertEqual(manager.recentRealtime?.delays[end.id]?.departure, TimeInterval(expected))
            XCTAssertEqual(manager.recentRealtime?.delays[stops[1].id]?.departure, 89)
        }
        // And then this train does by itself, for as long as that's new
        let time = Int(now.timeIntervalSince1970)
        for (made, trip, expected) in [(time, end.tripId, 59 + 50), (time - 600, end.tripId, 89), (time, "other", 89)] {
            XCTAssertTrue(manager.setLiveCorrections(try JSONEncoder().encode(LiveCorrections(time: made, trains: [trip: [end.stopId: 50]]))))
            message.header.timestamp += 1
            await manager.handleRTUpdate(message)
            XCTAssertEqual(manager.recentRealtime?.delays[end.id]?.departure, TimeInterval(expected))
            XCTAssertEqual(manager.recentRealtime?.delays[stops[1].id]?.departure, 89)
        }
        XCTAssertFalse(manager.setLiveCorrections(try JSONEncoder().encode(LiveCorrections(time: time, trains: [:]))))
        XCTAssertFalse(manager.setLiveCorrections(Data("?".utf8)))
        // What phones on the train say comes on top, with or without numbers for the train itself
        for (trains, expected) in [([end.tripId: [end.stopId: 50]], 59 + 50 - 30), ([:], 89 - 30)] {
            XCTAssertTrue(manager.setLiveCorrections(try JSONEncoder().encode(LiveCorrections(time: time, trains: trains, rides: [end.tripId: .init(stops: [end.stopId: -30], phones: 1)]))))
            message.header.timestamp += 1
            await manager.handleRTUpdate(message)
            XCTAssertEqual(manager.recentRealtime?.delays[end.id]?.departure, TimeInterval(expected))
            // And is still known without, to compare a phone's own location with
            XCTAssertEqual(manager.withoutRides[end.id]?.departure, TimeInterval(expected + 30))
        }
        // None right now, but the server will have some
        XCTAssertTrue(manager.setLiveCorrections(try JSONEncoder().encode(LiveCorrections(time: time, trains: [:], rides: [:]))))
        message.header.timestamp += 1
        await manager.handleRTUpdate(message)
        XCTAssertTrue(manager.withoutRides.isEmpty)
        XCTAssertEqual(manager.recentRealtime?.delays[end.id]?.departure, 89)
        // Turned off for this build
        manager.setLiveCorrections(try JSONEncoder().encode(LiveCorrections(time: time, trains: [end.tripId: [end.stopId: 50]])))
        manager.setCorrection(try JSONEncoder().encode(PredictionCorrection.none))
        message.header.timestamp += 1
        await manager.handleRTUpdate(message)
        XCTAssertEqual(manager.recentRealtime?.delays[end.id]?.departure, 59)
    }

    /// Some trains turn around at SFO. BART says when they get there and when they leave again, as one stop.
    func testTrainsThatTurnAround() async throws {
        let manager = ArrivalDataManager(directory: directory, correctionFile: directory.appendingPathComponent("correction.json"))
        manager.setCorrection(try JSONEncoder().encode(PredictionCorrection.none))
        await manager.loadData()
        let now = Date.now
        let (stops, first) = try XCTUnwrap(Self.schedule.trips.all.lazy.compactMap({ trip -> ([StopTime], Int)? in
            guard let stops = Self.schedule.stopTimes.byTripID(trip.tripId), let first = stops.indices.dropLast().first(where: { stops[$0].stopId == "SFIA" && stops[$0 + 1].stopId == "SFIA" }), first > 0 else { return nil }
            return (stops, first)
        }).first)
        func time(_ text: String) -> Int64 { Int64(Date(bartTime: text, on: now).timeIntervalSince1970) }
        var start = TransitRealtime_TripUpdate.StopTimeUpdate(), turn = TransitRealtime_TripUpdate.StopTimeUpdate()
        start.stopID = stops[0].platformId
        start.arrival.time = time(stops[0].departureTime) - 180
        start.departure.time = time(stops[0].departureTime) + 40
        turn.stopID = stops[first].platformId
        turn.arrival.time = time(stops[first].arrivalTime) + 50
        turn.departure.time = time(stops[first + 1].departureTime) + 70
        var entity = TransitRealtime_FeedEntity()
        entity.id = "1"
        entity.tripUpdate.trip.tripID = stops[0].tripId
        entity.tripUpdate.stopTimeUpdate = [start, turn]
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "1.0"
        message.header.timestamp = UInt64(now.timeIntervalSince1970)
        message.entity = [entity]
        await manager.handleRTUpdate(message)
        let delays = try XCTUnwrap(manager.recentRealtime).delays
        // It gets to its first stop early, to wait there
        XCTAssertEqual(delays[stops[0].id], .init(arrival: 40, departure: 40))
        XCTAssertEqual(delays[stops[first].id], .init(arrival: 50, departure: 50))
        XCTAssertEqual(delays[stops[first + 1].id], .init(arrival: 70, departure: 70))
    }

    /// The schedule has two stops where they turn around, but people only stop there once, and leave from the second.
    func testStopsOnceWhereTrainsTurnAround() async throws {
        let manager = ArrivalDataManager(directory: directory, correctionFile: directory.appendingPathComponent("correction.json"))
        await manager.loadData()
        let (stops, first) = try XCTUnwrap(Self.schedule.trips.all.lazy.compactMap({ trip -> ([StopTime], Int)? in
            guard let stops = Self.schedule.stopTimes.byTripID(trip.tripId), let first = stops.indices.dropLast(2).first(where: { stops[$0].stopId == "SFIA" && stops[$0 + 1].stopId == "SFIA" }), first > 0 else { return nil }
            return (stops, first)
        }).first)
        let day = Date(timeIntervalSince1970: 1_798_056_000), trip = stops[0].tripId
        let found = await manager.tripPlan(aboard: trip, on: day, from: stops[first - 1].stopId, to: stops[first + 2].stopId), ride = try XCTUnwrap(found)
        guard case .ride(let step) = ride.steps[0] else {
            return XCTFail("no ride")
        }
        XCTAssertEqual(step.intermediaryStopTimes, [stops[first].id])
        let made = await manager.livePlan(for: ride), leg = try XCTUnwrap(made?.legs.first)
        XCTAssertEqual(leg.stops.map(\.station), [stops[first - 1].stopId, "SFIA", stops[first + 2].stopId])
        XCTAssertEqual(leg.stops[1].arrives, Int(Date(bartTime: stops[first].arrivalTime, on: day).timeIntervalSince1970))
        XCTAssertEqual(leg.stops[1].departs, Int(Date(bartTime: stops[first + 1].departureTime, on: day).timeIntervalSince1970))

        let airport = try XCTUnwrap(Self.schedule.stations.byStopID("SFIA")), later = Date.now + 3 * 24 * 60 * 60
        let status = await manager.liveStation(airport, trains: [LiveRequest.Station.train(trip, on: later.bartServiceDay)])
        XCTAssertEqual(status.trains.map(\.departs), [Int(Date(bartTime: stops[first + 1].departureTime, on: later).timeIntervalSince1970)])
    }

    /// BART's predictions leave out SFO for the trains that go on to Millbrae.
    func testDelaysLastWhereBARTSaysNothing() async throws {
        let manager = ArrivalDataManager(directory: directory, correctionFile: directory.appendingPathComponent("correction.json"))
        await manager.loadData()
        let whole = await manager.wholeSchedule(), schedule = try XCTUnwrap(whole)
        let stops = try XCTUnwrap(Self.schedule.trips.all.lazy.compactMap({ Self.schedule.stopTimes.byTripID($0.tripId) }).first(where: { $0.count > 5 }))
        let known = stops[1], unknown = stops[3]
        XCTAssertTrue(manager.setRealtime(RealtimeUpdates(day: .now, delays: [known.id: .init(arrival: 280, departure: 300)], skippedStops: [stops[4].id]), madeAt: 100, for: schedule, onlyStation: nil))
        let departure = await manager.departure(id: ArrivalDataManager.departureId(unknown.id, on: .now))
        XCTAssertEqual(departure?.delay, 300)
        // Nothing is known about it from before that
        let before = await manager.departure(id: ArrivalDataManager.departureId(stops[0].id, on: .now))
        XCTAssertEqual(before?.delay, 0)
        let tomorrow = await manager.departure(id: ArrivalDataManager.departureId(unknown.id, on: .now + 24 * 60 * 60))
        XCTAssertEqual(tomorrow?.delay, 0)
        // A trip that starts there doesn't have the stop before to go by
        func stop(_ stop: StopTime) -> LiveTripPlan.Stop {
            .init(station: stop.stopId, name: stop.stopId, sequence: stop.stopSequence, arrives: Int(Date(bartTime: stop.arrivalTime, on: .now).timeIntervalSince1970), departs: Int(Date(bartTime: stop.departureTime, on: .now).timeIntervalSince1970))
        }
        func train(from first: StopTime) -> LiveTrain.Stop? {
            let plan = LiveTripPlan(legs: [.init(trip: first.tripId, day: Date.now.bartServiceDay, destination: "", color: nil, stops: [stop(first), stop(stops[5])])])!
            return manager.liveTrains(for: plan)[0]?.stops[first.stopId]
        }
        XCTAssertEqual(train(from: unknown)?.departs, stop(unknown).departs + 300)
        XCTAssertEqual(train(from: stops[4])?.isSkipped, true)
    }

    /// On December 24, 2026 the train from Antioch stood still, while the one it should have met left on time.
    func testTheAntiochTrainIsLateByItself() async throws {
        let manager = ArrivalDataManager(directory: directory, correctionFile: directory.appendingPathComponent("correction.json"))
        await manager.loadData()
        let whole = await manager.wholeSchedule(), schedule = try XCTUnwrap(whole)
        let stops = try XCTUnwrap(Self.schedule.trips.all.lazy.compactMap({ Self.schedule.stopTimes.byTripID($0.tripId) }).first(where: { $0.count > 5 && $0.prefix(3).map(\.stopId) == ["ANTC", "PCTR", "PITT"] }))
        let onTime = RealtimeUpdates.Delay(arrival: 0, departure: 0)
        XCTAssertTrue(manager.setRealtime(RealtimeUpdates(day: .now, delays: [stops[0].id: onTime, stops[1].id: .init(arrival: 1200, departure: 1200), stops[2].id: onTime, stops[3].id: onTime]), madeAt: 100, for: schedule, onlyStation: nil))
        func leg(_ stops: ArraySlice<StopTime>) -> LiveTripPlan.Leg {
            .init(trip: stops.first!.tripId, day: Date.now.bartServiceDay, destination: "", color: nil, isConnector: stops.first!.stopId == "PITT", stops: stops.map {
                .init(station: $0.stopId, name: $0.stopId, sequence: $0.stopSequence, arrives: Int(Date(bartTime: $0.arrivalTime, on: .now).timeIntervalSince1970), departs: Int(Date(bartTime: $0.departureTime, on: .now).timeIntervalSince1970))
            })
        }
        let plan = try XCTUnwrap(LiveTripPlan(legs: [leg(stops[0...2]), leg(stops[2...5])])), trains = manager.liveTrains(for: plan)
        XCTAssertNil(trains[0]?.stops["PITT"])
        let status = plan.boarding(0).status(trains: trains, at: plan.from.departs + 120)
        XCTAssertEqual([status.arrives - plan.legs[0].to.arrives, status.late], [1200, 1200])
        // The other train still goes by its own time
        XCTAssertEqual(trains[1]?.stops["PITT"]?.departs, plan.legs[1].from.departs)
        // Also once it has left, and BART only lists the stops after that
        XCTAssertTrue(manager.setRealtime(RealtimeUpdates(day: .now, delays: [stops[1].id: .init(arrival: 1200, departure: 1200), stops[3].id: onTime]), madeAt: 200, for: schedule, onlyStation: nil))
        XCTAssertNil(manager.liveTrains(for: plan)[1]?.stops["PITT"])
    }

    func testFindsTheNextTrainAfterTheAntiochTrain() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        let start = try XCTUnwrap(manager.stations.byStopID("ANTC")), end = try XCTUnwrap(manager.stations.byStopID("POWL"))
        // Some time tomorrow, when there are trains
        let noon = Date.now + 24 * 60 * 60
        let time = try XCTUnwrap(Calendar(identifier: .gregorian).date(bySettingHour: 12, minute: 0, second: 0, of: noon))
        let found = await manager.tripPlans(from: start, to: end, time: TripTime(type: .leave, time: time))
        guard case .tripPlan(let trip)? = found.first?.type else { return XCTFail("no trip") }
        let live = await manager.livePlan(for: trip), plan = try XCTUnwrap(live)
        XCTAssertEqual(plan.legs[0].trip, plan.legs[1].trip)
        let arrives = Date(timeIntervalSince1970: TimeInterval(plan.legs[0].to.arrives + 15 * 60))
        let other = await manager.replan(plan.boarding(0), afterShuttle: 1, arrives: arrives), new = try XCTUnwrap(other)
        XCTAssertEqual(new.legs[0], plan.boarding(0).legs[0])
        XCTAssertNotEqual(new.legs[1].trip, plan.legs[1].trip)
        XCTAssertGreaterThanOrEqual(new.legs[1].from.departs, Int(arrives.timeIntervalSince1970))
        XCTAssertEqual([new.legs[1].from.station, new.to.station], ["PITT", "POWL"])
        XCTAssertFalse(new.legs[1].isConnector)
    }

    func testUsesSavedPredictionsOffline() async throws {
        let trip = try XCTUnwrap(Self.schedule.trips.all.first)
        let stop = try XCTUnwrap(Self.schedule.stopTimes.byTripID(trip.tripId)?.first)
        func publish(age: TimeInterval) throws -> Date {
            var update = TransitRealtime_TripUpdate.StopTimeUpdate()
            update.stopID = stop.platformId
            update.departure.delay = 120
            var entity = TransitRealtime_FeedEntity()
            entity.id = "1"
            entity.tripUpdate.trip.tripID = trip.tripId
            entity.tripUpdate.stopTimeUpdate = [update]
            var message = TransitRealtime_FeedMessage()
            message.header.gtfsRealtimeVersion = "1.0"
            message.header.timestamp = UInt64(Date().timeIntervalSince1970 - age)
            message.entity = [entity]
            StubBART.feed = try message.serializedData()
            return Date(timeIntervalSince1970: TimeInterval(message.header.timestamp))
        }
        /// What the app would show after opening.
        func open(_ error: URLError.Code?, scheduleFirst: Bool = true) async -> (delay: TimeInterval?, source: RealtimeSource?) {
            StubBART.error = error
            let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
            var delay: TimeInterval? = nil
            var source: RealtimeSource? = nil
            manager.rtUpdateHandler = { delay = $0.stopTimes[stop.id]?.departure }
            manager.rtSourceHandler = { source = $0 }
            // The app does these at the same time, so any order has to work
            if (scheduleFirst) {
                await manager.loadData()
            }
            await manager.useSavedRealtime()
            await manager.updateRealtime()
            if (!scheduleFirst) {
                await manager.loadData()
            }
            return (delay, source)
        }
        
        var result = await open(.notConnectedToInternet)
        XCTAssertNil(result.delay)
        XCTAssertEqual(result.source, .offline(saved: nil))
        
        _ = try publish(age: 5)
        result = await open(nil)
        XCTAssertEqual(result.delay, 120)
        XCTAssertEqual(result.source, .live)
        
        result = await open(nil, scheduleFirst: false)
        XCTAssertEqual(result.delay, 120)
        XCTAssertEqual(result.source, .live)
        
        // Ten minutes old when the connection went
        let made = try publish(age: 600)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Live"))
        result = await open(nil)
        XCTAssertEqual(result.source, .unavailable(saved: made))
        result = await open(.notConnectedToInternet)
        XCTAssertEqual(result.delay, 120)
        XCTAssertEqual(result.source, .offline(saved: made))
        result = await open(.timedOut)
        XCTAssertEqual(result.source, .unavailable(saved: made))
        
        // Too old to be any use
        _ = try publish(age: 40 * 60)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Live"))
        _ = await open(nil)
        result = await open(.notConnectedToInternet)
        XCTAssertNil(result.delay)
        XCTAssertEqual(result.source, .offline(saved: nil))
    }

    func testIgnoresOldPredictions() async throws {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        // Any train will do, whatever time this runs
        let trip = try XCTUnwrap(Self.schedule.trips.all.first)
        let stop = try XCTUnwrap(Self.schedule.stopTimes.byTripID(trip.tripId)?.first)
        func feed(age: TimeInterval) -> TransitRealtime_FeedMessage {
            var update = TransitRealtime_TripUpdate.StopTimeUpdate()
            update.stopID = stop.platformId
            update.departure.delay = 120
            var entity = TransitRealtime_FeedEntity()
            entity.id = "1"
            entity.tripUpdate.trip.tripID = trip.tripId
            entity.tripUpdate.stopTimeUpdate = [update]
            var message = TransitRealtime_FeedMessage()
            message.header.gtfsRealtimeVersion = "1.0"
            message.header.timestamp = UInt64(Date().timeIntervalSince1970 - age)
            message.entity = [entity]
            return message
        }
        var states: [RealtimeState] = []
        manager.rtUpdateHandler = { states.append($0) }
        await manager.handleRTUpdate(feed(age: 40 * 60))
        XCTAssertTrue(states.isEmpty)
        await manager.handleRTUpdate(feed(age: 5))
        XCTAssertEqual(states.map({ $0.stopTimes[stop.id]?.departure }), [120])
    }

    /// Matching predictions with the first station's trains can finish after the whole schedule is there.
    func testLatePredictionsDontReplaceNewerOnes() async throws {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        let whole = await manager.wholeSchedule(), schedule = try XCTUnwrap(whole)
        let stop = try XCTUnwrap(Self.schedule.stopTimes.all.first)
        func updates(_ delay: TimeInterval) -> RealtimeUpdates {
            RealtimeUpdates(day: .now, delays: [stop.id: .init(arrival: delay, departure: delay)])
        }
        XCTAssertTrue(manager.setRealtime(updates(60), madeAt: 100, for: schedule, onlyStation: nil))
        // From before the schedule was replaced
        XCTAssertFalse(manager.setRealtime(updates(120), madeAt: 200, for: ArrivalGTFSCore(db: Self.schedule), onlyStation: "ROCK"))
        XCTAssertEqual(manager.recentRealtime?.delays[stop.id]?.departure, 60)
        XCTAssertFalse(manager.isLoadingTrains)
        // From before BART's latest
        var feed = TransitRealtime_FeedMessage()
        feed.header.gtfsRealtimeVersion = "1.0"
        feed.header.timestamp = UInt64(Date.now.timeIntervalSince1970)
        await manager.handleRTUpdate(feed)
        XCTAssertFalse(manager.setRealtime(updates(180), madeAt: feed.header.timestamp - 30, for: schedule, onlyStation: nil))
        XCTAssertNil(manager.recentRealtime?.delays[stop.id])
    }

    func testSearchFindsAbbreviations() {
        for (text, expected) in [("SFO", "SFIA"), ("sfo airport", "SFIA"), ("sfia", "SFIA"), ("oak", "OAKL"), ("OAK Airport", "OAKL"),
                                 ("embr", "EMBR"), ("16th", "16TH"), ("dbrk", "DBRK"), ("pittsburg/bay", "PITT"), ("Powell", "POWL")] {
            XCTAssertEqual(StationSearch.results(stations, for: text).first?.stopId, expected, text)
        }
        // Still finds everything else in Oakland
        XCTAssertTrue(Set(StationSearch.results(stations, for: "oak").map(\.stopId)).isSuperset(of: ["OAKL", "WOAK", "12TH", "19TH"]))
        XCTAssertEqual(StationSearch.results(stations, for: " "), stations)
        XCTAssertTrue(StationSearch.results(stations, for: "zzz").isEmpty)
        // Typing a name in full always finds it
        for station in stations {
            XCTAssertTrue(StationSearch.results(stations, for: station.stopName).contains(station), station.stopName)
        }
    }

    func testFindsSpokenStations() {
        func found(_ text: String) -> [String] { StationSearch.spoken(stations, text).map(\.stopId) }
        XCTAssertEqual(found("SFO"), ["SFIA"])
        XCTAssertEqual(found("San Francisco Airport"), ["SFIA"])
        XCTAssertEqual(found("oakland airport"), ["OAKL"])
        XCTAssertEqual(found("the Embarcadero BART station"), ["EMBR"])
        XCTAssertEqual(found("Bay Point"), ["PITT"])
        XCTAssertEqual(found("Rockridge"), ["ROCK"])
        XCTAssertEqual(Set(found("Pittsburg")), ["PITT", "PCTR"])
        XCTAssertEqual(found("station"), [])
        XCTAssertEqual(found("Sacramento"), [])
    }

    func testSpokenDepartures() {
        let now = Date(timeIntervalSince1970: 1_798_056_000) // December 23, 2026, noon in the Bay Area
        func train(_ to: String, _ minutes: Double, live: Bool = true) -> Departure {
            Departure(id: "", stationId: "ROCK", destination: to, routeColor: nil, time: now + minutes * 60, isLive: live)
        }
        XCTAssertEqual(SpokenAnswer.departures([train("Antioch", 0.5), train("SFO Airport", 1.5), train("Antioch", 20), train("Antioch", 40)], from: "Rockridge", now: now),
                       "The next train from Rockridge is to Antioch, leaving now. After that, SFO Airport in 1 minute and Antioch in 20 minutes.")
        XCTAssertEqual(SpokenAnswer.departures([train("Antioch", 5, live: false), train("Antioch", 120, live: false)], from: "Rockridge", toward: "Lafayette", now: now),
                       "The next train from Rockridge to Lafayette leaves in 5 minutes, then at 2:00 PM. That's from the schedule, not live.")
        XCTAssertEqual(SpokenAnswer.departures([train("Antioch", 17 * 60)], from: "Rockridge", now: now),
                       "The next train from Rockridge is to Antioch, leaving on Thursday at 5:00 AM.")
        XCTAssertEqual(SpokenAnswer.departures([], from: "Rockridge", toward: "Fremont", now: now), "There are no direct trains from Rockridge to Fremont coming up.")
        XCTAssertEqual(SpokenAnswer.departures([train("SFO Airport", 1.5), train("Millbrae", 9)], from: "Balboa Park", direction: .south, line: .yellow, now: now),
                       "The next southbound yellow line train from Balboa Park is to SFO Airport, leaving in 1 minute. After that, Millbrae in 9 minutes.")
        XCTAssertEqual(SpokenAnswer.departures([], from: "Rockridge", line: .red, now: now), "There are no red line trains from Rockridge coming up.")
    }

    func testSpokenTrips() throws {
        let noon = 1_798_056_000
        func stop(_ name: String, _ minutes: Int, _ sequence: Int, _ platform: String) -> LiveTripPlan.Stop {
            .init(station: name, name: name, sequence: sequence, arrives: noon + minutes * 60 - 20, departs: noon + minutes * 60, platform: platform)
        }
        let plan = try XCTUnwrap(LiveTripPlan(legs: [
            .init(trip: "1", day: "20261223", destination: "SFO Airport", color: "FFFF33", stops: [stop("Rockridge", 3, 0, "2"), stop("MacArthur", 7, 1, "2"), stop("19th Street", 10, 2, "2")]),
            .init(trip: "2", day: "20261223", destination: "Berryessa", color: "FF9933", stops: [stop("19th Street", 14, 0, "2"), stop("Fruitvale", 22, 1, "1")]),
        ]))
        func say(_ minutes: Double) -> String {
            let now = noon + Int(minutes * 60)
            return SpokenAnswer.trip(plan, plan.status(trains: [], at: now), now: Date(timeIntervalSince1970: TimeInterval(now)))
        }
        XCTAssertEqual(say(0), "Take the SFO Airport train at Rockridge, platform 2, leaving in 3 minutes. You get to Fruitvale at 12:21 PM.")
        XCTAssertEqual(say(4), "Your next stop is MacArthur. Get off at 19th Street in 2 stops and change to the Berryessa train on the same platform. You get to Fruitvale at 12:21 PM.")
        XCTAssertEqual(say(8), "Your next stop is 19th Street. Get off there and change to the Berryessa train on the same platform. You get to Fruitvale at 12:21 PM.")
        XCTAssertEqual(say(12), "Change to the Berryessa train at 19th Street, platform 2, leaving in 2 minutes. You get to Fruitvale at 12:21 PM.")
        XCTAssertEqual(say(15), "Your next stop is Fruitvale. Get off there. You get to Fruitvale at 12:21 PM.")
        XCTAssertEqual(say(30), "You're at Fruitvale.")
    }

    func testSaysWhyThereAreNoTrains() async throws {
        defer { StubBART.error = nil }
        // As if this had been downloaded from the address below, which still has the same one
        let folder = directory.appendingPathComponent("current")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in [
            "agency.txt": "agency_id\nBART\n", "stops.txt": "stop_id,location_type\nROCK,0\n", "routes.txt": "route_id,route_type\n1,1\n",
            "trips.txt": "route_id,service_id,trip_id\n1,a,t1\n",
            "stop_times.txt": "trip_id,arrival_time,departure_time,stop_id,stop_sequence\nt1,05:48:00,05:48:00,ROCK,0\n",
            "calendar.txt": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\na,1,1,1,1,1,1,1,20260101,20991231\n",
            "arrival_feed.json": #"{"version":"https://feed.test/gtfs.zip ","firstDay":"20260101","lastDay":"20991231"}"#
        ] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        let feed = GTFSFeedStore(directory: directory, feedURL: URL(string: "https://feed.test/gtfs.zip")!, session: StubBART.session)
        let manager = ArrivalDataManager(directory: directory, feed: feed)
        await manager.loadData()
        // Background updates count on this being done
        await manager.finishSaving()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains(where: { $0.hasPrefix("boards_") }))
        let lastDay = Date(timeIntervalSince1970: 4_102_430_400) // December 31, 2099, noon in the Bay Area
        let after = lastDay + 2 * 24 * 3600

        let fine = await manager.scheduleProblem(at: .now)
        XCTAssertNil(fine)
        let far = await manager.scheduleProblem(at: after)
        XCTAssertEqual(far, .tooFarAhead(lastDay))
        StubBART.error = .notConnectedToInternet
        let offline = await manager.scheduleProblem(at: after, now: after)
        XCTAssertEqual(offline, .ended(lastDay))
        StubBART.error = nil
        let same = await manager.scheduleProblem(at: after, now: after)
        XCTAssertEqual(same, .notReplaced(lastDay))
        let checked = await manager.lastScheduleCheck()
        XCTAssertEqual(try XCTUnwrap(checked).timeIntervalSinceNow, 0, accuracy: 60)

        XCTAssertEqual(SpokenAnswer.problem(.ended(lastDay)), "The BART schedule on this device ended December 31, and I couldn't download the new one. Check your connection and try again.")
        XCTAssertEqual(SpokenAnswer.problem(.notReplaced(lastDay)), "The BART schedule on this device ended December 31, and BART doesn't have a new one yet.")
        XCTAssertEqual(SpokenAnswer.problem(.tooFarAhead(lastDay)), "The BART schedule on this device only goes through December 31.")
    }

    func testLoadsTheNextScheduleWhenSomeoneLooksThatFar() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let noon = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: .now))
        func day(_ days: Int, hour: Int = 12) -> Date {
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: days, to: noon)!)!
        }
        // This one ends in five days, and the next one is there already
        for (slot, trip, first, last) in [("current", "old", -30, 5), ("next", "new", 6, 90)] {
            let folder = directory.appendingPathComponent(slot), from = day(first).bartServiceDay, to = day(last).bartServiceDay
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in [
                "agency.txt": "agency_id\nBART\n", "stops.txt": "stop_id,location_type\nROCK,0\nMCAR,0\n", "routes.txt": "route_id,route_type\n1,1\n",
                "trips.txt": "route_id,service_id,trip_id\n1,\(slot),\(trip)\n",
                "stop_times.txt": "trip_id,arrival_time,departure_time,stop_id,stop_sequence\n\(trip),10:00:00,10:00:00,ROCK,0\n\(trip),10:04:00,10:04:00,MCAR,1\n",
                "calendar.txt": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n\(slot),1,1,1,1,1,1,1,\(from),\(to)\n",
                "arrival_feed.json": #"{"version":"\#(slot)","firstDay":"\#(from)","lastDay":"\#(to)"}"#
            ] {
                try Data(text.utf8).write(to: folder.appendingPathComponent(name))
            }
        }
        func makeManager() async throws -> (ArrivalDataManager, Stop, Stop) {
            let manager = ArrivalDataManager(directory: directory)
            await manager.loadData()
            return (manager, try XCTUnwrap(manager.stations.byStopID("ROCK")), try XCTUnwrap(manager.stations.byStopID("MCAR")))
        }
        func trips(_ manager: ArrivalDataManager, _ from: Stop, _ to: Stop, _ type: TripType, _ time: Date) async -> [String] {
            return await manager.tripPlans(from: from, to: to, time: TripTime(type: type, time: time)).compactMap({
                guard case .tripPlan(let plan) = $0.type else {
                    return nil
                }
                return plan.connections[0].tripId
            })
        }
        let (manager, from, to) = try await makeManager()
        let before = await trips(manager, from, to, .leave, day(4, hour: 9)), lastDay = await trips(manager, from, to, .arrive, day(5))
        XCTAssertEqual(before, ["old"])
        XCTAssertEqual(lastDay.last, "old")
        // Nobody needed it yet
        let unknown = await manager.trip(tripId: "new")
        XCTAssertNil(unknown)

        // The night before, the first train is in the next one
        let night = await trips(manager, from, to, .leave, day(5, hour: 20))
        XCTAssertEqual(night.first, "new")
        let known = await manager.trip(tripId: "new"), still = await manager.trip(tripId: "old")
        XCTAssertNotNil(known)
        XCTAssertNotNil(still)
        let summary = await manager.scheduleSummary()
        XCTAssertEqual(summary?.trips, 1)
        let problem = await manager.scheduleProblem(at: day(30)), far = await manager.scheduleProblem(at: day(120))
        XCTAssertNil(problem)
        XCTAssertEqual(far, .tooFarAhead(day(90)))

        // Several at once, and each of the other ways to get there
        let (other, _, _) = try await makeManager()
        async let leaving = trips(other, from, to, .leave, day(20, hour: 9))
        async let arriving = trips(other, from, to, .arrive, day(20))
        async let board = other.departures(from: from, at: day(20, hour: 9))
        let found = await (leaving, arriving, board)
        XCTAssertEqual(found.0, ["new"])
        XCTAssertEqual(found.1.last, "new")
        XCTAssertEqual(found.2.first?.time, day(20, hour: 10))
        let id = try XCTUnwrap(found.2.first?.id)
        let (saved, _, _) = try await makeManager()
        let again = await saved.departure(id: id)
        XCTAssertEqual(again?.time, day(20, hour: 10))
    }

    func testAnswersFromTheSchedule() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        async let first: Void = manager.prepare()
        async let second: Void = manager.loadData()
        _ = try await (first, second)
        let rockridge = try XCTUnwrap(manager.stations.byStopID("ROCK")), antioch = try XCTUnwrap(manager.stations.byStopID("ANTC"))
        let fruitvale = try XCTUnwrap(manager.stations.byStopID("FTVL"))
        let noon = Date(timeIntervalSince1970: 1_798_056_000)
        let all = await manager.departures(from: rockridge, at: noon)
        let toward = await manager.departures(from: rockridge, toward: antioch, at: noon)
        XCTAssertFalse(toward.isEmpty)
        XCTAssertLessThan(toward.count, all.count)
        XCTAssertTrue(toward.allSatisfy { $0.destination == "Antioch" && !$0.isLive && $0.time >= noon })
        let north = await manager.departures(from: rockridge, direction: .north, at: noon)
        XCTAssertTrue(Set(toward.map(\.id)).isSubset(of: Set(north.map(\.id))))
        XCTAssertLessThan(north.count, all.count)
        let balboa = try XCTUnwrap(manager.stations.byStopID("BALB"))
        let yellow = await manager.departures(from: balboa, direction: .south, line: .yellow, at: noon), south = await manager.departures(from: balboa, direction: .south, at: noon)
        XCTAssertFalse(yellow.isEmpty)
        XCTAssertLessThan(yellow.count, south.count)
        XCTAssertTrue(yellow.allSatisfy { $0.line == .yellow && $0.routeColor == "FFFF33" })
        XCTAssertTrue(south.allSatisfy { $0.line != nil })
        let direct = await manager.departures(from: rockridge, toward: fruitvale, at: noon)
        XCTAssertTrue(direct.isEmpty)
        // Found again by id, as Siri does
        let train = try XCTUnwrap(toward.first)
        let again = await manager.departure(id: train.id)
        XCTAssertEqual(again?.time, train.time)
        XCTAssertEqual(again?.destination, "Antioch")
        let arrives = await manager.arrival(ofDeparture: train.id, at: antioch)
        XCTAssertGreaterThan(try XCTUnwrap(arrives), train.time + 30 * 60)
        let missed = await manager.arrival(ofDeparture: train.id, at: fruitvale)
        XCTAssertNil(missed)
        let nothing = await manager.departure(id: "nonsense")
        XCTAssertNil(nothing)
        // To arrive by a time, the latest trip that makes it
        let deadline = Date.now + 24 * 60 * 60
        let journeys = await manager.journeys(from: rockridge, to: fruitvale, time: TripTime(type: .arrive, time: deadline))
        let best = try XCTUnwrap(journeys.first)
        XCTAssertLessThanOrEqual(best.arrives, deadline)
        XCTAssertEqual(best.departs, journeys.map(\.departs).max())
        XCTAssertEqual(best.changes.count, 1)
        XCTAssertTrue(SpokenAnswer.journey(best, from: "Rockridge", to: "Fruitvale").contains("Change trains at \(best.changes[0])."))
    }

    func testDestinationsAreShort() {
        let destinations = Set(Self.schedule.trips.all.map(\.destination))
        XCTAssertTrue(destinations.isSuperset(of: ["SFO Airport", "OAK Airport", "Antioch", "Richmond"]))
        XCTAssertFalse(destinations.contains(where: { $0.contains("Int'l") || $0.contains("International") || $0.contains("(") || $0.isEmpty }), "\(destinations)")
        XCTAssertTrue(destinations.contains("Millbrae"))
        XCTAssertFalse(stations.contains(where: { $0.shortName.contains("(") }))
    }

    func testLinesHaveOneOfEachColor() async {
        let manager = ArrivalDataManager(directory: directory)
        await manager.loadData()
        XCTAssertEqual(Set(manager.lines(stopId: "GLEN").map(\.routeColor)), ["FFFF33", "339933", "FF0000", "0099CC"])
        for station in stations {
            let colors = manager.lines(stopId: station.stopId).map(\.routeColor)
            XCTAssertFalse(colors.isEmpty, station.stopName)
            XCTAssertEqual(colors.count, Set(colors).count, station.stopName)
            XCTAssertFalse(colors.contains("000000"), station.stopName)
        }
    }

    func testSuggestsRoundTimes() {
        let noon = Date(timeIntervalSince1970: 1_798_056_000)
        func minutes(_ times: [TripTime]) -> [Double] {
            return times.map({ $0.time.timeIntervalSince(noon) / 60 })
        }
        XCTAssertEqual(minutes(TripTime.leaving(from: noon + 12 * 60 + 20)), [20, 30, 45, 60, 90, 120])
        // At night, start with the first train in the morning
        XCTAssertEqual(minutes(TripTime.leaving(from: noon, firstTrain: noon + 303 * 60)), [300, 310, 330, 345, 390, 420])
        // Never before the trip can be done
        XCTAssertEqual(minutes(TripTime.arriving(earliest: noon + 41 * 60)), [45, 60, 75, 90, 120, 150])
        XCTAssertEqual(minutes(TripTime.arriving(earliest: noon + 45 * 60)).first, 45)
    }

    func testLearnsChoices() async {
        let service = SuggestionService(directory: directory)
        let nothing = await service.likelyDirection(from: "ROCK")
        XCTAssertNil(nothing)

        let session = UUID()
        await service.logDirection(from: "ROCK", direction: .north, session: session)
        await service.logDirection(from: "ROCK", direction: .south, session: session)
        await service.logDestination(from: "ROCK", to: "EMBR")
        await service.logDestination(from: "ROCK", to: "EMBR")
        await service.logDestination(from: "ROCK", to: "BERY")

        let relaunched = SuggestionService(directory: directory)
        let direction = await relaunched.likelyDirection(from: "ROCK")
        let destinations = await relaunched.likelyDestinations(from: "ROCK")
        let directionCount = await relaunched.directionCount
        XCTAssertEqual(direction, .south)
        XCTAssertEqual(directionCount, 1)
        XCTAssertEqual(destinations, ["EMBR", "BERY"])

        await relaunched.resetDestinations()
        let afterReset = await relaunched.likelyDestinations(from: "ROCK")
        XCTAssertEqual(afterReset, [])
        let keptDirections = await relaunched.directionCount
        XCTAssertEqual(keptDirections, 1)
        await relaunched.resetDirections()
        let directionsLeft = await SuggestionService(directory: directory).directionCount
        XCTAssertEqual(directionsLeft, 0)
    }

    /// A time in the Bay Area in December 2026, when the 7th is a Monday.
    private func december(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        return DateComponents(calendar: WidgetSnapshot.calendar, timeZone: WidgetSnapshot.calendar.timeZone, year: 2026, month: 12, day: day, hour: hour, minute: minute).date!
    }

    func testForecastsACommute() async throws {
        let service = SuggestionService(directory: directory)
        let nothing = await service.forecast(from: december(7, 12))
        XCTAssertEqual(nothing, [])
        // Two weeks of weekdays, not quite at the same time each day
        for (index, day) in [7, 8, 9, 10, 11, 14, 15, 16, 17, 18].enumerated() {
            await service.logDestination(from: "ROCK", to: "EMBR", date: december(day, 8, index % 3 * 10))
            await service.logDestination(from: "EMBR", to: "ROCK", date: december(day, 17, 30))
        }
        // Looked up twice for one trip, and one that isn't a habit
        await service.logDestination(from: "EMBR", to: "ROCK", date: december(18, 17, 40))
        await service.logDestination(from: "ROCK", to: "ANTC", date: december(16, 12))

        // Friday night: nothing at the weekend, and both trips on Monday
        let friday = await service.forecast(from: december(18, 21)).filter({ $0.time > december(18, 21) })
        XCTAssertEqual(friday.map(\.to), ["EMBR", "ROCK"])
        XCTAssertEqual(friday[0].time.timeIntervalSince(december(21, 8, 10)), 0, accuracy: 5 * 60)
        XCTAssertEqual(friday[1].time, december(21, 17, 30))
        XCTAssertTrue(friday.allSatisfy({ $0.chance > 0.6 && $0.chance <= 1 }))

        await service.resetDestinations()
        let forgotten = await service.forecast(from: december(18, 21))
        XCTAssertEqual(forgotten, [])
    }

    func testForecastsForgetOldHabits() {
        func event(_ to: String, _ date: Date) -> SuggestionService.Event {
            return .init(from: "ROCK", choice: to, date: date)
        }
        let now = december(21, 6)
        let old = (100..<120).map({ event("EMBR", december(21, 8) - Double($0) * 24 * 60 * 60) })
        let new = [14, 15, 16, 17, 18].map({ event("DBRK", december($0, 8)) })
        XCTAssertEqual(TripHabits(old + new).forecast(from: now, days: 1).filter({ !$0.isReturn }).map(\.to), ["DBRK"])
        // Once a week is a habit on that day only, and once is not a habit
        let weekly = old + [1, 8, 15].map({ event("ANTC", december($0, 18)) })
        XCTAssertEqual(TripHabits(weekly).forecast(from: now, days: 4).map(\.time), [december(22, 18)])
        XCTAssertEqual(TripHabits([event("ANTC", december(15, 18))]).forecast(from: december(16, 6), days: 1), [])
        // Trips after midnight are part of the day before
        let late = [14, 15, 16, 17, 18].map({ event("DBRK", december($0 + 1, 0, 30)) })
        XCTAssertEqual(TripHabits(late).forecast(from: december(21, 22), days: 1).map(\.time), [december(22, 0, 30)])
    }

    func testForecastsTheWayBack() {
        func events(_ from: String, _ to: String, _ hour: Int, _ minute: Int = 0, days: [Int] = [14, 15, 16, 17, 18]) -> [SuggestionService.Event] {
            return days.map({ .init(from: from, choice: to, date: december($0, hour, minute)) })
        }
        func returns(_ events: [SuggestionService.Event], _ directions: [SuggestionService.Event] = [], on day: Int = 21) -> [TripForecast] {
            return TripHabits(events, directions: directions).forecast(from: december(day, 6), days: 1).filter(\.isReturn)
        }
        let there = events("ROCK", "EMBR", 8)
        // After a day of work, if there is nothing else to go by
        let guess = returns(there)
        XCTAssertEqual(guess.map({ [$0.from, $0.to] }), [["EMBR", "ROCK"]])
        XCTAssertEqual(guess.first?.time, december(21, 17))
        // Better: when they were at the station, and best: when they looked it up once
        let atStation = events("EMBR", "south", 18, 30, days: [16, 17])
        XCTAssertEqual(returns(there, atStation).map(\.time), [december(21, 18, 30)])
        XCTAssertEqual(returns(there + events("EMBR", "ROCK", 16, days: [15]), atStation).map(\.time), [december(21, 16)])
        // Not when it is a habit already, or when they only look up the way home
        XCTAssertEqual(returns(there + events("EMBR", "ROCK", 17)), [])
        XCTAssertEqual(returns(events("EMBR", "ROCK", 17)), [])
        // From the last stop of the day to where it started
        XCTAssertEqual(returns(there + events("EMBR", "DBRK", 12)).map({ [$0.from, $0.to] }), [["DBRK", "ROCK"]])
        // An outing at the weekend is shorter
        XCTAssertEqual(returns(events("ROCK", "EMBR", 11, days: [5, 12, 19]), on: 26).map(\.time), [december(26, 15)])
    }

    func testReviewsForecasts() async {
        let service = SuggestionService(directory: directory)
        for day in [7, 8, 9, 10, 11, 14, 15, 16] {
            await service.logDestination(from: "ROCK", to: "EMBR", date: december(day, 8))
        }
        // Thursday: the usual trip, the guessed way back, and somewhere new. Friday: only the usual one, at another time
        await service.logDestination(from: "ROCK", to: "EMBR", date: december(17, 8, 20))
        await service.logDestination(from: "EMBR", to: "ROCK", date: december(17, 17, 40))
        await service.logDestination(from: "ROCK", to: "ANTC", date: december(17, 20))
        await service.logDestination(from: "ROCK", to: "EMBR", date: december(18, 13))
        let reviews = await service.reviews(after: december(16, 0), now: december(19, 9))
        XCTAssertEqual(reviews.map(\.day), [december(17, 0), december(18, 0)])
        XCTAssertEqual(reviews[0], TripReview(day: december(17, 0), first: 2, new: 1, used: 1, guessesUsed: 1))
        XCTAssertEqual(reviews[1].missed, 1)
        XCTAssertEqual([reviews[1].missedTime, reviews[1].missedUnsure, reviews[1].missedDay], [1, 0, 0])
        XCTAssertNil(reviews[1].tuned)
        XCTAssertEqual([reviews[1].first, reviews[1].used, reviews[1].unused], [0, 0, 1])
        // Each day once, never today, and not the first one, which has nothing before it
        let again = await service.reviews(after: december(18, 0), now: december(19, 9))
        XCTAssertEqual(again, [])
        let all = await service.reviews(after: nil, now: december(12, 9))
        XCTAssertEqual(all.map(\.day), [8, 9, 10, 11].map({ december($0, 0) }))
    }

    /// One trip on each of the weekdays before December 21, at one of the times in turn.
    private func weekdays(_ weeks: Int, at minutes: [Int]) -> [SuggestionService.Event] {
        let days = (1...(weeks * 7)).reversed().map({ WidgetSnapshot.calendar.date(byAdding: .day, value: -$0, to: december(21, 0))! }).filter({ !WidgetSnapshot.calendar.isDateInWeekend($0) })
        return days.enumerated().map({index, day in
            let minute = minutes[index % minutes.count]
            return .init(from: "ROCK", choice: "EMBR", date: WidgetSnapshot.calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)!)
        })
    }

    func testTunesItself() async {
        let now = december(21, 6), usual = TripHabits.Settings()
        // Nothing to improve, and too little to go by
        XCTAssertEqual(TripHabits.tuned(weekdays(8, at: [480, 490]), directions: [], current: usual, now: now), usual)
        XCTAssertEqual(TripHabits.tuned(weekdays(1, at: [420, 600, 780]), directions: [], current: usual, now: now), usual)
        // Someone who leaves at very different times, and not the same one on each weekday
        let loose = weekdays(8, at: [420, 600, 780])
        let tuned = TripHabits.tuned(loose, directions: [], current: usual, now: now)
        XCTAssertNotEqual(tuned, usual)
        func score(_ settings: TripHabits.Settings) -> Double {
            return TripHabits.reviews(loose, directions: [], settings: settings, after: nil, now: now, atMost: 42).reduce(0, { $0 + $1.score })
        }
        XCTAssertGreaterThanOrEqual(score(tuned), score(usual) + 3)
        // Goes back once there is no reason for it
        XCTAssertEqual(TripHabits.tuned(weekdays(8, at: [480]), directions: [], current: tuned, now: now), usual)

        // Kept, but not after a reset
        let service = SuggestionService(directory: directory)
        for event in loose {
            await service.logDestination(from: event.from, to: event.choice, date: event.date)
        }
        await service.tune(now: now)
        let reviews = await SuggestionService(directory: directory).reviews(after: nil, now: now)
        XCTAssertTrue(reviews.allSatisfy({ $0.tuned != nil }))
        await service.resetDestinations()
        await service.logDestination(from: "ROCK", to: "EMBR", date: december(17, 8))
        let afterReset = await service.reviews(after: nil, now: now)
        XCTAssertFalse(afterReset.isEmpty)
        XCTAssertTrue(afterReset.allSatisfy({ $0.tuned == nil }))
    }

    func testForecastsBetweenTwoTimes() {
        // Between them, there is no trip close by to say what the usual time is
        for gap in stride(from: 100, through: 240, by: 10) {
            for spread in [45.0, 75.0] {
                let forecasts = TripHabits(weekdays(6, at: [480, 480 + gap]), settings: .init(spread: spread, least: 0.15)).forecast(from: december(21, 6), days: 1)
                XCTAssertFalse(forecasts.isEmpty)
            }
        }
    }

    func testWidgetsShowTheChosenDirection() {
        let now = december(21, 8)
        func train(_ direction: String, _ minutes: Double) -> WidgetSnapshot.Train {
            return .init(destination: direction, color: nil, departs: .init(scheduled: now + minutes * 60, delay: 0, isLive: false), direction: direction)
        }
        var snapshot = WidgetSnapshot(made: now, station: .init(id: "ROCK", name: "Rockridge", direction: "Southbound", trains: [train("Northbound", 3), train("Southbound", 5), train("Northbound", 9)]))
        XCTAssertEqual(snapshot.trains(at: now).map(\.destination), ["Southbound"])
        snapshot.station?.direction = nil
        XCTAssertEqual(snapshot.trains(at: now).count, 3)
        snapshot.station?.direction = "Northbound"
        XCTAssertEqual(snapshot.trains(at: now + 4 * 60).count, 1)
    }

    func testWidgetLinksSayWhereTheyAreFrom() {
        let link = LiveLink.station("ROCK", to: "EMBR", tapped: [.widgetTrip, .widgetReturn])
        XCTAssertEqual(link.absoluteString, "arrival://station/ROCK?to=EMBR&tapped=widget.trip&tapped=widget.return")
        XCTAssertEqual(LiveLink.tapped(link), [.widgetTrip, .widgetReturn])
        XCTAssertEqual(link.lastPathComponent, "ROCK")
        // Live Activities aren't counted, and nothing else can be counted this way
        XCTAssertEqual(LiveLink.station("ROCK", to: nil).absoluteString, "arrival://station/ROCK")
        XCTAssertEqual(LiveLink.tapped(LiveLink.station("ROCK", to: "EMBR")), [])
        XCTAssertEqual(LiveLink.tapped(URL(string: "arrival://station/ROCK?tapped=trip.start")!), [])
    }

    func testWidgetsFollowTheClock() throws {
        let usual = december(21, 8)
        func time(_ minutes: Double, late: Double = 0) -> WidgetSnapshot.Time {
            return .init(scheduled: usual + minutes * 60, delay: late * 60, isLive: late > 0)
        }
        func trip(_ to: String, at hours: Double, chance: Double) -> WidgetSnapshot.Trip {
            return .init(from: "ROCK", to: to, fromName: "Rockridge", toName: to, usual: usual + hours * 60 * 60, chance: chance, starts: usual + (hours - 1.5) * 60 * 60, ends: usual + (hours + 0.75) * 60 * 60, journeys: [-15, 0, 15, 30, 60].map({
                .init(departs: time(hours * 60 + $0, late: 5), arrives: time(hours * 60 + $0 + 20, late: 5), destination: "SFO Airport", color: nil, changes: [])
            }))
        }
        let made = usual - 20 * 60
        let snapshot = WidgetSnapshot(made: made, trips: [trip("EMBR", at: 0, chance: 0.5), trip("DBRK", at: 0.5, chance: 0.9), trip("ANTC", at: 10, chance: 1)], alerts: ["Delays"])
        // The likeliest around now, then the next one
        XCTAssertEqual(snapshot.trips(at: made).map(\.to), ["DBRK", "EMBR", "ANTC"])
        XCTAssertEqual(snapshot.trips(at: usual + 2 * 60 * 60).map(\.to), ["ANTC"])
        XCTAssertEqual(snapshot.trips(at: usual + 11 * 60 * 60), [])
        // Delays count while they are recent
        let first = snapshot.trips[0].journeys[1]
        XCTAssertEqual(snapshot.time(first.departs, at: made), usual + 5 * 60)
        XCTAssertTrue(snapshot.isLive(first.departs, at: made + 60))
        XCTAssertFalse(snapshot.isLive(first.departs, at: made + 6 * 60))
        XCTAssertEqual(snapshot.time(first.departs, at: made + 31 * 60), usual)
        XCTAssertEqual(snapshot.alerts(at: made + 2 * 60 * 60), [])
        // Long before a trip, around when they usually leave rather than the first one
        XCTAssertEqual(snapshot.suggested(for: snapshot.trips[2], at: made).first?.departs.scheduled, usual + 10 * 60 * 60)
        let changes = snapshot.changes(from: made)
        XCTAssertEqual(changes, changes.sorted())
        XCTAssertEqual(changes.first, made)
        XCTAssertLessThanOrEqual(changes.count, 81)
        XCTAssertTrue(changes.contains(usual + 5 * 60))
        XCTAssertEqual(WidgetSnapshot.day(of: december(22, 8), at: made), "Tomorrow")
        XCTAssertEqual(WidgetSnapshot.day(of: december(24, 8), at: made), "Thursday")
        XCTAssertEqual(WidgetSnapshot.shortDay(of: december(22, 8), at: made), "Tue")
        XCTAssertNil(WidgetSnapshot.day(of: usual, at: made))
        XCTAssertEqual(try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }

    func testTripStepsIncludeTheAntiochChange() async throws {
        let core = ArrivalGTFSCore(db: Self.schedule)
        let noon = Date(timeIntervalSince1970: 1_798_056_000) // December 23, 2026, noon in the Bay Area
        // Whether each change is to or from the Antioch train
        for (from, to, expected) in [("ANTC", "ROCK", [true]), ("ROCK", "PCTR", [true]), ("ANTC", "FTVL", [true, false]), ("ANTC", "PITT", []),
                                     ("PITT", "ANTC", []), ("PCTR", "ANTC", []), ("PITT", "ROCK", []), ("ROCK", "PITT", [])] {
            let start = try XCTUnwrap(core.db.stations.byStopID(from)), end = try XCTUnwrap(core.db.stations.byStopID(to))
            let connections = await core.findPaths(from: start, to: end, at: noon, count: 1)
            let plan = TripPlan(connections: try XCTUnwrap(connections.first))
            let changes = plan.steps.compactMap { step -> ArrivalCore.Transfer? in
                if case .tranfer(let change) = step { return change }
                return nil
            }
            XCTAssertEqual(changes.map(\.isConnector), expected, "\(from) to \(to)")
            XCTAssertTrue(changes.allSatisfy { !$0.isConnector || $0.station == "PITT" })
            XCTAssertEqual(plan.steps.count, changes.count * 2 + 1)
        }
    }

    func testLivePlans() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        XCTAssertTrue(manager.isLoadingTrains)
        try await manager.prepare()
        await manager.loadData()
        XCTAssertFalse(manager.isLoadingTrains)
        // Tomorrow, since a time that has passed is planned for today
        let noon = try XCTUnwrap(Calendar(identifier: .gregorian).date(bySettingHour: 12, minute: 0, second: 0, of: .now + 24 * 60 * 60))
        for (from, to, connectors) in [("ANTC", "FTVL", [false, true, false]), ("ROCK", "ANTC", [false, true]), ("ROCK", "SFIA", [false])] {
            let start = try XCTUnwrap(manager.stations.byStopID(from)), end = try XCTUnwrap(manager.stations.byStopID(to))
            let found = await manager.tripPlans(from: start, to: end, time: TripTime(type: .leave, time: noon))
            guard case .tripPlan(let trip)? = found.first?.type else { return XCTFail("no trip") }
            let live = await manager.livePlan(for: trip), plan = try XCTUnwrap(live)
            XCTAssertEqual(plan.legs.map(\.isConnector), connectors)
            XCTAssertEqual([plan.from.station, plan.to.station], [from, to])
            XCTAssertTrue(plan.legs.allSatisfy { $0.day == noon.bartServiceDay && $0.color != nil && !$0.destination.isEmpty }, "\(from) to \(to): \(plan.legs.map { ($0.day, $0.color, $0.destination) })")
            XCTAssertEqual(plan.from.departs, Int(trip.connections[0].startTime.timeIntervalSince1970))
            XCTAssertEqual(plan.to.arrives, Int(trip.connections.last!.endTime.timeIntervalSince1970))
            // Every leg starts where the one before ends, and no stop is missing or out of order
            XCTAssertTrue(zip(plan.legs, plan.legs.dropFirst()).allSatisfy { $0.to.station == $1.from.station })
            XCTAssertEqual(plan.legs.map { $0.stops.count - 1 }.reduce(0, +), trip.connections.count)
            XCTAssertTrue(plan.legs.allSatisfy { leg in zip(leg.stops, leg.stops.dropFirst()).allSatisfy { $0.departs <= $1.arrives } })
            XCTAssertEqual(plan.status(trains: manager.liveTrains(for: plan), at: plan.from.departs - 60).phase, .waiting)
        }
    }

    /// Which trains BART schedules to meet the one before, so that they may wait for it.
    func testTimedTransfers() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        // The Orange and Antioch trains meet at 19th Street all day, but the quickest trip can change somewhere else. The airport
        // train at Coliseum doesn't wait for anyone
        for (from, to, isTimed) in [("FTVL", "ROCK", true), ("FTVL", "OAKL", false)] {
            let start = try XCTUnwrap(manager.stations.byStopID(from)), end = try XCTUnwrap(manager.stations.byStopID(to))
            var timed: [LiveTripPlan.Leg] = []
            for case .tripPlan(let trip) in await manager.tripPlans(from: start, to: end, time: TripTime(type: .now), count: 10).map(\.type) {
                let live = await manager.livePlan(for: trip), plan = try XCTUnwrap(live)
                XCTAssertNotEqual(plan.legs[0].isTimed, true)
                for (before, next) in zip(plan.legs, plan.legs.dropFirst()) where next.isTimed == true {
                    XCTAssertTrue((0...180).contains(next.from.departs - before.to.arrives))
                    timed.append(next)
                }
            }
            XCTAssertEqual(!timed.isEmpty, isTimed, "\(from) to \(to)")
        }
    }

    /// Trips on a train someone picked, to one of its stops.
    func testTripsOnOneTrain() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        let run = try await { () async throws -> LiveRun in
            let runs = await manager.liveRuns(from: "ROCK")
            return try XCTUnwrap(runs.first(where: { $0.leg.stops.count > 3 }))
        }()
        let day = Date(timeIntervalSince1970: TimeInterval(run.leg.from.departs))
        for stop in run.leg.stops.dropFirst() {
            let found = await manager.tripPlan(aboard: run.leg.trip, on: day, from: "ROCK", to: stop.station), trip = try XCTUnwrap(found, stop.station)
            let live = await manager.livePlan(for: trip), plan = try XCTUnwrap(live)
            XCTAssertEqual([plan.from.station, plan.to.station], ["ROCK", stop.station])
            // Trains to Antioch count as two, but nobody has to find another one
            XCTAssertTrue(plan.legs.allSatisfy({ $0.trip == run.leg.trip }))
            XCTAssertEqual([plan.from.departs, plan.to.arrives], [run.leg.from.departs, stop.arrives])
        }
        // Not somewhere this train doesn't go
        let elsewhere = await manager.tripPlan(aboard: run.leg.trip, on: day, from: "ROCK", to: "DUBL")
        XCTAssertNil(elsewhere)
    }

    func testExtraTransferTimeSetting() async throws {
        StubBART.error = .notConnectedToInternet
        let key = ArrivalDataManager.extraTransferMinutesKey, before = UserDefaults.standard.object(forKey: key)
        defer {
            StubBART.error = nil
            UserDefaults.standard.set(before, forKey: key)
        }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        let from = try XCTUnwrap(manager.stations.byStopID("FTVL")), to = try XCTUnwrap(manager.stations.byStopID("OAKL"))
        // How long there is to get to the airport train, at the least
        func shortest(extra minutes: Int) async throws -> TimeInterval {
            UserDefaults.standard.set(minutes, forKey: key)
            let time = TripTime(type: .leave, time: max(Date(timeIntervalSince1970: 1_798_056_000), .now))
            let waits = await manager.tripPlans(from: from, to: to, time: time, count: 10).flatMap({ arrival -> [TimeInterval] in
                guard case .tripPlan(let trip) = arrival.type else { return [] }
                return trip.steps.compactMap({ step in
                    if case .tranfer(let change) = step, change.station == "COLS" { return change.duration }
                    return nil
                })
            })
            return try XCTUnwrap(waits.min())
        }
        let usual = try await shortest(extra: 0), longer = try await shortest(extra: 10)
        XCTAssertGreaterThanOrEqual(usual, 300)
        XCTAssertLessThan(usual, 900)
        XCTAssertGreaterThanOrEqual(longer, 900)
    }

    /// Getting on the wrong train, or not on the right one.
    func testReplanning() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        let rockridge = try XCTUnwrap(manager.stations.byStopID("ROCK")), fruitvale = try XCTUnwrap(manager.stations.byStopID("FTVL"))
        let found = await manager.tripPlans(from: rockridge, to: fruitvale, time: TripTime(type: .now))
        guard case .tripPlan(let trip)? = found.first?.type else { return XCTFail("no trip") }
        let made = await manager.livePlan(for: trip), plan = try XCTUnwrap(made)
        XCTAssertEqual(Set(manager.stations.all.map(\.stopId)), Set(manager.places.keys))

        // Missed: a later train, and never the same one
        let next = await manager.replan(plan, waitingFor: 0, missed: plan.legs[0].trip), after = try XCTUnwrap(next)
        XCTAssertNotEqual(after.legs[0].trip, plan.legs[0].trip)
        XCTAssertGreaterThan(after.from.departs, plan.from.departs)
        XCTAssertEqual([after.from.station, after.to.station], ["ROCK", "FTVL"])

        // What a miss would cost
        let departs = Date(timeIntervalSince1970: TimeInterval(plan.from.departs))
        let backup = await manager.backup(for: plan, leg: 0, departs: departs), later = try XCTUnwrap(backup)
        XCTAssertGreaterThan(later.departs, departs)
        XCTAssertGreaterThan(later.arrives, later.departs)
        XCTAssertGreaterThanOrEqual(Int(later.arrives.timeIntervalSince1970), plan.to.arrives)

        // Every train at the station gets there somehow, even the ones going the other way
        let runs = await manager.liveRuns(from: "ROCK")
        XCTAssertFalse(runs.isEmpty)
        XCTAssertTrue(runs.allSatisfy { $0.leg.from.station == "ROCK" })
        let started = Date.now
        for run in runs.prefix(8) {
            let taken = await manager.replan(plan, from: 0, aboard: run.leg.trip, day: run.leg.day)
            // The last train of a night can leave nothing to change to
            guard let taken else { continue }
            XCTAssertEqual(taken.legs[0].trip, run.leg.trip)
            XCTAssertEqual([taken.from.station, taken.to.station], ["ROCK", "FTVL"])
            XCTAssertTrue(zip(taken.legs, taken.legs.dropFirst()).allSatisfy { $0.to.station == $1.from.station && $0.to.arrives < $1.from.departs }, run.leg.destination)
            XCTAssertNil(taken.status(trains: [], at: taken.from.departs - 60).problem)
        }
        XCTAssertLessThan(Date.now.timeIntervalSince(started), 8)
        let wrongWay = try XCTUnwrap(runs.first { ["Antioch", "Pittsburg/Bay Point"].contains($0.leg.destination) })
        let back = await manager.replan(plan, from: 0, aboard: wrongWay.leg.trip, day: wrongWay.leg.day)
        XCTAssertEqual(back?.legs[0].to.station, "ORIN") // turns around at the first stop, not the last

        // On the way already, and the train to change to is gone: what's behind stays, and there's another one
        if plan.legs.count > 1 {
            let next = plan.legs[0].stops[1].station
            let other = await manager.replan(plan, from: 0, aboard: plan.legs[0].trip, day: plan.legs[0].day, next: next)
            XCTAssertEqual(other?.legs[0].trip, plan.legs[0].trip)
            XCTAssertEqual(other?.to.station, "FTVL")
            let another = await manager.replan(plan, waitingFor: 1, missed: plan.legs[1].trip)
            XCTAssertEqual(another?.legs[0], plan.legs[0])
            XCTAssertNotEqual(another?.legs[1].trip, plan.legs[1].trip)
        }
        // To choose from: every train that goes the right way, and when it gets there
        let begun = Date.now
        let choices = await manager.choices(for: plan, from: 0)
        XCTAssertLessThan(Date.now.timeIntervalSince(begun), 4)
        XCTAssertTrue(choices.contains { $0.run.leg.trip == plan.legs[0].trip && $0.changes == plan.legs.dropLast().map(\.to.name) })
        XCTAssertFalse(choices.contains { ["Antioch", "Pittsburg/Bay Point"].contains($0.run.leg.destination) })
        XCTAssertTrue(choices.allSatisfy { Int($0.arrives.timeIntervalSince1970) > $0.run.leg.from.departs })
        let nowhere = await manager.replan(plan, from: 0, aboard: "nothing", day: "20261223")
        XCTAssertNil(nowhere)
    }

    func testFirstTrainsOfTrips() async throws {
        StubBART.error = .notConnectedToInternet
        defer { StubBART.error = nil }
        let manager = ArrivalDataManager(directory: directory.appendingPathComponent("Schedule"), realtime: RTManager(directory: directory.appendingPathComponent("Live"), session: StubBART.session))
        try await manager.prepare()
        await manager.loadData()
        let from = try XCTUnwrap(manager.stations.byStopID("ROCK")), to = try XCTUnwrap(manager.stations.byStopID("FTVL"))
        let noon = Date(timeIntervalSince1970: 1_798_056_000), later = TripTime(type: .leave, time: max(noon, .now))
        let started = Date.now
        let trains = await manager.firstTrains(from: from, to: to, time: later)
        XCTAssertLessThan(Date.now.timeIntervalSince(started), 3)
        XCTAssertGreaterThanOrEqual(trains.count, 6)
        XCTAssertEqual(trains.count, Set(trains).count)
        // Nobody goes to Fruitvale by way of Antioch
        let status = await manager.liveStation(from, trains: trains)
        XCTAssertFalse(status.trains.isEmpty)
        XCTAssertFalse(status.trains.contains(where: { $0.destination == "Antioch" || $0.destination == "Pittsburg/Bay Point" }), "\(status.trains)")
        XCTAssertEqual(status.trains.map(\.departs), status.trains.map(\.departs).sorted())
        // The same first train and time as the trips themselves
        let plans = await manager.tripPlans(from: from, to: to, time: later)
        guard case .tripPlan(let first)? = plans.first?.type else { return XCTFail("no trip") }
        XCTAssertEqual(status.trains.first?.departs, Int(first.connections[0].startTime.timeIntervalSince1970))
        let none = await manager.liveStation(from, trains: ["20261223_nothing", "bad"])
        XCTAssertTrue(none.trains.isEmpty)
    }

    func testTripStepsGroupRidesByTrain() async throws {
        let core = ArrivalGTFSCore(db: Self.schedule)
        let from = try XCTUnwrap(core.db.stations.byStopID("ROCK")), to = try XCTUnwrap(core.db.stations.byStopID("FTVL"))
        let noon = Date(timeIntervalSince1970: 1_798_056_000) // December 23, 2026, noon in the Bay Area
        let connections = await core.findPaths(from: from, to: to, at: noon, count: 1)
        let plan = TripPlan(connections: try XCTUnwrap(connections.first))
        let rides = plan.steps.compactMap { step -> TripPlanRide? in
            if case .ride(let ride) = step { return ride }
            return nil
        }
        XCTAssertEqual(rides.map(\.trip).count, Set(plan.connections.map(\.tripId)).count)
        XCTAssertEqual(plan.steps.count, rides.count * 2 - 1)
        XCTAssertEqual(rides.first?.startStopTime, plan.connections.first?.startStopTimeId)
        XCTAssertEqual(rides.last?.endStopTime, plan.connections.last?.endStopTimeId)
    }

    /// BART's alerts feed as it was on December 22, 2026.
    private static let alertFeed = Data(base64Encoded: "Cg0KAzEuMBAAGKOZrNkGErsCCgdCU0FfNTYwKq8CKgYKBEJBUlRCMwoxCihodHRwOi8vd3d3LmJhcnQuZ292L3NjaGVkdWxlcy9hZHZpc29yaWVzEgVlbi1VU1IZChcKDkJBUlQuZ292IEFsZXJ0EgVlbi1VU1rUAQrRAQrHAUV4cGVjdCAzMC1taW51dGUgZGVsYXlzIHN0YXJ0aW5nIGF0IDlwbSBlYWNoIG5pZ2h0IG9uIFN1bmRheS1UaHVyc2RheSBmb3IgcmlkZXJzIHRyYXZlbGluZyBiZXR3ZWVuIE1pbGxicmFlLCBTRk8sIGFuZCBEYWx5IENpdHkgc3RhdGlvbnMgZHVlIHRvIHBsYW5uZWQgdHJhaW4gY29udHJvbCBtb2Rlcm5pemF0aW9uIGNvbnN0cnVjdGlvbiB3b3JrLiASBWVuLVVT")!

    func testReadsAlertFeed() throws {
        let alerts = try BARTAlert.alerts(in: Self.alertFeed)
        XCTAssertEqual(alerts.map(\.id), ["BSA_560"])
        XCTAssertNil(alerts.first?.title)
        XCTAssertEqual(alerts.first?.text.hasPrefix("Expect 30-minute delays starting at 9pm"), true)
        XCTAssertEqual(alerts.first?.text.hasSuffix("work."), true)
        XCTAssertEqual(alerts.first?.link?.host, "www.bart.gov")
        // Only the feed's header, which is what is left when there are no alerts
        XCTAssertEqual(try BARTAlert.alerts(in: Self.alertFeed.prefix(15)), [])
        XCTAssertThrowsError(try BARTAlert.alerts(in: Data("<html>".utf8)))
    }

    func testRemembersSeenAlerts() throws {
        func alert(_ text: String, id: String = "1") throws -> BARTAlert {
            var alert = TransitRealtime_Alert()
            var translation = TransitRealtime_TranslatedString.Translation()
            translation.text = text
            alert.descriptionText.translation = [translation]
            return try XCTUnwrap(BARTAlert(id: id, alert: alert, at: .now))
        }
        let name = "testRemembersSeenAlerts"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let seen = SeenAlerts(defaults: defaults)
        let (first, second) = (try alert("10 minute delay"), try alert("Elevator out", id: "2"))
        
        XCTAssertFalse(seen.hasUnseen(in: []))
        XCTAssertTrue(seen.hasUnseen(in: [first]))
        seen.markSeen([first])
        // Still seen after opening the app again
        XCTAssertFalse(SeenAlerts(defaults: defaults).hasUnseen(in: [first]))
        XCTAssertTrue(seen.hasUnseen(in: [first, second]))
        XCTAssertTrue(seen.hasUnseen(in: [try alert("20 minute delay")]))
        seen.markSeen([first, second])
        // One ending isn't news, but it coming back is
        seen.forgetAll(except: [second])
        XCTAssertFalse(seen.hasUnseen(in: [second]))
        XCTAssertTrue(seen.hasUnseen(in: [first, second]))
    }

    func testAlertsShowOnlyWhileActive() {
        func alert(_ text: String, title: String = "", from start: UInt64? = nil, to end: UInt64? = nil) -> BARTAlert? {
            var alert = TransitRealtime_Alert()
            var translation = TransitRealtime_TranslatedString.Translation()
            translation.text = text
            alert.descriptionText.translation = [translation]
            translation.text = title
            alert.headerText.translation = [translation]
            if start != nil || end != nil {
                var period = TransitRealtime_TimeRange()
                if let start = start { period.start = start }
                if let end = end { period.end = end }
                alert.activePeriod = [period]
            }
            return BARTAlert(id: "1", alert: alert, at: Date(timeIntervalSince1970: 1000))
        }
        XCTAssertEqual(alert("Delay", title: "Transbay Tube")?.title, "Transbay Tube")
        XCTAssertEqual(alert("", title: "Only a title")?.text, "Only a title")
        XCTAssertNotNil(alert("Delay", from: 900, to: 1100))
        XCTAssertNotNil(alert("Delay", from: 900))
        XCTAssertNil(alert("Delay", from: 1100))
        XCTAssertNil(alert("Delay", to: 900))
        XCTAssertNil(alert("No delays reported."))
        XCTAssertNil(alert(" "))
    }
}

/// What the phone and the watch tell each other.
final class WatchMessagesTests: XCTestCase {
    private func trip(boarded: Bool = false) -> WatchTrip {
        func stop(_ id: String, _ at: Int, _ sequence: Int) -> LiveTripPlan.Stop {
            return .init(station: id, name: id, sequence: sequence, arrives: at, departs: at)
        }
        let plan = LiveTripPlan(legs: [
            .init(trip: "1", day: "20261224", destination: "SFO Airport", color: "FFFF33", stops: [stop("ROCK", 1000, 0), stop("MCAR", 1300, 1), stop("EMBR", 1900, 2)]),
            .init(trip: "2", day: "20261224", destination: "Millbrae", color: "FF0000", stops: [stop("EMBR", 2300, 0), stop("DALY", 3000, 1)])
        ])!
        return WatchTrip(id: 500, plan: boarded ? plan.boarding(0) : plan, trains: [nil, nil])
    }
    private func state(_ made: Double) -> WatchState {
        return WatchState(made: made, trip: self.trip(), notice: .init(title: "a", body: "b", time: 1), stations: [.init(id: "ROCK", name: "Rockridge", place: .init(latitude: 37.8, longitude: -122.2))], station: "ROCK", channel: .development)
    }
    func testRoundTrips() {
        let reply = WatchReply(state: self.state(5), board: .init(station: "ROCK", made: 5, north: .init(trains: []), south: .init(trains: [])))
        XCTAssertEqual(WatchCoding.unpack(WatchReply.self, from: WatchCoding.pack(reply)), reply)
        for request in [WatchRequest.state, .board(station: "ROCK"), .end(trip: 5), .answer(.init(trip: 1, leg: 0, train: "1", isOnTrain: true, time: 5))] {
            XCTAssertEqual(WatchCoding.unpack(WatchRequest.self, from: WatchCoding.pack(request)), request)
        }
        XCTAssertNil(WatchCoding.unpack(WatchRequest.self, from: ["other": 1]))
    }
    func testOnlyNewerReplaces() {
        XCTAssertTrue(self.state(1).isNewer(than: nil))
        XCTAssertTrue(self.state(2).isNewer(than: self.state(1)))
        XCTAssertFalse(self.state(1).isNewer(than: self.state(1)))
        XCTAssertFalse(self.state(1).isNewer(than: self.state(2)))
    }
    func testOldAnswersDoNothing() {
        func answer(trip: Int = 500, leg: Int = 0, train: String = "1", time: Double = 1010) -> WatchAnswer {
            return .init(trip: trip, leg: leg, train: train, isOnTrain: true, time: time)
        }
        XCTAssertTrue(answer().isStillGood(for: self.trip(), at: 1020))
        XCTAssertFalse(answer(trip: 400).isStillGood(for: self.trip(), at: 1020))
        // They were put on another train meanwhile
        XCTAssertFalse(answer(train: "9").isStillGood(for: self.trip(), at: 1020))
        XCTAssertFalse(answer().isStillGood(for: self.trip(), at: 1700))
        // Already waiting for the next train
        XCTAssertFalse(answer(time: 1950).isStillGood(for: self.trip(), at: 2000))
        XCTAssertFalse(answer(leg: 1, train: "2", time: 3090).isStillGood(for: self.trip(), at: 3100))
    }
    func testKeepsPredictionsWithoutNewOnes() {
        let live = LiveTrain(stops: ["MCAR": .init(arrives: 1420, departs: 1420, isLive: true), "EMBR": .init(arrives: 2020, isLive: true)], asOf: 1100)
        let trip = self.trip(boarded: true).updated(with: [live, nil], at: 1100)
        XCTAssertEqual(trip.status(at: 1110).arrives, 2020)
        XCTAssertTrue(trip.status(at: 1110).isLive)
        let later = trip.updated(with: [nil, nil], at: 1500)
        XCTAssertEqual(later.status(at: 1500).arrives, 2020)
        XCTAssertFalse(later.status(at: 1500).isLive)
        // For another number of trains, such as from before the trip changed
        XCTAssertEqual(trip.updated(with: [nil], at: 1500), trip)
    }
    func testKeepsTimesByThePhonesLocationForAWhile() {
        let own = LiveTrain(stops: ["EMBR": .init(arrives: 2200, departs: 2200, isLive: true)], asOf: 1100), server = LiveTrain(stops: ["EMBR": .init(arrives: 1950, departs: 1950, isLive: true)], asOf: 1200)
        let other = LiveTrain(stops: ["DALY": .init(arrives: 3100, isLive: true)], asOf: 1200)
        var trip = self.trip(boarded: true)
        trip.trains = [own, nil]
        trip.located = .init(leg: 0, until: 1340)
        let updated = trip.updated(with: [server, other], at: 1200)
        XCTAssertEqual(updated.trains[0]?.stops["EMBR"]?.arrives, 2200)
        // The next train doesn't go by the phone
        XCTAssertEqual(updated.trains[1]?.stops["DALY"]?.arrives, 3100)
        XCTAssertEqual(trip.updated(with: [nil, nil], at: 1200).trains[0]?.stops["EMBR"]?.isLive, true)
        XCTAssertEqual(trip.updated(with: [LiveTrain(isCanceled: true), nil], at: 1200).trains[0]?.isCanceled, true)
        XCTAssertEqual(trip.updated(with: [server, other], at: 1340).trains[0]?.stops["EMBR"]?.arrives, 1950)
    }
}
