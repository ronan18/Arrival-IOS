//
//  MacWidgets.swift
//  ArrivalMac
//

import ArrivalCore
import WidgetKit

/// Leaves widgets what they show. They go on with that by themselves while Arrival isn't open.
@MainActor
enum MacWidgets {
    /// Often enough for delays, without working out trips all the time.
    private static let interval: TimeInterval = 10 * 60
    private static var last = Date.distantPast
    private static var isPublishing = false
    
    /// - Parameter force: whether something changed that widgets should show soon.
    static func publish(force: Bool = false) async {
        let service = TransitService.shared
        guard !self.isPublishing, !service.stations.isEmpty, self.last.timeIntervalSinceNow < -(force ? 60 : self.interval) else {
            return
        }
        self.isPublishing = true
        defer { self.isPublishing = false }
        // Without any widgets it's only worth it once, for the list of stations to pick from
        guard !(await WidgetMaker.widgets()).isEmpty || WidgetStations.saved() == nil else {
            return
        }
        self.last = .now
        do {
            try await WidgetMaker.snapshot(closest: service.nearby.first, last: service.station(TransitService.lastStation)).save()
            try await WidgetMaker.saveStations(all: false)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            print("error saving widgets", error)
        }
    }
}
