//
//  ArrivalTests.swift
//  ArrivalTests
//
//  Created by Ronan Furuta on 8/9/23.
//

import ArrivalLive
import XCTest
@testable import Arrival

@MainActor
final class ArrivalTests: XCTestCase {
    static func leg(at now: Int) -> LiveTripPlan.Leg {
        var leg = LiveTripPlan.Leg(trip: "test", day: "20261224", destination: "Daly City", color: nil, stops: ["WOAK", "EMBR", "MONT", "POWL"].enumerated().map({ .init(station: $1, name: ["West Oakland", "Embarcadero", "Montgomery St", "Powell St"][$0], sequence: $0, arrives: now - 200 + $0 * 240, departs: now - 180 + $0 * 240) }))
        leg.isBoarded = true
        return leg
    }
    /// What the recorder writes has to be readable by the tests that replay it.
    func testRecordsRides() throws {
        let recorder = RideRecorder.shared, now = Int(Date.now.timeIntervalSince1970), leg = Self.leg(at: now)
        let before = Set(recorder.files)
        recorder.start()
        XCTAssertNil(recorder.failure)
        recorder.follow(leg)
        XCTAssertEqual(recorder.next, "EMBR")
        recorder.add([LiveSpot(place: .init(latitude: 37.8, longitude: -122.3), accuracy: 5, time: now, speed: 20)])
        let train = LiveTrain(stops: ["EMBR": .init(arrives: now + 40, isLive: true)], asOf: now)
        recorder.add(train)
        // Nothing new
        recorder.add(train)
        recorder.mark(.opened)
        XCTAssertEqual(recorder.next, "MONT")
        recorder.mark(.opened)
        recorder.undo()
        XCTAssertEqual(recorder.next, "MONT")
        recorder.mark(.moved)
        recorder.stop()
        // Not after it stopped
        recorder.mark(.halted)
        let file = try XCTUnwrap(recorder.files.first(where: { !before.contains($0) }))
        defer {
            recorder.delete(file)
        }
        let recording = RideRecording(try Data(contentsOf: file))
        XCTAssertEqual(recording.lines.compactMap(\.leg), [leg])
        XCTAssertEqual(recording.lines.compactMap(\.spot).count, 1)
        XCTAssertEqual(recording.lines.compactMap(\.train), [train])
        XCTAssertEqual(recording.lines.compactMap(\.mark?.kind), [.opened, .moved])
        XCTAssertNotNil(recording.visits(of: leg)[1].departs)
    }
    func testSaysWhenItIsAnEstimate() throws {
        let now = Int(Date.now.timeIntervalSince1970), leg = Self.leg(at: now), plan = try XCTUnwrap(LiveTripPlan(legs: [leg]))
        func status(asOf: Int) -> LiveTripStatus {
            return plan.status(trains: [LiveTrain(stops: Dictionary(uniqueKeysWithValues: leg.stops.map({ ($0.station, .init(arrives: $0.arrives, departs: $0.departs, isLive: true)) })), asOf: asOf)], at: now)
        }
        let sure = status(asOf: now), rough = status(asOf: now - 300)
        XCTAssertEqual(TripWords.riding(sure, at: now), "in 8 min")
        XCTAssertEqual(TripWords.riding(rough, at: now), "in about 8 to 10 min")
    }
}
