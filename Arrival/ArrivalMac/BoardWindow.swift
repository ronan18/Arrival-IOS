//
//  BoardWindow.swift
//  ArrivalMac
//

import ArrivalCore
import ArrivalGTFS
import SwiftUI

struct BoardWindow: View {
    /// The most a column of cards takes, so that a card's ends stay close enough to read as one line.
    static let contentWidth: CGFloat = 540
    
    @Binding var saved: BoardState
    @State private var board: BoardModel
    @State private var width: CGFloat = 0
    /// Hidden at first, because the stations can be chosen at the top too.
    @AppStorage("showsSidebar") private var showsSidebar = false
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
    /// Where the times come from when they aren't live, and whose they are far from BART.
    private var status: String? {
        let zone = TimeZone.current.secondsFromGMT() == TimeZone.bayArea.secondsFromGMT() ? nil : "Pacific Time"
        let status = [self.service.note, zone].compactMap({ $0 })
        return status.isEmpty ? nil : status.joined(separator: " · ")
    }
    /// What is left in the toolbar between the buttons on both sides, which aren't above the trains when a side of the window is open.
    private var barWidth: CGFloat {
        return self.width - (self.showsSidebar ? 20 : 145) - (self.board.showsInspector ? 20 : 140)
    }
    
    var body: some View {
        @Bindable var board = self.board
        NavigationSplitView(columnVisibility: .init(get: { self.showsSidebar ? .all : .detailOnly }, set: { self.showsSidebar = $0 != .detailOnly })) {
            Sidebar(board: self.board).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if let status = self.status {
                    Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.top, 8).frame(maxWidth: .infinity)
                }
                ArrivalList(board: self.board)
            }.background(Color("BoardBackground")).contentShape(Rectangle()).onTapGesture {
                // Beside the cards. The lists handle clicks on them.
                self.board.selection = nil
            }.frame(minWidth: 620, minHeight: 300).onGeometryChange(for: CGFloat.self, of: { $0.size.width }) {width in
                self.width = width
            }.inspector(isPresented: $board.showsInspector) {
                Group {
                    if let arrival = self.board.selected {
                        DetailView(arrival: arrival)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "tram", description: Text("Select a train to see its stops."))
                    }
                }.inspectorColumnWidth(min: 230, ideal: 280, max: 400)
            }.navigationTitle(self.title).toolbar(id: "platforms") {
                self.toolbar
            }.toolbar(removing: .title)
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
        }.onChange(of: self.board.isSearching) {_, isSearching in
            // The search field is in the sidebar
            if (isSearching) {
                self.showsSidebar = true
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
    
    @ToolbarContentBuilder private var toolbar: some CustomizableToolbarContent {
        ToolbarItem(id: "trip", placement: .principal) {
            DestinationBar(board: self.board, width: self.barWidth)
        }.customizationBehavior(.disabled)
        ToolbarItem(id: "refresh") {
            Button {
                Task {
                    await self.service.refresh()
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }.disabled(self.service.isRefreshing).help("Get BART's latest predictions")
        }.defaultCustomization(.hidden)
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
