//
//  ArrivalWidgets.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

@main
struct ArrivalWidgets: WidgetBundle {
    var body: some Widget {
        NextTripWidget()
        TripsAheadWidget()
        StationWidget()
        TripLiveActivity()
        StationLiveActivity()
    }
}

/// Keeps what is in the expanded Dynamic Island out of its round corners.
enum IslandInset {
    static let side: CGFloat = 10
    static let top: CGFloat = 4
    static let bottom: CGFloat = 8
}
