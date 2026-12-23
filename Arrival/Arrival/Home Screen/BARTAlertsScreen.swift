//
//  BARTAlertsScreen.swift
//  Arrival
//

import SwiftUI
import ArrivalCore

struct BARTAlertsScreen: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        NavigationView {
            List() {
                if let alerts = self.appState.alerts, !alerts.isEmpty {
                    if (self.appState.alertsFailed) {
                        Text("Couldn't check for new alerts. These may be out of date.").font(.caption).foregroundColor(.gray).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                    }
                    ForEach(alerts) {alert in
                        BARTAlertCard(alert: alert).siriAlert(alert.id).listRowSeparator(.hidden).listRowInsets(EdgeInsets()).padding(.vertical, 5)
                    }
                } else if (self.appState.alertsFailed) {
                    self.message("Couldn't Load Alerts", "Check your internet connection, then pull down to try again.", icon: "wifi.exclamationmark", color: .gray)
                } else if (self.appState.alerts == nil) {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 100).listRowSeparator(.hidden)
                } else {
                    self.message("No Delays Reported", "BART has not reported any issues with train service. If an issue is reported, a yellow badge will appear on the warning icon.", icon: "clock.badge.checkmark.fill", color: .green)
                }
            }.listStyle(.plain).padding().refreshable {
                await self.appState.refreshAlerts()
            }.navigationBarTitle("Alerts").navigationBarItems(trailing: Button(action: {
                self.dismiss()
            }) {
                Text("Done").foregroundColor(Color("TextColor"))
            }).navigationBarTitleDisplayMode(.large)
        }.navigationViewStyle(.stack).onAppear {
            self.appState.markAlertsSeen()
        }.onChange(of: self.appState.alerts, perform: {_ in
            // Ones that load while this is open are seen too
            self.appState.markAlertsSeen()
        }).task {
            await self.appState.refreshAlerts()
        }
    }
    
    private func message(_ title: String, _ text: String, icon: String, color: Color) -> some View {
        VStack(alignment: .center) {
            Image(systemName: icon).font(.system(size: 100)).symbolRenderingMode(.hierarchical).padding().foregroundColor(color).accessibilityHidden(true)
            Text(title).font(.title2).bold()
            Text(text).font(.subheadline).multilineTextAlignment(.center)
        }.foregroundColor(Color("TextColor")).frame(maxWidth: .infinity).padding(.top, 60).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
    }
}

struct BARTAlertCard: View {
    let alert: BARTAlert
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                if let title = self.alert.title {
                    Text(title).font(.headline)
                    Text(self.alert.text).font(.subheadline)
                } else {
                    Text(self.alert.text).font(.headline)
                }
                if let link = self.alert.link {
                    Link("Learn more", destination: link).font(.subheadline.bold()).foregroundColor(.accentColor).buttonStyle(.borderless)
                }
            }.padding().foregroundColor(Color("TextColor"))
            Spacer()
        }.background(Color("CardBG")).overlay(
            RoundedRectangle(cornerRadius: CGFloat(10.0)).stroke(Color("CardBorder"), lineWidth:3)
        ).cornerRadius(10.0)
    }
}
