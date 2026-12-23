//
//  StationLiveButton.swift
//  Arrival
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import SwiftUI

/// Puts the station's next trains on the Lock Screen, or takes them off.
struct StationLiveButton: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var updates = LiveUpdates.shared
    
    /// The one with a clock is new in iOS 18.
    private static var icon: String {
        if #available(iOS 18.0, *) {
            return "app.badge.clock"
        }
        return "app.badge"
    }
    private var isOn: Bool {
        return self.updates.station != nil && self.updates.station?.station == self.appState.fromStation?.stopId
    }
    var body: some View {
        if (self.updates.isAvailable) {
            Button(action: {
                Task {
                    if (self.isOn) {
                        await self.updates.endStation()
                    } else {
                        Usage.count(.liveStation)
                        await self.appState.startStationActivity()
                    }
                }
            }) {
                Image(systemName: Self.icon).foregroundColor(self.isOn ? Color("ArrivalBlue") : .white).background {
                    // White behind it while it's on, without moving the icons beside it
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white).padding(-4).opacity(self.isOn ? 1 : 0)
                }
            }.disabled(!self.isOn && !self.appState.canStartStationActivity).accessibilityLabel("Next trains on Lock Screen").accessibilityValue(self.isOn ? "on" : "off")
        }
    }
}

extension TrainDirection {
    var live: LiveDirection {
        return self == .north ? .north : .south
    }
}
extension LiveDirection {
    var train: TrainDirection {
        return self == .north ? .north : .south
    }
}
