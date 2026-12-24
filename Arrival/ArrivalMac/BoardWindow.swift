//
//  BoardWindow.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

struct BoardWindow: View {
    /// The most the cards and the bar above them take, so that a card's ends stay close enough to read as one line.
    static let contentWidth: CGFloat = 540
    
    @Binding var saved: BoardState
    @State private var board: BoardModel
    @Environment(TransitService.self) private var service
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var isActive
    
    init(saved: Binding<BoardState>) {
        self._saved = saved
        self._board = State(initialValue: BoardModel(saved.wrappedValue))
    }
    private var title: String {
        guard let from = self.board.from else {
            return "Arrival"
        }
        return self.board.to.map({ "\(from.shortName) to \($0.shortName)" }) ?? from.shortName
    }
    private var subtitle: String {
        let zone = TimeZone.current.secondsFromGMT() == TimeZone.bayArea.secondsFromGMT() ? nil : "Pacific Time"
        let status = self.service.note ?? (self.service.source == .live ? "Live" : nil)
        return [status, zone].compactMap({ $0 }).joined(separator: " · ")
    }
    
    var body: some View {
        @Bindable var board = self.board
        NavigationSplitView {
            Sidebar(board: self.board).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            VStack(spacing: 0) {
                DestinationBar(board: self.board)
                if (self.board.state.from != nil && self.board.state.to == nil) {
                    // Not in the toolbar, where it pushes everything else into the overflow menu
                    self.directions
                }
                ArrivalList(board: self.board)
            }.frame(minWidth: 400, minHeight: 300).inspector(isPresented: $board.showsInspector) {
                Group {
                    if let arrival = self.board.selected {
                        DetailView(arrival: arrival)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "tram", description: Text("Select a train to see its stops."))
                    }
                }.inspectorColumnWidth(min: 230, ideal: 280, max: 400)
            }.navigationTitle(self.title).navigationSubtitle(self.subtitle).toolbar(id: "board") {
                self.toolbar
            }
        }.focusedSceneValue(\.board, self.board).background(TabJoiner()).onChange(of: self.board.state) {_, state in
            self.saved = state
        }.onChange(of: self.saved) {_, state in
            // After a relaunch, what the window showed comes only once it is there
            self.board.restore(state)
        }.onChange(of: self.isActive, initial: true) {_, isActive in
            if (isActive) {
                self.service.front = self.board
                self.service.answerRequest(on: self.board)
            }
        }.onChange(of: self.service.request) {
            self.service.answerRequest(on: self.board)
        }.onDisappear {
            if (self.service.front === self.board) {
                self.service.front = nil
            }
        }.onOpenURL {link in
            // From a widget, such as arrival://station/ROCK?to=EMBR
            guard link.host() == "station" else {
                return
            }
            let to = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "to" })?.value
            self.board.show(from: link.lastPathComponent, to: to)
        }.handlesExternalEvents(preferring: ["arrival://"], allowing: ["*"]).siriStation(self.board.state.from).task {
            // Not when it's made, because SwiftUI makes more of them than it shows
            self.service.add(self.board)
            await self.board.load()
        }
    }
    
    private var directions: some View {
        Picker("Direction", selection: .init(get: { self.board.direction }, set: { self.board.setDirection($0) })) {
            Text("Northbound").tag(TrainDirection?.some(.north))
            Text("Southbound").tag(TrainDirection?.some(.south))
            Text("All").tag(TrainDirection?.none)
        }.pickerStyle(.segmented).labelsHidden().fixedSize().help("Show trains in one direction").padding(.top, 10).padding(.bottom, 4).frame(maxWidth: .infinity).background(Color("BoardBackground"))
    }
    @ToolbarContentBuilder private var toolbar: some CustomizableToolbarContent {
        ToolbarItem(id: "refresh") {
            Button {
                Task {
                    await self.service.refresh()
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }.disabled(self.service.isRefreshing).help("Get BART's latest predictions")
        }
        ToolbarItem(id: "alerts") {
            let count = self.service.alerts?.count ?? 0
            Button {
                self.openWindow(id: WindowID.alerts)
            } label: {
                Label("Service Alerts", systemImage: self.service.hasUnseenAlerts ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
            }.badge(count).help(count == 0 ? "No service alerts" : "\(count) service alert\(count == 1 ? "" : "s")")
        }
        ToolbarItem(id: "share") {
            if let selected = self.board.selected {
                ShareLink(item: TripExport(selected, realtime: self.service.realtime, name: self.service.name).text).help("Share the selected train's times")
            } else {
                Button {} label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }.disabled(true).help("Select a train to share its times")
            }
        }
        ToolbarItem(id: "inspector") {
            Button {
                self.board.showsInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }.help("Show the stops of the selected train")
        }
    }
}

/// Puts a window that was opened with New Tab in the window it came from.
struct TabJoiner: NSViewRepresentable {
    /// The window to join.
    @MainActor static weak var parent: NSWindow? = nil
    
    final class JoiningView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = self.window, let parent = TabJoiner.parent, parent !== window else {
                return
            }
            TabJoiner.parent = nil
            // Only once it is on screen
            DispatchQueue.main.async {
                parent.addTabbedWindow(window, ordered: .above)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
    func makeNSView(context: Context) -> JoiningView {
        return JoiningView()
    }
    func updateNSView(_ view: JoiningView, context: Context) {}
}
