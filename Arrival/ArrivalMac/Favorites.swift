//
//  Favorites.swift
//  ArrivalMac
//

import Foundation
import Observation

/// A station, or a trip between two of them.
struct Favorite: Codable, Hashable, Identifiable {
    let from: String
    var to: String? = nil
    var id: String {
        return self.from + "-" + (self.to ?? "")
    }
}

/// What someone keeps at the top of the sidebar, in their order.
@MainActor
@Observable
final class Favorites {
    static let key = "favorites"
    private let defaults: UserDefaults
    private(set) var all: [Favorite]
    
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.all = defaults.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode([Favorite].self, from: $0) }) ?? []
    }
    func contains(_ favorite: Favorite) -> Bool {
        return self.all.contains(favorite)
    }
    func toggle(_ favorite: Favorite, undo: UndoManager?) {
        if (self.contains(favorite)) {
            self.change(to: self.all.filter({ $0 != favorite }), named: "Remove from Favorites", undo: undo)
        } else {
            self.change(to: self.all + [favorite], named: "Add to Favorites", undo: undo)
        }
    }
    func move(_ favorites: IndexSet, to index: Int, undo: UndoManager?) {
        var all = self.all
        let moved = favorites.map({ all[$0] })
        let before = favorites.filter({ $0 < index }).count
        for index in favorites.reversed() {
            all.remove(at: index)
        }
        all.insert(contentsOf: moved, at: index - before)
        self.change(to: all, named: "Move Favorite", undo: undo)
    }
    private func change(to all: [Favorite], named name: String, undo: UndoManager?) {
        let before = self.all
        self.all = all
        self.defaults.set(try? JSONEncoder().encode(all), forKey: Self.key)
        // Undoing registers the opposite, which is what redo does
        undo?.registerUndo(withTarget: self) {favorites in
            MainActor.assumeIsolated {
                favorites.change(to: before, named: name, undo: undo)
            }
        }
        undo?.setActionName(name)
    }
}
