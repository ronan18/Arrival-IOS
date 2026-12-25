//
//  DestinationBar.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

/// Where from, where to and when, in the middle of the toolbar.
struct DestinationBar: View {
    @Bindable var board: BoardModel
    /// The most this takes, because a toolbar moves what doesn't fit into a menu.
    let width: CGFloat
    @Environment(TransitService.self) private var service
    
    /// Without arrows and with a shorter time, to leave more for the names.
    private var isCompact: Bool {
        return self.width < 480
    }
    /// The most a station's name takes.
    private var nameWidth: CGFloat {
        let time = (self.time(isShort: self.isCompact) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        return min(max((self.width - (self.isCompact ? 125 : 170) - time) / 2, 50), 210)
    }
    private func time(isShort: Bool) -> String {
        let time = self.board.time
        guard time.type != .now else {
            return isShort ? "Now" : "Leave now"
        }
        return [isShort ? nil : time.type == .arrive ? "Arrive" : "Leave", time.time.isTodayInBayArea ? nil : time.time.bayShortDay, time.time.formatted(.bay)].compactMap({ $0 }).joined(separator: " ")
    }
    var body: some View {
        HStack(spacing: 2) {
            self.part(self.board.from?.shortName ?? "Choose Station", label: "From", isSet: true, maxWidth: self.nameWidth, isOpen: self.$board.isChoosingFrom).help("Choose the station to leave from").popover(isPresented: self.$board.isChoosingFrom, arrowEdge: .bottom) {
                StationPicker(stations: StationOrder.origins(self.service.stationsByName, near: self.service.nearby.isEmpty ? nil : self.service.location)) {station in
                    self.board.isChoosingFrom = false
                    self.board.setFrom(station.stopId)
                }
            }
            Button {
                self.board.swap()
            } label: {
                Image(systemName: self.board.canSwap ? "arrow.left.arrow.right" : "arrow.right").font(.callout).frame(width: 22, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!self.board.canSwap).help("Swap the two stations").accessibilityLabel("Swap Stations")
            self.part(self.board.to?.shortName ?? "Where to?", label: "To", isSet: self.board.to != nil, maxWidth: self.nameWidth, isOpen: self.$board.isChoosingTo).disabled(self.board.from == nil).help("Choose where to go").popover(isPresented: self.$board.isChoosingTo, arrowEdge: .bottom) {
                DestinationPicker(board: self.board)
            }
            if (self.board.state.to != nil) {
                Button {
                    self.board.setTo(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 22, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Remove the destination").accessibilityLabel("Remove Destination")
            }
            Divider().frame(height: 18)
            self.part(self.time(isShort: self.isCompact), label: "Time", isSet: false, maxWidth: .infinity, isOpen: self.$board.isChoosingTime).disabled(self.board.state.to == nil).help(self.board.state.to == nil ? "Choose a destination first to plan for another time" : "\(self.time(isShort: false)). Choose when to leave or arrive").popover(isPresented: self.$board.isChoosingTime, arrowEdge: .bottom) {
                TimePicker(board: self.board)
            }
        }.padding(.horizontal, 6)
    }
    private func part(_ value: String, label: String, isSet: Bool, maxWidth: CGFloat, isOpen: Binding<Bool>) -> some View {
        Button {
            isOpen.wrappedValue = true
        } label: {
            HStack(spacing: 5) {
                CappedText(value: value, width: maxWidth).fontWeight(isSet ? .semibold : .regular)
                if (!self.isCompact) {
                    Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 7).frame(height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(label), \(value)")
    }
}
/// As wide as its text, up to a limit. A toolbar gives everything its ideal size, so a maximum width alone would always be taken up.
private struct CappedText: View {
    let value: String
    let width: CGFloat
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(self.value).fixedSize()
            Text(self.value).lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: self.width).fixedSize(horizontal: true, vertical: false)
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
            TextField("Search Stations", text: self.$search).textFieldStyle(.roundedBorder).controlSize(.extraLarge).focused(self.$isFocused).padding(14).onKeyPress(.downArrow) {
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
                        Text(station.shortName).font(.title3).lineLimit(1)
                        Spacer()
                        ForEach(ArrivalDataManager.shared.lines(stopId: station.stopId)) {route in
                            Circle().fill(Color(bartColor: route.routeColor)).frame(width: 11, height: 11).accessibilityHidden(true)
                        }
                    }.padding(.vertical, 6).tag(station.stopId)
                }.listStyle(.inset).onChange(of: self.highlighted) {_, id in
                    scroll.scrollTo(id)
                }
            }
        }.frame(width: 400, height: 520).onAppear {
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
