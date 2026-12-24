//
//  DestinationBar.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

/// Where from, when and where to, like in the iPhone app.
struct DestinationBar: View {
    @Bindable var board: BoardModel
    @Environment(TransitService.self) private var service
    
    private var timeCaption: String {
        let action = self.board.time.type == .arrive ? "Arrive" : "Leave"
        guard self.board.time.type != .now, !self.board.time.time.isTodayInBayArea else {
            return action
        }
        return "\(action) \(self.board.time.time.bayShortDay)"
    }
    var body: some View {
        HStack {
            self.part("From", value: self.board.from?.shortName ?? "Choose", alignment: .leading, isOpen: self.$board.isChoosingFrom).help("Choose the station to leave from").popover(isPresented: self.$board.isChoosingFrom, arrowEdge: .bottom) {
                StationPicker(stations: StationOrder.origins(self.service.stationsByName, near: self.service.nearby.isEmpty ? nil : self.service.location)) {station in
                    self.board.isChoosingFrom = false
                    self.board.setFrom(station.stopId)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            self.part(self.timeCaption, value: self.board.time.type == .now ? "Now" : self.board.time.time.formatted(.bay), alignment: .center, isOpen: self.$board.isChoosingTime).disabled(self.board.state.to == nil).help(self.board.state.to == nil ? "Choose a destination first to plan for another time" : "Choose when to leave or arrive").popover(isPresented: self.$board.isChoosingTime, arrowEdge: .bottom) {
                TimePicker(board: self.board)
            }
            HStack(spacing: 10) {
                if (self.board.state.to != nil) {
                    Button {
                        self.board.setTo(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color("LightText"))
                    }.buttonStyle(.plain).opacity(0.7).help("Remove the destination").accessibilityLabel("Remove Destination")
                }
                self.part("To", value: self.board.to?.shortName ?? "None", alignment: .trailing, isOpen: self.$board.isChoosingTo).disabled(self.board.from == nil).help("Choose where to go").popover(isPresented: self.$board.isChoosingTo, arrowEdge: .bottom) {
                    DestinationPicker(board: self.board)
                }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }.frame(maxWidth: BoardWindow.contentWidth).padding(.horizontal, 20).padding(.vertical, 9).frame(maxWidth: .infinity).background(Color("DestinationBar"), ignoresSafeAreaEdges: [])
    }
    private func part(_ caption: String, value: String, alignment: HorizontalAlignment, isOpen: Binding<Bool>) -> some View {
        Button {
            isOpen.wrappedValue = true
        } label: {
            VStack(alignment: alignment, spacing: 1) {
                Text(caption).font(.caption)
                Text(value).font(.headline).lineLimit(1)
            }.foregroundStyle(Color("LightText")).contentShape(Rectangle()) // Not on the whole bar, or its popovers get it too
        }.buttonStyle(.plain).accessibilityLabel("\(caption), \(value)")
    }
}

/// Likely destinations first.
private struct DestinationPicker: View {
    let board: BoardModel
    @State private var stations: [Stop] = []
    @Environment(TransitService.self) private var service
    var body: some View {
        StationPicker(stations: self.stations) {station in
            self.board.isChoosingTo = false
            self.board.setTo(station.stopId)
        }.task {
            let likely = await SuggestionService.shared.likelyDestinations(from: self.board.state.from ?? "")
            self.stations = StationOrder.destinations(self.service.stationsByName, from: self.board.from, likely: likely, near: self.service.nearby.isEmpty ? nil : self.service.location)
        }
    }
}

/// Finds a station by typing: the arrow keys and Return work without leaving the search field.
struct StationPicker: View {
    let stations: [Stop]
    let choose: (Stop) -> Void
    @State private var search = ""
    @State private var highlighted: String? = nil
    @FocusState private var isFocused: Bool
    
    private var results: [Stop] {
        return StationSearch.results(self.stations, for: self.search)
    }
    private func move(_ step: Int) -> KeyPress.Result {
        let results = self.results
        guard !results.isEmpty else {
            return .ignored
        }
        let current = results.firstIndex(where: { $0.stopId == self.highlighted }) ?? (step > 0 ? -1 : results.count)
        self.highlighted = results[min(max(current + step, 0), results.count - 1)].stopId
        return .handled
    }
    var body: some View {
        VStack(spacing: 0) {
            TextField("Search Stations", text: self.$search).textFieldStyle(.roundedBorder).focused(self.$isFocused).padding(10).onKeyPress(.downArrow) {
                self.move(1)
            }.onKeyPress(.upArrow) {
                self.move(-1)
            }.onSubmit {
                if let station = self.results.first(where: { $0.stopId == self.highlighted }) ?? self.results.first {
                    self.choose(station)
                }
            }
            ScrollViewReader {scroll in
                List(self.results, selection: .init(get: { self.highlighted }, set: {id in
                    // Only from a click, because the search field keeps the keyboard
                    if let station = self.results.first(where: { $0.stopId == id }) {
                        self.choose(station)
                    }
                })) {station in
                    HStack {
                        Text(station.shortName)
                        Spacer()
                        ForEach(ArrivalDataManager.shared.lines(stopId: station.stopId)) {route in
                            Circle().fill(Color(bartColor: route.routeColor)).frame(width: 8, height: 8).accessibilityHidden(true)
                        }
                    }.tag(station.stopId)
                }.listStyle(.inset).onChange(of: self.highlighted) {_, id in
                    scroll.scrollTo(id)
                }
            }
        }.frame(width: 280, height: 340).onAppear {
            self.isFocused = true
        }.onChange(of: self.search) {
            self.highlighted = self.results.first?.stopId
        }
    }
}

struct TimePicker: View {
    let board: BoardModel
    @State private var type: TripType
    @State private var time: Date
    @Environment(TransitService.self) private var service
    
    init(board: BoardModel) {
        self.board = board
        self._type = State(initialValue: board.time.type == .arrive ? .arrive : .leave)
        self._time = State(initialValue: board.time.type == .now ? .now : max(board.time.time, .now))
    }
    /// From now until the end of the last schedule on this Mac.
    private var range: ClosedRange<Date> {
        let now = Date.now
        let status = self.service.summary?.status
        let end = (status?.next ?? status?.current)?.lastDay.addingTimeInterval(12 * 60 * 60 - 60) ?? now + 7 * 24 * 60 * 60
        return now...max(now, end)
    }
    private func choose(_ time: TripTime) {
        self.board.isChoosingTime = false
        self.board.setTime(time)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Leave or arrive", selection: self.$type) {
                Text("Leave At").tag(TripType.leave)
                Text("Arrive By").tag(TripType.arrive)
            }.pickerStyle(.segmented).labelsHidden()
            DatePicker("Time", selection: self.$time, in: self.range, displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.stepperField).labelsHidden()
            DatePicker("Day", selection: self.$time, in: self.range, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            if (TimeZone.current.secondsFromGMT() != TimeZone.bayArea.secondsFromGMT()) {
                Text("Times are in Pacific Time.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Leave Now") {
                    self.choose(TripTime(type: .now))
                }
                Spacer()
                Button("Set Time") {
                    self.choose(TripTime(type: self.type, time: self.time))
                }.keyboardShortcut(.defaultAction)
            }
        }.environment(\.timeZone, .bayArea).padding(14).fixedSize()
    }
}
