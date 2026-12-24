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
        let shown = self.board.shown
        let nights = Arrival.nights(in: shown, departure: { $0.departure(with: self.service.realtime) })
        List(selection: self.$board.selection) {
            ForEach(shown) {arrival in
                if let night = nights[arrival.id] {
                    NightDivider(length: night).listRowSeparator(.hidden).selectionDisabled()
                }
                TripCard(arrival: arrival, isSelected: self.board.selection == arrival.id).frame(maxWidth: BoardWindow.contentWidth).frame(maxWidth: .infinity).draggable(self.export(arrival)).tag(arrival.id).listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)).background(PlainSelection())
            }
        }.listStyle(.plain).scrollContentBackground(.hidden).background(Color("BoardBackground")).contextMenu(forSelectionType: String.self) {ids in
            if let id = ids.first, let arrival = shown.first(where: { $0.id == id }) {
                self.menu(arrival)
            }
        } primaryAction: {ids in
            ids.first.map(self.open)
        }.copyable(self.board.selected.map({ [self.export($0)] }) ?? []).overlay {
            self.placeholder(isEmpty: shown.isEmpty)
        }.modifier(ReminderAlert(failure: self.$failure))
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
                Text("Select one in the sidebar to see its next trains.")
            } actions: {
                if (self.service.access == .notAsked) {
                    Button("Use My Location") {
                        self.service.useLocation()
                    }
                }
            }
        } else if (self.board.arrivals == nil) {
            VStack(spacing: 8) {
                ForEach(0..<5, id: \.self) {_ in
                    CardSkeleton()
                }
                Spacer()
            }.frame(maxWidth: BoardWindow.contentWidth).padding(12)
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
        } else if (self.board.direction != nil && self.board.arrivals?.isEmpty == false) {
            ContentUnavailableView("No Trains in This Direction", systemImage: "tram")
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
