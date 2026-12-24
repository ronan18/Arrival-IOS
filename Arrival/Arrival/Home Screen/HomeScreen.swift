//
//  HomeScreen.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS
struct HomeScreen: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.scenePhase) var scenePhase
    @ObservedObject var trip = ActiveTrip.shared
    /// There are no trains to choose from until the schedule is there
    private var showsDirections: Bool {
        self.appState.toStation == nil && !(self.appState.scheduleUpdateStyle == .large && ScheduleUpdateBanner.isShown(self.appState.scheduleUpdate))
    }
    private var directionChooser: some View {
        DirectionChooser(direction: .init(get: {self.appState.directionFilter}, set: {self.appState.chooseDirection($0)})).disabled(self.appState.arrivals.isEmpty)
    }
    /// Whether the trains scroll right up to the destination bar, because no note sits between them.
    private var trainsReachBar: Bool {
        guard !self.appState.needsFromStation else {
            return false
        }
        switch self.appState.realtimeSource {
        case nil, .live:
            return true
        case .offline, .unavailable:
            return false
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            ArrivalHeader().environmentObject(appState)
            DestinationBar().environmentObject(appState)
            if (self.appState.scheduleUpdateStyle == .large) {
                ScheduleUpdateBanner(update: self.appState.scheduleUpdate, style: .large)
            }
            VStack {
            LiveDataStatus(source: self.appState.realtimeSource)
            if (self.appState.needsFromStation) {
                AuthorizeLocationView().environmentObject(appState)
            } else {
            ScrollView {
                if (self.appState.isLoadingArrivals && !self.appState.needsNewSchedule) {
                    ArrivalSkeletons(isTrip: self.appState.toStation != nil)
                }
                if (self.appState.visibleArrivals.isEmpty && !self.appState.arrivals.isEmpty) {
                    Text("No trains in this direction").font(.headline).frame(maxWidth: .infinity).padding(.vertical)
                }
                VStack {
                    let nights = Arrival.nights(in: self.appState.visibleArrivals, departure: self.appState.departure(of:))
                    ForEach(self.appState.visibleArrivals, id: \.id) {arrival in
                        // One view, so that scrolling comes to rest with the line on top as well
                        VStack {
                            if let night = nights[arrival.id] {
                                NightDivider(length: night)
                            }
                            Button(action: {
                                self.appState.arrivalToDisplay = arrival
                            }) {
                                ArrivalCard(arrival: arrival).padding(.vertical, 2).environmentObject(appState).siriTrain(arrival.train?.stopTime.id, on: arrival.train?.stopTime.serviceDay)
                            }
                        }
                    }
                }.modifier(SnapTargets())
                if (self.appState.needsNewSchedule) {
                    ScheduleEndedView().environmentObject(appState)
                } else if (self.appState.arrivals.isEmpty && !self.appState.isLoadingArrivals && !self.appState.cycling && !self.appState.scheduleUpdate.isWorking) {
                    if (self.appState.fromStation != nil) {
                        Text(self.appState.toStation == nil ? "No upcoming trains" : "No trips found for this time").font(.headline).padding(.vertical)
                    }
                }
                if (self.trip.isMinimized) {
                    // So the last train can be scrolled out from under the trip
                    Color.clear.frame(height: 90)
                }
            }.modifier(SnapsToCards()).safeAreaInset(edge: .top, spacing: 0) {
                // The trains scroll through the gap above the first one, and under the direction chooser
                VStack(spacing: 0) {
                    Color.clear.frame(height: self.trainsReachBar ? (self.showsDirections ? 10 : 16) : 0).allowsHitTesting(false)
                    if (self.showsDirections) {
                        self.directionChooser.padding(.bottom, 8)
                    }
                }
            }.refreshable {
                await self.appState.cycle()
            }
            }
            }.padding([.horizontal, .bottom]).padding(.top, self.trainsReachBar ? 0 : 16).sheet(item: self.$appState.arrivalToDisplay, content: {arrival in
                ArrivalFullView(arrival: arrival).environmentObject(appState)
            })
            
            Spacer()
        }.edgesIgnoringSafeArea(.bottom).overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if (self.appState.scheduleUpdateStyle == .floating) {
                    ScheduleUpdateBanner(update: self.appState.scheduleUpdate, style: .floating).allowsHitTesting(false)
                }
                if let plan = self.trip.plan, let status = self.trip.status, self.trip.isMinimized {
                    // `TripSurface` shows it. This keeps its space free
                    ActiveTripCard(plan: plan, status: status).padding(.horizontal).hidden()
                }
            }.padding(.bottom, TripSurface.bottom)
        }.onChange(of: self.scenePhase) {phase in
            if (phase == .active) {
                self.appState.refreshLocation()
            }
        }
        
    }
}

/// Between the last trains of the night and the first ones of the morning.
struct NightDivider: View {
    /// How long there are no trains.
    let length: TimeInterval
    private var text: String {
        let minutes = Int((self.length / 60).rounded())
        return [(minutes / 60, "hr"), (minutes % 60, "min")].filter({ $0.0 > 0 }).map({ "\($0.0) \($0.1)" }).joined(separator: " ")
    }
    private var line: some View {
        DashedLine().stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 6])).frame(height: 1.5)
    }
    var body: some View {
        HStack(spacing: 10) {
            self.line
            Label(self.text, systemImage: "moon.stars.fill").font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
            self.line
        }.foregroundColor(.secondary).accessibilityElement(children: .ignore).accessibilityLabel("No trains for \(self.text)")
    }
}
private struct DashedLine: SwiftUI.Shape {
    func path(in rect: CGRect) -> Path {
        Path {path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// Marks the cards inside as places for `SnapsToCards` to stop.
private struct SnapTargets: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetLayout()
        } else {
            content
        }
    }
}

/// Scrolling slows down as usual, but comes to rest with a whole card at the top. Before iOS 17 it stops anywhere.
private struct SnapsToCards: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            // Without a limit, a fast swipe can still go past many cards
            content.scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        } else {
            content
        }
    }
}

/// A segmented picker made of a single piece of glass. The system's draws its own track, which looks like a second background.
struct DirectionChooser: View {
    /// nil shows trains in both directions
    @Binding var direction: TrainDirection?
    @Environment(\.isEnabled) var isEnabled
    @Namespace private var highlight
    @State private var width: CGFloat = 0
    /// The option under a finger that is down. It's only chosen once the finger lifts.
    @GestureState private var sliding: Int? = nil
    private let options: [(title: String, direction: TrainDirection?)] = [("Northbound", .north), ("Southbound", .south), ("All", nil)]
    
    private var highlighted: Int? {
        return self.sliding ?? self.options.firstIndex(where: {$0.direction == self.direction})
    }
    private func option(at x: CGFloat) -> Int? {
        guard self.width > 0 else {
            return nil
        }
        return min(max(Int(x / self.width * CGFloat(self.options.count)), 0), self.options.count - 1)
    }
    private var slide: some Gesture {
        // Starts as soon as a finger is down, so this handles taps too. The buttons are for VoiceOver and keyboards
        DragGesture(minimumDistance: 0).updating(self.$sliding, body: {value, sliding, _ in
            sliding = self.option(at: value.location.x)
        }).onEnded({value in
            if let index = self.option(at: value.location.x), self.options[index].direction != self.direction {
                self.direction = self.options[index].direction
            }
        })
    }
    var body: some View {
        HStack(spacing: 0) {
            ForEach(self.options.indices, id: \.self) {index in
                self.button(index)
            }
        }.background(GeometryReader {space in
            Color.clear.onAppear {
                self.width = space.size.width
            }.onChange(of: space.size.width) {width in
                self.width = width
            }
        }).contentShape(Rectangle()).highPriorityGesture(self.slide, including: self.isEnabled ? .all : .subviews).padding(4).modifier(Glass(shape: Capsule())).animation(.spring(response: 0.28, dampingFraction: 0.75), value: self.highlighted).animation(.spring(response: 0.28, dampingFraction: 0.65), value: self.sliding == nil).accessibilityElement(children: .contain).accessibilityLabel("Train Direction")
    }
    private func button(_ index: Int) -> some View {
        let isHighlighted = self.highlighted == index
        return Button(action: {self.direction = self.options[index].direction}) {
            Text(self.options[index].title).font(.footnote.weight(isHighlighted ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.7).foregroundColor(Color("TextColor")).opacity(self.isEnabled ? 1 : 0.4).padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 32).background {
                if (isHighlighted) {
                    Capsule().fill(Color.primary.opacity(0.18)).matchedGeometryEffect(id: "highlight", in: self.highlight).scaleEffect(x: self.sliding == nil ? 1 : 1.05, y: self.sliding == nil ? 1 : 1.16)
                }
            }.contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

struct HomeScreen_Previews: PreviewProvider {
    static var previews: some View {
        HomeScreen()
    }
}
