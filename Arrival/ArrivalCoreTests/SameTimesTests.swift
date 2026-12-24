//
//  SameTimesTests.swift
//  ArrivalCoreTests
//

import XCTest
import ArrivalGTFS
import ArrivalLive
import SwiftProtobuf
@testable import ArrivalCore

/// The app and Arrival's server both turn BART's feed into times, each with code of its own. This and `SameTimesTests` in Arrival-Recorder
/// go through the same recording and have to end up with the same answers. See the README in Arrival-GTFS/Tests/SameTimes.
final class SameTimesTests: XCTestCase {
    private struct Answer: Codable {
        let plan: LiveTripPlan
        let train: LiveTrain?
    }
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Arrival-GTFS/Tests/SameTimes").standardizedFileURL

    func testMatchesTheServer() async throws {
        try await self.check("feed")
    }
    func testMatchesTheServerWhenBARTChangesTrains() async throws {
        try await self.check("feed-changed")
    }

    private func check(_ name: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("schedule"), to: directory.appendingPathComponent("current"))
        // It never ends, or the app would use the one it comes with instead
        try Data(#"{"version":"recorded","firstDay":"20260810","lastDay":"20991231"}"#.utf8).write(to: directory.appendingPathComponent("current/arrival_feed.json"))

        let feed = try TransitRealtime_FeedMessage(serializedData: Data(contentsOf: folder.appendingPathComponent("\(name).pb")))
        let manager = ArrivalDataManager(directory: directory, correctionFile: directory.appendingPathComponent("correction.json"))
        manager.clock = { Date(timeIntervalSince1970: TimeInterval(feed.header.timestamp)) }
        await manager.loadData()
        manager.setLiveCorrections(try Data(contentsOf: folder.appendingPathComponent("corrections.json")))
        await manager.handleRTUpdate(feed)

        let answers = try JSONDecoder().decode([Answer].self, from: Data(contentsOf: folder.appendingPathComponent("\(name)-answers.json")))
        XCTAssertGreaterThan(answers.count, 100)
        for answer in answers {
            let leg = answer.plan.legs[0], train = manager.liveTrains(for: answer.plan)[0], id = "Train \(leg.trip) from \(leg.from.station) to \(leg.to.station)"
            XCTAssertEqual(train?.isCanceled ?? false, answer.train?.isCanceled ?? false, id)
            for stop in leg.stops {
                XCTAssertEqual(train?.stops[stop.station], answer.train?.stops[stop.station], "\(id), at \(stop.station)")
            }
        }
    }
}
