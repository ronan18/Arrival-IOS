//
//  Sidebar.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

struct Sidebar: View {
    @Bindable var board: BoardModel
    @FocusState private var isSearching: Bool
    @Environment(TransitService.self) private var service
    @Environment(Favorites.self) private var favorites
    @Environment(\.undoManager) private var undo
    @Environment(\.openWindow) private var openWindow
    
    /// The same station can be in more than one section.
    enum Item: Hashable {
        case favorite(Favorite)
        case nearby(String)
        case station(String)
        
        var favorite: Favorite {
            switch self {
            case .favorite(let favorite):
                return favorite
            case .nearby(let id), .station(let id):
                return Favorite(from: id)
            }
        }
    }
    /// The row that was chosen, as long as that is still what the window shows.
    @State private var chosen: Item? = nil
    private var selection: Binding<Item?> {
        return .init(get: {
            guard let shown = self.board.favorite else {
                return nil
            }
            if let chosen = self.chosen, chosen.favorite == shown {
                return chosen
            }
            if (self.favorites.contains(shown)) {
                return .favorite(shown)
            }
            return shown.to == nil ? .station(shown.from) : nil
        }, set: {item in
            guard let item = item else {
                return
            }
            self.chosen = item
            self.board.show(from: item.favorite.from, to: item.favorite.to)
        })
    }
    private var stations: [Stop] {
        return StationSearch.results(self.service.stationsByName, for: self.board.search)
    }
    
    var body: some View {
        List(selection: self.selection) {
            if (self.board.search.isEmpty) {
                if (!self.favorites.all.isEmpty) {
                    Section("Favorites") {
                        ForEach(self.favorites.all) {favorite in
                            self.row(.favorite(favorite), title: self.title(favorite), icon: favorite.to == nil ? "star" : "arrow.right")
                        }.onMove {favorites, index in
                            self.favorites.move(favorites, to: index, undo: self.undo)
                        }
                    }
                }
                if (!self.service.nearby.isEmpty) {
                    Section("Nearby") {
                        ForEach(self.service.nearby) {station in
                            self.row(.nearby(station.stopId), title: station.shortName, icon: "location")
                        }
                    }
                }
            }
            Section(self.board.search.isEmpty ? "All Stations" : "Stations") {
                ForEach(self.stations) {station in
                    self.row(.station(station.stopId), title: station.shortName)
                }
            }
        }.searchable(text: self.$board.search, placement: .sidebar, prompt: "Search Stations").searchFocused(self.$isSearching).onSubmit(of: .search) {
            if let first = self.stations.first {
                self.board.show(from: first.stopId)
                self.board.search = ""
            }
        }.onChange(of: self.board.isSearching) {_, isSearching in
            if (isSearching) {
                self.isSearching = true
                self.board.isSearching = false
            }
        }.overlay {
            if (!self.board.search.isEmpty && self.stations.isEmpty) {
                ContentUnavailableView.search(text: self.board.search)
            }
        }
    }
    private func title(_ favorite: Favorite) -> String {
        return self.service.name(favorite.from) + (favorite.to.map({ " to \(self.service.name($0))" }) ?? "")
    }
    /// - Parameter icon: only where it says something. The same one for every station would just be clutter.
    private func row(_ item: Item, title: String, icon: String? = nil) -> some View {
        Group {
            if let icon = icon {
                Label(title, systemImage: icon)
            } else {
                Text(title)
            }
        }.lineLimit(1).padding(.vertical, 2).help(title).tag(item).contextMenu {
            Button("Open in New Window") {
                self.openWindow(id: WindowID.board, value: BoardState(from: item.favorite.from, to: item.favorite.to))
            }
            if let from = self.board.state.from, item.favorite.to == nil, item.favorite.from != from {
                Button("Plan Trip from \(self.service.name(from))") {
                    self.board.setTo(item.favorite.from)
                }
            }
            Divider()
            Button(self.favorites.contains(item.favorite) ? "Remove from Favorites" : "Add to Favorites") {
                self.favorites.toggle(item.favorite, undo: self.undo)
            }
        }
    }
}
