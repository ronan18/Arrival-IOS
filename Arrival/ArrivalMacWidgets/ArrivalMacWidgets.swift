//
//  ArrivalMacWidgets.swift
//  ArrivalMacWidgets
//

import SwiftUI
import WidgetKit

/// The iPhone app's widgets, for the desktop and Notification Center.
@main
struct ArrivalMacWidgets: WidgetBundle {
    var body: some Widget {
        NextTripWidget()
        TripsAheadWidget()
        StationWidget()
    }
}
