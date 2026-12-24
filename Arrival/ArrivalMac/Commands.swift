//
//  Commands.swift
//  ArrivalMac
//

import ArrivalCore
import SwiftUI

extension FocusedValues {
    /// The board of the window in front.
    @Entry var board: BoardModel? = nil
}

struct ArrivalCommands: Commands {
    let service: TransitService
    let favorites: Favorites
    let reminders: Reminders
    @FocusedValue(\.board) private var board
    @AppStorage(TimeSettings.key) private var showsClock = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    
    private var export: TripExport? {
        return self.board?.selected.map({ TripExport($0, realtime: self.service.realtime, name: self.service.name) })
    }
    private func printBoard() {
        guard let board = self.board, let from = board.from else {
            return
        }
        let lines = board.shown.prefix(20).map({ TripExport($0, realtime: self.service.realtime, name: self.service.name).text })
        PrintedBoard(title: board.to.map({ "\(from.shortName) to \($0.shortName)" }) ?? from.shortName, lines: Array(lines), note: "As of \(Date.now.bayDayAndTime), Pacific Time. " + (self.service.note ?? "Live times")).run()
    }
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Arrival") {
                self.openWindow(id: WindowID.about)
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                self.openWindow(id: WindowID.board, value: BoardState(from: self.board?.state.from))
            }.keyboardShortcut("n")
            Button("New Tab") {
                TabJoiner.parent = NSApplication.shared.keyWindow
                self.openWindow(id: WindowID.board, value: BoardState(from: self.board?.state.from))
            }.keyboardShortcut("t").disabled(self.board == nil)
            Button("Open Station…") {
                self.board?.isChoosingFrom = true
            }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(self.board == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("Add to Calendar") {
                self.export?.addToCalendar()
            }.disabled(self.export?.event == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…", action: self.printBoard).keyboardShortcut("p").disabled(self.board?.shown.isEmpty ?? true)
        }
        CommandGroup(after: .textEditing) {
            Button("Find Station") {
                self.board?.isSearching = true
            }.keyboardShortcut("f").disabled(self.board == nil)
        }
        SidebarCommands()
        ToolbarCommands()
        CommandGroup(before: .toolbar) {
            Button("Refresh") {
                Task {
                    await self.service.refresh()
                }
            }.keyboardShortcut("r").disabled(self.service.isRefreshing)
            Picker("Direction", selection: .init(get: { self.board?.direction }, set: { self.board?.setDirection($0) })) {
                Text("Northbound").tag(TrainDirection?.some(.north))
                Text("Southbound").tag(TrainDirection?.some(.south))
                Text("All").tag(TrainDirection?.none)
            }.disabled(self.board == nil || self.board?.state.to != nil)
            Toggle("Show Clock Times", isOn: self.$showsClock).keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button(self.board?.showsInspector == true ? "Hide Inspector" : "Show Inspector") {
                self.board?.showsInspector.toggle()
            }.keyboardShortcut("i", modifiers: [.command, .option]).disabled(self.board == nil)
        }
        CommandMenu("Trip") {
            Button("Choose Destination…") {
                self.board?.isChoosingTo = true
            }.keyboardShortcut("d").disabled(self.board?.from == nil)
            Button("Remove Destination") {
                self.board?.setTo(nil)
            }.disabled(self.board?.state.to == nil)
            Button("Swap Stations") {
                self.board?.swap()
            }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(self.board?.canSwap != true)
            Divider()
            Button("Leave Now") {
                self.board?.setTime(TripTime(type: .now))
            }.disabled(self.board?.state.to == nil || self.board?.time.type == .now)
            Button("Set Time…") {
                self.board?.isChoosingTime = true
            }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(self.board?.state.to == nil)
            Divider()
            if (self.service.access == .notAsked) {
                Button("Use My Location…") {
                    self.service.useLocation()
                }
            }
            RemindCommand(arrival: self.board?.selected, reminders: self.reminders)
            Button(self.board?.favorite.map(self.favorites.contains) == true ? "Remove from Favorites" : "Add to Favorites") {
                if let favorite = self.board?.favorite {
                    self.favorites.toggle(favorite, undo: NSApplication.shared.keyWindow?.undoManager)
                }
            }.keyboardShortcut("b").disabled(self.board?.favorite == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Arrival Website") {
                self.openURL(URL(string: "https://arrival.city")!)
            }
        }
    }
}

/// The menu bar has no window to put an alert on, so this one stands by itself.
private struct RemindCommand: View {
    let arrival: Arrival?
    let reminders: Reminders
    var body: some View {
        if let reminder = self.arrival.flatMap(self.reminders.reminder(for:)) {
            Button("Remove Reminder") {
                self.reminders.remove(reminder)
            }.keyboardShortcut("l")
        } else {
            Button("Remind Me to Leave") {
                guard let arrival = self.arrival else {
                    return
                }
                Task {
                    do {
                        try await self.reminders.add(arrival)
                    } catch {
                        NSAlert(error: error).runModal()
                    }
                }
            }.keyboardShortcut("l").disabled(self.arrival == nil)
        }
    }
}
