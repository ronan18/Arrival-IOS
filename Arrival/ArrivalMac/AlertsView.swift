//
//  AlertsView.swift
//  ArrivalMac
//

import ArrivalCore
import SwiftUI

struct AlertsView: View {
    @Environment(TransitService.self) private var service
    var body: some View {
        Group {
            if let alerts = self.service.alerts, !alerts.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        if (self.service.alertsFailed) {
                            Text("Couldn't check for new alerts. These may be out of date.").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(alerts) {alert in
                            VStack(alignment: .leading, spacing: 5) {
                                if let title = alert.title {
                                    Text(title).font(.headline)
                                }
                                Text(alert.text).font(alert.title == nil ? .headline : .body)
                                if let link = alert.link {
                                    Link("Learn more", destination: link)
                                }
                            }.textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
                        }
                    }.padding(12)
                }
            } else if (self.service.alertsFailed) {
                ContentUnavailableView("Couldn't Load Alerts", systemImage: "wifi.exclamationmark", description: Text("Check your internet connection, then try again."))
            } else if (self.service.alerts == nil) {
                ProgressView()
            } else {
                ContentUnavailableView("No Delays Reported", systemImage: "clock.badge.checkmark", description: Text("BART has not reported any issues with train service."))
            }
        }.frame(minWidth: 320, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity).background(Color("BoardBackground")).onAppear {
            self.service.markAlertsSeen()
        }.onChange(of: self.service.alerts) {
            self.service.markAlertsSeen()
        }.task {
            await self.service.refreshAlerts()
            self.service.markAlertsSeen()
        }
    }
}
