//
//  LiveDataStatus.swift
//  Arrival
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS

/// A small note for when the times shown aren't live. Shows nothing when they are, or while finding out.
struct LiveDataStatus: View {
    let source: RealtimeSource?
    
    var body: some View {
        switch source {
        case nil, .live:
            EmptyView()
        case .offline(let saved):
            self.note("Offline", saved: saved, icon: "wifi.slash")
        case .unavailable(let saved):
            self.note("Live times unavailable", saved: saved, icon: "exclamationmark.icloud")
        }
    }
    private func note(_ title: String, saved: Date?, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title + (saved.map({ " · last fetched: \($0.bayTime)" }) ?? "")).lineLimit(1).minimumScaleFactor(0.8)
        }.font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity).padding(.bottom, 5).accessibilityElement(children: .combine).transition(.opacity)
    }
}

/// Marks a time that includes what BART says about the train: live, or saved from earlier.
struct LiveBadge: View {
    @EnvironmentObject var appState: AppState
    
    var body: some View {
        let isLive = self.appState.realtimeSource == .live
        Image(systemName: isLive ? "wifi" : "clock.arrow.circlepath").font(.system(size: 9)).accessibilityLabel(isLive ? "live" : "saved")
    }
}
