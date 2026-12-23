//
//  TripAnswer.swift
//  Arrival
//

import AppIntents
import Foundation

// The buttons on a trip's Live Activity. The widget shows them, and iOS runs them in the app, so both include this file.

/// Says whether someone got on the train that just left.
@available(iOS 17.0, *)
struct TripAnswer: LiveActivityIntent {
    static var title: LocalizedStringResource = "Answer Whether You're on the Train"
    static var isDiscoverable = false
    
    @Parameter(title: "On the train", description: "Whether you got on the train.") var isOnTrain: Bool
    
    init() {}
    init(isOnTrain: Bool) {
        self.isOnTrain = isOnTrain
    }
    func perform() async throws -> some IntentResult {
        await TripAnswerHandler.handle(self.isOnTrain)
        return .result()
    }
}

@MainActor
enum TripAnswerHandler {
    /// Set by the app when it starts.
    static var handle: (Bool) async -> Void = {_ in }
}
