//
//  MenuBar.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalLive
import SwiftUI

enum MenuBarSettings {
    static let key = "showsMenuBar"
    static let minutesKey = "menuBarMinutes"
    static let favoriteKey = "menuBarFavorite"
    static var isOn: Bool {
        return UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }
}

/// What the menu bar extra is about: its own board, that goes on without a window.
@MainActor
@Observable
final class MenuBarModel {
    static let shared = MenuBarModel()
    let board = BoardModel(BoardState())
    private init() {
        TransitService.shared.add(self.board)
    }
    
    /// Shows the chosen favorite, or else the trip someone is likely to take, or else the station they looked at last.
    func update(favorites: [Favorite]) async {
        let chosen = UserDefaults.standard.string(forKey: MenuBarSettings.favoriteKey) ?? ""
        if let favorite = favorites.first(where: { $0.id == chosen }) {
            self.board.show(from: favorite.from, to: favorite.to, isRemembered: false)
            return
        }
        let soon = await SuggestionService.shared.forecast(days: 1).first(where: { ($0.starts...max($0.starts, $0.ends)).contains(.now) })
        if let trip = soon {
            self.board.show(from: trip.from, to: trip.to, isRemembered: false)
        } else {
            self.board.show(from: TransitService.lastStation ?? favorites.first?.from, isRemembered: false)
        }
    }
}

struct MenuBarLabel: View {
    @AppStorage(MenuBarSettings.minutesKey) private var showsMinutes = false
    @AppStorage(MenuBarSettings.favoriteKey) private var favorite = ""
    @Environment(TransitService.self) private var service
    @Environment(Favorites.self) private var favorites
    @State private var model = MenuBarModel.shared
    
    /// Changes when something else could be worth showing. The likely trip depends on the time, so also every 15 minutes.
    private var occasion: [String] {
        return [self.favorite, self.service.stations.isEmpty ? "" : "loaded", "\(Int(self.service.now.timeIntervalSince1970 / 900))"] + self.favorites.all.map(\.id)
    }
    var body: some View {
        let next = self.model.board.shown.first
        HStack {
            Image(systemName: "tram.fill").accessibilityLabel("Arrival")
            if (self.showsMinutes), let next = next {
                Text(TimeLabel.text(next.departure(with: self.service.realtime), now: self.service.now, showsClock: false))
            }
        }.task(id: self.occasion) {
            await self.model.update(favorites: self.favorites.all)
        }
    }
}

struct MenuBarMenu: View {
    @Environment(TransitService.self) private var service
    @Environment(Favorites.self) private var favorites
    @Environment(\.openWindow) private var openWindow
    @State private var model = MenuBarModel.shared
    
    private var title: String {
        let state = self.model.board.state
        return self.service.name(state.from) + (state.to.map({ " to \(self.service.name($0))" }) ?? "")
    }
    private func open(_ favorite: Favorite?) {
        NSApplication.shared.activate()
        self.openWindow(id: WindowID.board, value: BoardState(from: favorite?.from, to: favorite?.to))
    }
    private func text(_ arrival: Arrival) -> String {
        let realtime = self.service.realtime
        let time = TimeLabel.text(arrival.departure(with: realtime), now: self.service.now, showsClock: false)
        let late = Lateness.minutes(arrival.departureDelay(with: realtime)).map({ " (+\($0))" }) ?? ""
        switch arrival.type {
        case .train(let train):
            return "\(time)\(late)  \(train.direction)"
        case .tripPlan:
            return "\(time)\(late)  arrives \(arrival.arrival(with: realtime)?.formatted(.bay) ?? "")"
        }
    }
    var body: some View {
        let trains = self.model.board.shown.prefix(5)
        Section(self.title) {
            if (trains.isEmpty) {
                Text(self.model.board.state.from == nil ? "Open Arrival to choose a station" : "No upcoming trains")
            }
            ForEach(trains) {arrival in
                Button(self.text(arrival)) {
                    self.open(self.model.board.favorite)
                }
            }
            if let note = self.service.note {
                Text(note)
            }
        }
        if let alerts = self.service.alerts, !alerts.isEmpty {
            Divider()
            Button("\(alerts.count) Service Alert\(alerts.count == 1 ? "" : "s")…", systemImage: "exclamationmark.triangle") {
                NSApplication.shared.activate()
                self.openWindow(id: WindowID.alerts)
            }
        }
        if (!self.favorites.all.isEmpty) {
            Divider()
            Menu("Favorites") {
                ForEach(self.favorites.all) {favorite in
                    Button(self.service.name(favorite.from) + (favorite.to.map({ " to \(self.service.name($0))" }) ?? "")) {
                        self.open(favorite)
                    }
                }
            }
        }
        Divider()
        Button("Open Arrival") {
            NSApplication.shared.activate()
            // One that is already open comes back
            if let window = NSApplication.shared.windows.first(where: { $0.identifier?.rawValue.hasPrefix(WindowID.board) == true }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                self.open(nil)
            }
        }
        SettingsLink {
            Text("Settings…")
        }
        Divider()
        Button("Quit Arrival") {
            NSApplication.shared.terminate(nil)
        }.keyboardShortcut("q")
    }
}
