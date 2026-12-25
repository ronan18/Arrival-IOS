//
//  ArrivalList.swift
//  ArrivalMac
//

import ArrivalCore
import SwiftUI

/// The trains or trips, as cards in a list that works like any other on the Mac.
struct ArrivalList: View {
    @Bindable var board: BoardModel
    @Environment(TransitService.self) private var service
    @Environment(Reminders.self) private var reminders
    @Environment(\.openWindow) private var openWindow
    @State private var failure: Reminders.Failure? = nil
    /// The column that has the keyboard.
    @FocusState private var focused: String?
    
    private func export(_ arrival: Arrival) -> TripExport {
        return TripExport(arrival, realtime: self.service.realtime, name: self.service.name)
    }
    private func open(_ id: String) {
        guard let arrival = self.board.shown.first(where: { $0.id == id }) else {
            return
        }
        self.service.details[id] = arrival
        self.openWindow(id: WindowID.detail, value: id)
    }
    var body: some View {
        let columns = self.board.columns
        HStack(alignment: .top, spacing: 8) {
            ForEach(columns) {column in
                VStack(alignment: .leading, spacing: 4) {
                    if let title = column.title {
                        Text(title).font(.title3.bold()).padding(.leading, 20).padding(.top, 14).accessibilityAddTraits(.isHeader)
                    }
                    self.list(column, in: columns).padding(.top, column.title == nil ? 8 : 0)
                }.frame(maxWidth: BoardWindow.contentWidth)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 8).background(Color("BoardBackground")).overlay {
            self.placeholder(isEmpty: columns.isEmpty)
        }.modifier(ReminderAlert(failure: self.$failure))
    }
    /// The window has one selection, so a list leaves it alone when it is in the other one.
    private func selection(in column: BoardModel.Column) -> Binding<String?> {
        return .init(get: {
            return column.arrivals.contains(where: { $0.id == self.board.selection }) ? self.board.selection : nil
        }, set: {id in
            if (id != nil || column.arrivals.contains(where: { $0.id == self.board.selection })) {
                self.board.selection = id
            }
        })
    }
    /// Goes to the card beside this one.
    private func move(from column: BoardModel.Column, by step: Int, in columns: [BoardModel.Column]) -> KeyPress.Result {
        guard let index = columns.firstIndex(where: { $0.id == column.id }), columns.indices.contains(index + step) else {
            return .ignored
        }
        let next = columns[index + step]
        let row = column.arrivals.firstIndex(where: { $0.id == self.board.selection }) ?? 0
        self.board.selection = next.arrivals[min(row, next.arrivals.count - 1)].id
        self.focused = next.id
        return .handled
    }
    private func list(_ column: BoardModel.Column, in columns: [BoardModel.Column]) -> some View {
        let nights = Arrival.nights(in: column.arrivals, departure: { $0.departure(with: self.service.realtime) })
        return List(selection: self.selection(in: column)) {
            ForEach(column.arrivals) {arrival in
                if let night = nights[arrival.id] {
                    NightDivider(length: night).listRowSeparator(.hidden).selectionDisabled()
                }
                self.card(arrival, isFirst: arrival.id == column.arrivals.first?.id).draggable(self.export(arrival)).tag(arrival.id).listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)).background(PlainSelection())
            }
        }.listStyle(.plain).scrollContentBackground(.hidden).focused(self.$focused, equals: column.id).onKeyPress(.leftArrow) {
            self.move(from: column, by: -1, in: columns)
        }.onKeyPress(.rightArrow) {
            self.move(from: column, by: 1, in: columns)
        }.contextMenu(forSelectionType: String.self) {ids in
            if let id = ids.first, let arrival = column.arrivals.first(where: { $0.id == id }) {
                self.menu(arrival)
            }
        } primaryAction: {ids in
            ids.first.map(self.open)
        }.copyable(self.board.selected.map({ [self.export($0)] }) ?? []).accessibilityLabel(column.title ?? "Trips")
    }
    @ViewBuilder private func card(_ arrival: Arrival, isFirst: Bool) -> some View {
        let isSelected = self.board.selection == arrival.id
        if case .train(let train) = arrival.type {
            TrainCard(arrival: arrival, train: train, isNext: isFirst, isSelected: isSelected)
        } else {
            TripCard(arrival: arrival, isSelected: isSelected)
        }
    }
    @ViewBuilder private func menu(_ arrival: Arrival) -> some View {
        let export = self.export(arrival)
        Button("Open in New Window") {
            self.open(arrival.id)
        }
        Divider()
        ReminderButton(arrival: arrival, reminders: self.reminders, failure: self.$failure)
        if (export.event != nil) {
            Button("Add to Calendar") {
                export.addToCalendar()
            }
        }
        Divider()
        Button("Copy") {
            export.copy()
        }
        ShareLink("Share…", item: export.text)
    }
    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        if (!isEmpty) {
            EmptyView()
        } else if (self.board.state.from == nil) {
            ContentUnavailableView {
                Label("Choose a Station", systemImage: "tram")
            } description: {
                Text("See its next trains in both directions.")
            } actions: {
                Button("Choose Station…") {
                    self.board.isChoosingFrom = true
                }.buttonStyle(.borderedProminent)
                if (self.service.access == .notAsked) {
                    Button("Use My Location") {
                        self.service.useLocation()
                    }
                }
            }
        } else if (self.board.arrivals == nil) {
            HStack(alignment: .top, spacing: 24) {
                ForEach(0..<(self.board.state.to == nil ? 2 : 1), id: \.self) {_ in
                    VStack(spacing: 8) {
                        ForEach(0..<5, id: \.self) {_ in
                            CardSkeleton()
                        }
                        Spacer()
                    }.frame(maxWidth: BoardWindow.contentWidth)
                }
            }.padding(.horizontal, 24).padding(.top, self.board.state.to == nil ? 46 : 12)
        } else if (self.service.hasScheduleEnded) {
            ContentUnavailableView {
                Label("Schedule Ended", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text(self.service.schedule == .failed ? "Couldn't reach BART. Check your connection and try again." : "Download BART's new schedule to see trains.")
            } actions: {
                Button("Download Schedule") {
                    Task {
                        await self.service.updateSchedule(force: true)
                    }
                }
            }
        } else if (self.board.state.to != nil) {
            ContentUnavailableView("No Trips Found", systemImage: "tram", description: Text("There are no trips for this time."))
        } else {
            ContentUnavailableView("No Upcoming Trains", systemImage: "tram")
        }
    }
}

/// Turns off the band a list draws behind the selected row, because the card has its own outline.
private struct PlainSelection: NSViewRepresentable {
    final class FindingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = self.superview
            while let current = view, !(current is NSTableView) {
                view = current.superview
            }
            (view as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
    func makeNSView(context: Context) -> FindingView {
        return FindingView()
    }
    func updateNSView(_ view: FindingView, context: Context) {}
}

struct ReminderButton: View {
    let arrival: Arrival
    let reminders: Reminders
    @Binding var failure: Reminders.Failure?
    var body: some View {
        if let reminder = self.reminders.reminder(for: self.arrival) {
            Button("Remove Reminder") {
                self.reminders.remove(reminder)
            }
        } else {
            Button("Remind Me to Leave") {
                Task {
                    do {
                        try await self.reminders.add(self.arrival)
                    } catch let error as Reminders.Failure {
                        self.failure = error
                    }
                }
            }
        }
    }
}
struct ReminderAlert: ViewModifier {
    @Binding var failure: Reminders.Failure?
    func body(content: Content) -> some View {
        content.alert(isPresented: .init(get: { self.failure != nil }, set: { if (!$0) { self.failure = nil } }), error: self.failure) {_ in
            Button("OK") {}
        } message: {failure in
            Text(failure.recoverySuggestion ?? "")
        }
    }
}
