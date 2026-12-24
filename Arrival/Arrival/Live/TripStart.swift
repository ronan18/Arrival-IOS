//
//  TripStart.swift
//  Arrival
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import SwiftUI
import UIKit

/// What floats at the bottom of a trip's details: when it leaves and arrives, an idea of how it goes, and the button that starts it. The trip's own
/// screen grows out of this.
struct TripStartCard: View {
    let trip: TripPlan
    /// Whether it is close enough to start.
    let canStart: Bool
    var start: () -> Void = {}
    
    var body: some View {
        VStack(spacing: 12) {
            // Long names take up a second line instead of being cut off
            HStack(spacing: 10) {
                // The names go first, and the line gets what is left
                Text(self.name(self.trip.connections.first?.startStation)).layoutPriority(1)
                TripDirectionLine().frame(minWidth: 40, maxWidth: .infinity)
                Text(self.name(self.trip.connections.last?.endStation)).multilineTextAlignment(.trailing).layoutPriority(1)
            }.font(.subheadline.bold()).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .ignore).accessibilityLabel("\(self.name(self.trip.connections.first?.startStation)) to \(self.name(self.trip.connections.last?.endStation))")
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Departs").font(.caption)
                    if let first = self.trip.connections.first {
                        TimeDisplayText(first.expectedStartTime, mode: .etd).late(first.startDelay)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                VStack(spacing: 1) {
                    Text("Travel").font(.caption)
                    HStack(alignment: .lastTextBaseline, spacing: 0) {
                        Text("\(Int(self.trip.time / 60))").font(.headline)
                        Text("min").font(.caption)
                    }
                }.fixedSize().accessibilityElement(children: .combine)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Arrives").font(.caption)
                    if let last = self.trip.connections.last {
                        TimeDisplayText(last.expectedEndTime, mode: .etd).late(last.endDelay)
                    }
                }.frame(maxWidth: .infinity, alignment: .trailing).accessibilityElement(children: .combine)
            }
            // The wait for the first train shrinks while someone is still deciding
            TimelineView(.periodic(from: .now, by: 5)) {context in
                TripProgressBar(parts: self.parts(at: context.date))
            }.accessibilityHidden(true) // The steps say all of this
            if (self.canStart) {
                Button("start trip", action: self.start).buttonStyle(TripStartButtonStyle())
            }
        }.foregroundColor(Color("TextColor")).padding(16).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    private func name(_ station: String?) -> String {
        return station.flatMap({ ArrivalDataManager.shared.stations.byStopID($0)?.shortName }) ?? ""
    }
    /// Each train, and the waits before them.
    private func parts(at now: Date) -> [TripProgressBar.Part] {
        // One train can be made up of several connections
        var rides: [(trip: String, part: TripProgressBar.Part)] = []
        for connection in self.trip.connections {
            let ends = connection.expectedEndTime.timeIntervalSince1970
            if let last = rides.last, last.trip == connection.tripId {
                rides[rides.count - 1].part = .init(color: last.part.color, starts: last.part.starts, ends: ends)
            } else {
                rides.append((connection.tripId, .init(color: Color(bartColor: ArrivalDataManager.shared.routeColor(id: connection.routeId)), starts: connection.expectedStartTime.timeIntervalSince1970, ends: ends)))
            }
        }
        // Until a trip tomorrow, the wait would be all there is to see
        return TripProgressBar.Part.filling(rides.map(\.part), since: self.canStart ? now.timeIntervalSince1970 : nil)
    }
}

/// A dashed line from one station to the other, with a caret in the middle that points the way.
private struct TripDirectionLine: View {
    var body: some View {
        HStack(spacing: 5) {
            // Both halves start at the caret, so that the gaps next to it are the same
            self.dashes.scaleEffect(x: -1)
            Image(systemName: "chevron.right").font(.caption.bold())
            self.dashes
        }.foregroundColor(Color("TextColor").opacity(0.4))
    }
    private var dashes: some View {
        TripDashedLine().stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5])).frame(height: 2)
    }
}

/// Half of that line, to be drawn with dashes.
private struct TripDashedLine: SwiftUI.Shape {
    func path(in rect: CGRect) -> Path {
        return Path {path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// The big button that starts a trip.
private struct TripStartButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3.bold()).foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 50).background(Color("ArrivalBlue"), in: Capsule()).contentShape(Capsule()).opacity(configuration.isPressed || !self.isEnabled ? 0.6 : 1)
    }
}

/// Knows where a view is on screen, also when that is in a sheet.
@MainActor
final class TripStartAnchor {
    fileprivate weak var view: UIView? = nil
    
    /// Goes behind the view to know about.
    struct Marker: UIViewRepresentable {
        let anchor: TripStartAnchor
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            self.anchor.view = view
            return view
        }
        func updateUIView(_ view: UIView, context: Context) {
            self.anchor.view = view
        }
    }
}

/// Grows a trip that just started out of the card it was started from.
///
/// That card is in a sheet, and the trip belongs under it. So this happens in a window over both. Once the trip fills the
/// screen, the sheet closes and the trip takes its real place, without anyone seeing it.
@MainActor
final class TripUnfolding: ObservableObject {
    static let shared = TripUnfolding()
    /// Whether the trip is on screen in the window, instead of where it belongs.
    @Published private(set) var isRunning = false
    private var window: UIWindow? = nil
    private init() {}
    
    /// - Parameter show: makes the trip the active one.
    /// - Returns: false if it can't be done, and nothing happened.
    func run(_ trip: TripPlan, from anchor: TripStartAnchor, show: () -> Void) -> Bool {
        guard !self.isRunning, !UIAccessibility.isReduceMotionEnabled, let view = anchor.view, let scene = view.window?.windowScene else {
            return false
        }
        let frame = view.convert(view.bounds, to: nil)
        self.isRunning = true
        show()
        let host = UIHostingController(rootView: TripUnfoldingView(origin: .init(trip: trip, frame: frame)).environmentObject(AppState.shared))
        host.view.backgroundColor = .clear
        let window = BlockingWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        Task {
            try? await Task.sleep(nanoseconds: UInt64((TripUnfoldingView.duration + 0.25) * 1_000_000_000))
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.isRunning = false
                AppState.shared.arrivalToDisplay = nil
            }
            // Covers up the sheet until it is gone
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if (view.window == nil) {
                    break
                }
            }
            self.window?.isHidden = true
            self.window = nil
        }
        return true
    }
    /// Keeps touches from getting to what is behind it.
    private final class BlockingWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            return self
        }
    }
}

private struct TripUnfoldingView: View {
    static let duration = 0.55
    let origin: TripSurface.Origin
    @ObservedObject private var trip = ActiveTrip.shared
    @State private var collapsed: CGFloat = 1
    var body: some View {
        ZStack {
            if let plan = self.trip.plan, let status = self.trip.status {
                TripSurface(plan: plan, status: status, collapsed: self.collapsed, origin: self.origin)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).task {
            // Has to be on screen as the card first
            try? await Task.sleep(nanoseconds: 50_000_000)
            withAnimation(.spring(response: Self.duration, dampingFraction: 0.9)) {
                self.collapsed = 0
            }
        }
    }
}
