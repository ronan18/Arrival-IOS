//
//  ArrivalMacTests.swift
//  ArrivalMacTests
//

import CoreLocation
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import ArrivalCore
@testable import ArrivalGTFS
@testable import ArrivalMac

/// Answers only when told to, so that tests decide the order.
@MainActor
private final class SlowSource: TrainSource {
    var trains: [String: [Arrival]] = [:]
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    var held: Set<String> = []
    private(set) var tripTimes: [TripTime] = []
    
    private func hold(_ station: String) async {
        guard self.held.contains(station) else {
            return
        }
        await withCheckedContinuation({ self.waiting[station, default: []].append($0) })
    }
    func isWaiting(_ station: String) -> Bool {
        return self.waiting[station]?.isEmpty == false
    }
    func release(_ station: String) {
        self.held.remove(station)
        self.waiting.removeValue(forKey: station)?.forEach({ $0.resume() })
    }
    func trains(from station: Stop) async -> [Arrival] {
        await self.hold(station.stopId)
        return self.trains[station.stopId] ?? []
    }
    func trips(from: Stop, to: Stop, time: TripTime) async -> [Arrival] {
        self.tripTimes.append(time)
        await self.hold(from.stopId)
        return self.trains[from.stopId + to.stopId] ?? []
    }
}

@MainActor
final class ArrivalMacTests: XCTestCase {
    /// The schedule that comes with the app, in a folder of its own.
    private static var loaded: ArrivalGTFSCore? = nil
    private func schedule() async throws -> ArrivalGTFSCore {
        if let loaded = Self.loaded {
            return loaded
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let schedule = ArrivalGTFSCore(db: await GTFSFeedStore(directory: folder).load())
        Self.loaded = schedule
        return schedule
    }
    private func eventually(_ message: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssert(condition(), message)
    }
    private func date(_ text: String) -> Date {
        return ISO8601DateFormatter().date(from: text)!
    }
    /// A train at a station today, `minutes` from now by its delay.
    private func train(_ db: GTFSDB, at station: String, in minutes: Double, skipping: Int = 0) throws -> Arrival {
        var time = try XCTUnwrap(db.stopTimes.all.filter({ $0.stopId == station }).dropFirst(skipping).first)
        let trip = try XCTUnwrap(db.trips.byTripID(time.tripId)), route = try XCTUnwrap(db.routes.byRouteID(trip.routeId))
        time.serviceDay = .now
        time.departureDelay = Date.now.addingTimeInterval(minutes * 60).timeIntervalSince(Date(bartTime: time.departureTime, on: .now))
        return Arrival(type: .train(Train(stopTime: time, trip: trip, route: route)))
    }
    /// A ride between the first and last stops of some train on the day of service that `day` is part of.
    private func trip(_ db: GTFSDB, on day: Date, after start: String, delay: TimeInterval = 0) throws -> Arrival {
        func last(_ stop: StopTime) -> StopTime? {
            return db.stopTimes.byTripID(stop.tripId)?.max(by: { $0.stopSequence < $1.stopSequence })
        }
        // Not one that is already at its last stop
        let first = try XCTUnwrap(db.stopTimes.all.first(where: {stop in stop.departureTime >= start && last(stop).map({ $0.arrivalTime > stop.departureTime }) == true }))
        let last = try XCTUnwrap(last(first))
        let route = try XCTUnwrap(db.trips.byTripID(first.tripId)?.routeId)
        return Arrival(type: .tripPlan(TripPlan(connections: [Connection(start: first, end: last, tripId: first.tripId, routeId: route, day: ServiceDay(containing: day), startDelay: delay, endDelay: delay)])))
    }
    
    // MARK: Boards
    
    func testWindowsKeepTheirOwnStations() async throws {
        let db = try await self.schedule().db
        let service = TransitService(stations: db.stations.all), source = SlowSource()
        source.trains = ["EMBR": [try self.train(db, at: "EMBR", in: 5)], "ROCK": [try self.train(db, at: "ROCK", in: 7)]]
        let one = BoardModel(BoardState(from: "EMBR"), source: source, service: service)
        let two = BoardModel(BoardState(from: "ROCK"), source: source, service: service)
        await one.load()
        await two.load()
        XCTAssertEqual(one.shown.map(\.id), source.trains["EMBR"]?.map(\.id))
        XCTAssertEqual(two.shown.map(\.id), source.trains["ROCK"]?.map(\.id))
        two.show(from: "EMBR", to: "ROCK", isRemembered: false)
        XCTAssertEqual(one.state.from, "EMBR")
        XCTAssertNil(one.state.to)
    }
    func testColumnsByDirection() async throws {
        let db = try await self.schedule().db
        let service = TransitService(stations: db.stations.all), source = SlowSource()
        let trains = try (0..<12).map({ try self.train(db, at: "EMBR", in: Double(40 - $0 * 3), skipping: $0 * 20) })
        source.trains = ["EMBR": trains, "EMBRROCK": [try self.trip(db, on: .now + 24 * 60 * 60, after: "08:00:00")]]
        let board = BoardModel(BoardState(from: "EMBR"), source: source, service: service)
        XCTAssert(board.columns.isEmpty)
        await board.load()
        XCTAssertEqual(board.columns.map(\.title), ["Northbound", "Southbound"])
        for column in board.columns {
            XCTAssert(column.arrivals.allSatisfy({arrival in
                guard case .train(let train) = arrival.type else {
                    return false
                }
                return train.trainDirection == column.direction
            }))
            XCTAssertEqual(column.arrivals.map(\.id), board.shown.map(\.id).filter({ column.arrivals.map(\.id).contains($0) }), "Soonest first")
        }
        XCTAssertEqual(board.columns.flatMap(\.arrivals).count, board.shown.count, "No train is left out")
        
        // At the end of a line all trains go one way
        source.trains["EMBR"] = board.columns[1].arrivals
        await board.load()
        XCTAssertEqual(board.columns.map(\.title), ["Southbound"])
        
        board.show(from: "EMBR", to: "ROCK", isRemembered: false)
        await board.load()
        XCTAssertEqual(board.columns.map(\.title), [nil])
    }
    func testDropsLateAnswers() async throws {
        let db = try await self.schedule().db
        let service = TransitService(stations: db.stations.all), source = SlowSource()
        source.trains = ["EMBR": [try self.train(db, at: "EMBR", in: 5)], "ROCK": [try self.train(db, at: "ROCK", in: 7)]]
        source.held = ["EMBR"]
        let board = BoardModel(BoardState(from: "ASHB"), source: source, service: service)
        board.show(from: "EMBR", isRemembered: false)
        await self.eventually("asks for the first station") { source.isWaiting("EMBR") }
        board.show(from: "ROCK", isRemembered: false)
        await self.eventually("shows the second station") { board.arrivals != nil }
        source.release("EMBR")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(board.shown.map(\.id), source.trains["ROCK"]?.map(\.id))
    }
    func testKeepsTheTimeOnlyForTrips() async throws {
        let db = try await self.schedule().db
        let source = SlowSource()
        let board = BoardModel(BoardState(from: "EMBR"), source: source, service: TransitService(stations: db.stations.all))
        let later = TripTime(type: .leave, time: .now + 3600)
        board.setTime(later)
        XCTAssertEqual(board.time.type, .now, "Trains are always the next ones")
        board.show(from: "EMBR", to: "ROCK", isRemembered: false)
        board.setTime(later)
        await self.eventually("plans for that time") { source.tripTimes.contains(later) }
        board.swap()
        XCTAssertEqual([board.state.from, board.state.to], ["ROCK", "EMBR"])
        XCTAssertEqual(board.time, later)
        board.setTo(nil)
        XCTAssertEqual(board.time.type, .now)
        board.show(from: "ROCK", to: "ROCK", isRemembered: false)
        XCTAssertNil(board.state.to, "Nobody goes to where they are")
    }
    func testHidesTrainsThatLeft() async throws {
        let db = try await self.schedule().db
        let source = SlowSource()
        let gone = try self.train(db, at: "EMBR", in: -2), late = try self.train(db, at: "EMBR", in: 9, skipping: 1), next = try self.train(db, at: "EMBR", in: 4, skipping: 2)
        source.trains = ["EMBR": [gone, late, next]]
        let board = BoardModel(BoardState(from: "EMBR"), source: source, service: TransitService(stations: db.stations.all))
        await board.load()
        XCTAssertEqual(board.shown.map(\.id), [next.id, late.id])
    }
    func testRestoresWhatAWindowShowed() async throws {
        let db = try await self.schedule().db
        let source = SlowSource()
        source.trains = ["EMBRROCK": [try self.train(db, at: "EMBR", in: 5)]]
        let board = BoardModel(BoardState(from: "ASHB"), source: source, service: TransitService(stations: db.stations.all))
        let before = BoardState(from: "EMBR", to: "ROCK")
        board.restore(before)
        await self.eventually("plans the trip again") { board.shown.count == 1 }
        XCTAssertEqual(board.state, before)
        board.restore(BoardState())
        XCTAssertEqual(board.state, before, "Nothing saved is no reason to forget the station")
    }
    func testStartsWithoutStations() async throws {
        // Such as a restored window before the schedule has loaded
        let board = BoardModel(BoardState(from: "EMBR", to: "ROCK"), source: SlowSource(), service: TransitService())
        await board.load()
        XCTAssertNil(board.arrivals)
        XCTAssertEqual([board.state.from, board.state.to], ["EMBR", "ROCK"])
    }
    
    // MARK: Location
    
    func testNearbyOnlyInTheBayArea() async throws {
        let stations = try await self.schedule().db.stations.all
        let embarcadero = CLLocation(latitude: 37.7929, longitude: -122.3969), vermont = CLLocation(latitude: 44.4759, longitude: -73.2121)
        XCTAssertEqual(TransitService.nearby(stations, to: embarcadero).first?.stopId, "EMBR")
        XCTAssertEqual(TransitService.nearby(stations, to: vermont), [])
        XCTAssertEqual(TransitService.nearby(stations, to: nil), [])
        XCTAssertEqual(TransitService.nearby([], to: embarcadero), [])
    }
    
    // MARK: Export
    
    func testExportsTheSameMomentEverywhere() async throws {
        let db = try await self.schedule().db
        let trip = try self.trip(db, on: self.date("2026-12-24T20:00:00Z"), after: "12:00:00", delay: 300)
        let departs = trip.departure(with: [:])
        let home = TripExport(trip, realtime: [:], zone: .bayArea, name: { $0 })
        let away = TripExport(trip, realtime: [:], zone: TimeZone(identifier: "America/New_York")!, name: { $0 })
        XCTAssertFalse(home.text.contains("Pacific Time"))
        XCTAssertEqual(away.text, home.text + " (Pacific Time)")
        XCTAssertEqual(home.event?.starts, departs)
        XCTAssertEqual(home.event, away.event)
        let file = try XCTUnwrap(String(data: XCTUnwrap(away.calendar()), encoding: .utf8))
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        XCTAssert(file.contains("\r\nDTSTART:\(utc.string(from: departs))\r\n"))
        XCTAssert(file.hasPrefix("BEGIN:VCALENDAR\r\n") && file.hasSuffix("END:VCALENDAR\r\n"))
        XCTAssert(file.components(separatedBy: "\r\n").allSatisfy({ $0.utf8.count <= 75 }))
    }
    func testExportsTripsAfterMidnight() async throws {
        let db = try await self.schedule().db
        // The day of service is still the 24th
        let trip = try self.trip(db, on: self.date("2026-12-24T20:00:00Z"), after: "24:00:00")
        let event = try XCTUnwrap(TripExport(trip, realtime: [:], zone: .bayArea, name: { $0 }).event)
        XCTAssertGreaterThanOrEqual(event.starts, self.date("2026-12-25T08:00:00Z"))
        XCTAssertLessThan(event.starts, self.date("2026-12-25T11:00:00Z"))
        XCTAssertGreaterThan(event.ends, event.starts)
    }
    func testTrainsAreOnlyText() async throws {
        let db = try await self.schedule().db
        let export = TripExport(try self.train(db, at: "EMBR", in: 5), realtime: [:], name: { $0 })
        XCTAssertNil(export.event)
        XCTAssertNil(export.calendar())
        XCTAssert(export.text.hasPrefix("BART train to "))
    }
    
    func testDragsAsAnEventAndText() async throws {
        let db = try await self.schedule().db
        let trip = TripExport(try self.trip(db, on: self.date("2026-12-24T20:00:00Z"), after: "12:00:00"), realtime: [:], name: { $0 })
        let dragged = NSItemProvider()
        dragged.register(trip)
        XCTAssert(dragged.hasItemConformingToTypeIdentifier(UTType.calendarEvent.identifier))
        let isEvent = self.expectation(description: "Calendar and Finder get a file")
        _ = dragged.loadFileRepresentation(forTypeIdentifier: UTType.calendarEvent.identifier) {file, _ in
            if let file = file, let text = try? String(contentsOf: file, encoding: .utf8), text.hasPrefix("BEGIN:VCALENDAR") {
                isEvent.fulfill()
            }
        }
        let isText = self.expectation(description: "Mail and Messages get text")
        _ = dragged.loadObject(ofClass: String.self) {text, _ in
            if (text == trip.text) {
                isText.fulfill()
            }
        }
        await self.fulfillment(of: [isEvent, isText], timeout: 5)
    }
    func testPrintsEveryLine() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("board.pdf")
        try? FileManager.default.removeItem(at: file)
        let info = NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        // More than one page
        let operation = PrintedBoard(title: "Embarcadero to Antioch", lines: (1...60).map({ "Train number \($0)" }), note: "Live times").operation(info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        XCTAssert(operation.run())
        let paper = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertGreaterThan(paper.pageCount, 1)
        XCTAssert(paper.string?.contains("Embarcadero to Antioch") == true)
        XCTAssert(paper.string?.contains("Train number 60") == true)
    }
    
    // MARK: Reminders
    
    func testRemindersFollowDelays() {
        XCTAssertEqual(Reminders.lead(travel: 600, buffer: 5, fixed: 15), 900)
        XCTAssertEqual(Reminders.lead(travel: nil, buffer: 5, fixed: 20), 1200)
        var reminder = Reminder(stopTimeId: "1", station: "EMBR", stationName: "Embarcadero", destination: "Antioch", scheduled: self.date("2026-12-24T20:00:00Z"), delay: 0, lead: 900)
        let id = reminder.id
        XCTAssertEqual(reminder.fires, self.date("2026-12-24T19:45:00Z"))
        reminder.delay = 240
        XCTAssertEqual(reminder.fires, self.date("2026-12-24T19:49:00Z"))
        XCTAssertEqual(reminder.id, id, "It has to replace the one before")
    }
    
    // MARK: Favorites
    
    func testFavoritesCanBeUndone() throws {
        let name = "ArrivalMacTests.favorites"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        func step(_ change: () -> Void) {
            undo.beginUndoGrouping()
            change()
            undo.endUndoGrouping()
        }
        let favorites = Favorites(defaults: defaults)
        let home = Favorite(from: "ROCK"), work = Favorite(from: "ROCK", to: "EMBR"), airport = Favorite(from: "SFIA")
        [home, work, airport].forEach({ favorite in step { favorites.toggle(favorite, undo: undo) } })
        step { favorites.move([0], to: 3, undo: undo) }
        XCTAssertEqual(favorites.all, [work, airport, home])
        XCTAssertEqual(Favorites(defaults: defaults).all, favorites.all)
        undo.undo()
        XCTAssertEqual(favorites.all, [home, work, airport])
        undo.redo()
        XCTAssertEqual(favorites.all, [work, airport, home])
        step { favorites.toggle(work, undo: undo) }
        undo.undo()
        XCTAssertEqual(favorites.all, [work, airport, home])
    }
}
