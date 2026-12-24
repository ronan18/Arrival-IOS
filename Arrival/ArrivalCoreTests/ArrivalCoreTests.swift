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

        XCTAssertEqual(SpokenAnswer.problem(.ended(lastDay)), "The BART schedule on this device ended December 31, and I couldn't download the new one. Check your connection and try again.")
        XCTAssertEqual(SpokenAnswer.problem(.notReplaced(lastDay)), "The BART schedule on this device ended December 31, and BART doesn't have a new one yet.")
        XCTAssertEqual(SpokenAnswer.problem(.tooFarAhead(lastDay)), "The BART schedule on this device only goes through December 31.")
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
        let noon = Date(timeIntervalSince1970: 1_798_056_000)
        for (from, to, connectors) in [("ANTC", "FTVL", [false, true, false]), ("ROCK", "ANTC", [false, true]), ("ROCK", "SFIA", [false])] {
            let start = try XCTUnwrap(manager.stations.byStopID(from)), end = try XCTUnwrap(manager.stations.byStopID(to))
            let found = await manager.tripPlans(from: start, to: end, time: TripTime(type: .leave, time: noon))
            guard case .tripPlan(let trip)? = found.first?.type else { return XCTFail("no trip") }
            let live = await manager.livePlan(for: trip), plan = try XCTUnwrap(live)
            XCTAssertEqual(plan.legs.map(\.isConnector), connectors)
            XCTAssertEqual([plan.from.station, plan.to.station], [from, to])
            XCTAssertTrue(plan.legs.allSatisfy { $0.day == "20261223" && $0.color != nil && !$0.destination.isEmpty })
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
