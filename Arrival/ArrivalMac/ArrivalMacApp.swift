//
//  ArrivalMacApp.swift
//  ArrivalMac
//

import ArrivalCore
import SwiftUI

final class ArrivalMacDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Reminders.shared.start()
        TransitService.shared.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Reminders move along with the trains as long as Arrival runs
        return !MenuBarSettings.isOn && !Reminders.shared.isWaiting
    }
}

enum WindowID {
    static let board = "board"
    static let detail = "detail"
    static let alerts = "alerts"
    static let about = "about"
}

@main
struct ArrivalMacApp: App {
    @NSApplicationDelegateAdaptor(ArrivalMacDelegate.self) private var delegate
    @AppStorage(MenuBarSettings.key) private var showsMenuBar = true
    @State private var service = TransitService.shared
    @State private var favorites = Favorites()
    @State private var reminders = Reminders.shared
    
    var body: some Scene {
        WindowGroup(id: WindowID.board, for: BoardState.self) {state in
            BoardWindow(saved: state).environment(self.service).environment(self.favorites).environment(self.reminders)
        } defaultValue: {
            BoardState()
        }.defaultSize(width: 860, height: 640).commands {
            ArrivalCommands(service: self.service, favorites: self.favorites, reminders: self.reminders)
        }
        WindowGroup("Details", id: WindowID.detail, for: String.self) {id in
            DetailWindow(id: id.wrappedValue).environment(self.service).environment(self.favorites).environment(self.reminders)
        }.defaultSize(width: 360, height: 480).restorationBehavior(.disabled).commandsRemoved()
        Window("Service Alerts", id: WindowID.alerts) {
            AlertsView().environment(self.service)
        }.defaultSize(width: 440, height: 420).keyboardShortcut("0", modifiers: [.command]).defaultLaunchBehavior(.suppressed)
        Window("About Arrival", id: WindowID.about) {
            AboutView()
        }.windowResizability(.contentSize).windowStyle(.hiddenTitleBar).restorationBehavior(.disabled).defaultLaunchBehavior(.suppressed).commandsRemoved()
        Settings {
            SettingsView().environment(self.service).environment(self.favorites)
        }
        MenuBarExtra(isInserted: self.$showsMenuBar) {
            MenuBarMenu().environment(self.service).environment(self.favorites).environment(self.reminders)
        } label: {
            MenuBarLabel().environment(self.service).environment(self.favorites)
        }.menuBarExtraStyle(.menu)
    }
}

/// The blue of the iPhone app's header.
struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Version \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Arrival").font(.largeTitle.bold())
            Text(self.version).font(.callout).textSelection(.enabled)
            Text("Created by [Ronan Furuta](https://ronanfuruta.com/?r=arrivalInApp)").padding(.top, 8)
            HStack(spacing: 14) {
                Link("Privacy Policy", destination: URL(string: "https://arrival.city/privacypolicy")!)
                Link("Terms of Service", destination: URL(string: "https://arrival.city/termsofservice")!)
            }.font(.caption).fixedSize()
        }.tint(.white).foregroundStyle(.white).padding(.horizontal, 48).padding(.top, 20).padding(.bottom, 28).background {
            LinearGradient(colors: [Color("ArrivalBlue"), Color("ArrivalBlue"), Color("arrivalBlueBGDark")], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
        }
    }
}
