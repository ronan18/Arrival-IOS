//
//  TripScreen.swift
//  Arrival
//

import ArrivalCore
import ArrivalGTFS
import ArrivalLive
import SwiftUI

/// The trip someone is on, which takes the place of the home screen until they put it away or it is over.
///
/// It is one list of steps. The step to do now is opened up and says everything about it, what is done shrinks to a line,
/// and what comes later stays short. Nothing is said twice.
struct TripScreen: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var trip = ActiveTrip.shared
    @State var isChoosing = false
    /// How high the finished steps are together.
    @State private var doneHeight: CGFloat = 0
    
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status {
            // The step to do now, or one past the last train at the end
            let current = status.phase == .arrived ? plan.legs.count : status.leg
            GeometryReader {space in
                ScrollViewReader {scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            if (current > 0) {
                                VStack(spacing: 12) {
                                    ForEach(0..<current, id: \.self) {index in
                                        TripDoneStep(leg: plan.legs[index], visits: self.trip.visits(leg: index))
                                    }
                                }.padding([.horizontal, .top]).onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {height in
                                    self.doneHeight = height
                                }
                            }
                            // Lies over the end of what is done
                            Color.clear.frame(height: current > 0 ? Self.peek : 0).id(Self.now).padding(.top, current > 0 ? -Self.peek : 0).allowsHitTesting(false)
                            // High enough that what is done can always be scrolled out of view. Without a size of their own, the
                            // steps would shrink their text to share that height
                            self.steps(plan, status, from: current).fixedSize(horizontal: false, vertical: true).padding().frame(minHeight: max(0, space.size.height - (current > 0 ? Self.peek : 0)), alignment: .top)
                        }
                    }.modifier(TripSnapping(rest: current > 0 ? max(0, self.doneHeight - Self.peek) : 0)).onAppear {
                        scroll.scrollTo(Self.now, anchor: .top)
                    }.onChange(of: current) {_ in
                        Task {
                            // Can't scroll past the finished step until it is there
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            withAnimation {
                                scroll.scrollTo(Self.now, anchor: .top)
                            }
                        }
                    }
                }
            }.overlay(alignment: .top) {
                TripTopFade()
            }.safeAreaInset(edge: .bottom, spacing: 0) {
                TripBar(plan: plan, status: status).padding(.horizontal).padding(.bottom, TripSurface.bottom)
            }.background(Self.background).foregroundColor(Color("TextColor")).sheet(isPresented: self.$isChoosing) {
                TripTrainChooser(leg: plan.legs[status.leg], destination: plan.to)
            }
        }
    }
    
    /// The step to do now and everything after it.
    private func steps(_ plan: LiveTripPlan, _ status: LiveTripStatus, from current: Int) -> some View {
        VStack(spacing: 12) {
            if (status.phase == .arrived) {
                TripArrivedStep(name: plan.to.name, due: self.trip.due ?? plan.to.arrives, lateness: self.trip.lateness)
            }
            ForEach(current..<plan.legs.count, id: \.self) {index in
                let leg = plan.legs[index]
                let visits = self.trip.visits(leg: index)
                if (index == current) {
                    TripCurrentStep(plan: plan, status: status, visits: visits) {
                        self.isChoosing = true
                    }
                } else {
                    let connection = self.trip.connection(after: index - 1)
                    if let connection {
                        TripChangeText(leg: leg, connection: connection)
                    }
                    // What a miss would cost only matters ahead of time if that could well happen
                    TripLaterStep(leg: leg, visits: visits, backup: connection?.isTight == true && self.trip.backup?.trip == leg.trip ? self.trip.backup : nil)
                }
            }
        }
    }
    /// Where to scroll to for the step to do now.
    private static let now = "now"
    /// How much of the last finished step stays in view above that, to show that there is something to scroll up to.
    private static let peek: CGFloat = 18
    
    // In dark mode, sheets are gray instead of black and what is on them is lighter to match. This isn't a sheet, but looks like one.
    static let background = Color(uiColor: Self.raised(.systemBackground))
    static let card = Color(uiColor: Self.raised(UIColor(named: "CardBG") ?? .secondarySystemBackground))
    private static func raised(_ color: UIColor) -> UIColor {
        return UIColor {traits in
            color.resolvedColor(with: UITraitCollection(traitsFrom: [traits, UITraitCollection(userInterfaceLevel: .elevated)]))
        }
    }
}

/// Fades the steps out as they scroll up behind the clock and the Dynamic Island.
private struct TripTopFade: View {
    var body: some View {
        // Has no height of its own, so that it only fills the space above the safe area. Only uses the background's color,
        // because a material would lighten the background where there is no step under it
        Color.clear.frame(height: 0).background {
            LinearGradient(stops: [.init(color: TripScreen.background, location: 0.4), .init(color: TripScreen.background.opacity(0.85), location: 0.65), .init(color: TripScreen.background.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Lets the scrolling come to rest at the step to do now or at the very top when it would end up close to there. It goes
/// anywhere else freely.
private struct TripSnapping: ViewModifier {
    /// How far down the step to do now is.
    let rest: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetBehavior(Behavior(rest: self.rest))
        } else {
            content
        }
    }
    @available(iOS 17.0, *)
    private struct Behavior: ScrollTargetBehavior {
        let rest: CGFloat
        private let reach: CGFloat = 60
        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            guard self.rest > 0 else {
                return
            }
            let y = target.rect.minY
            let nearest: CGFloat = y < self.rest / 2 ? 0 : self.rest
            if (abs(y - nearest) < self.reach) {
                target.rect.origin.y = nearest
            }
        }
    }
}

/// The trip over the home screen: all of the screen, or a card that floats at the bottom. The whole screen collapses into the
/// card, and turns to glass on the way.
struct TripSurface: View, Animatable {
    /// How far the card is from the bottom.
    static let bottom: CGFloat = 10
    let plan: LiveTripPlan
    let status: LiveTripStatus
    /// 0 when it is all of the screen, and 1 when it is the card.
    var collapsed: CGFloat
    /// The card to start a trip with, somewhere on screen.
    struct Origin {
        let trip: TripPlan
        /// In the window.
        let frame: CGRect
    }
    /// What it is when it is collapsed, instead of the card at the bottom.
    var origin: Origin? = nil
    @State private var cardHeight: CGFloat = 0
    
    var animatableData: CGFloat {
        get { self.collapsed }
        set { self.collapsed = newValue }
    }
    /// How far along something is that only happens during a part of the animation.
    private func progress(from start: CGFloat, to end: CGFloat) -> CGFloat {
        return min(max((self.collapsed - start) / (end - start), 0), 1)
    }
    
    var body: some View {
        GeometryReader {space in
            let amount = self.progress(from: 0, to: 1)
            let insets = space.safeAreaInsets
            let full = CGRect(x: -insets.leading, y: -insets.top, width: space.size.width + insets.leading + insets.trailing, height: space.size.height + insets.top + insets.bottom)
            let card = self.origin?.frame.offsetBy(dx: -insets.leading, dy: -insets.top) ?? CGRect(x: 16, y: space.size.height - Self.bottom - self.cardHeight, width: max(0, space.size.width - 32), height: self.cardHeight)
            let frame = Self.between(full, card, amount)
            // Starts out as round as the screen, which has square corners if there is a home button
            let shape = RoundedRectangle(cornerRadius: amount == 0 || insets.bottom == 0 ? 24 * amount : 50 - 26 * amount, style: .continuous)
            ZStack(alignment: .topLeading) {
                // Only to know where to collapse to
                ActiveTripCard(plan: self.plan, status: self.status).frame(width: card.width).onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {height in
                    self.cardHeight = height
                }.hidden()
                if (amount > 0) {
                    self.card.frame(width: card.width).opacity(self.progress(from: 0.6, to: 0.95)).frame(width: frame.width, height: frame.height, alignment: .bottom).clipShape(shape).modifier(Glass(shape: shape, isInteractive: true)).offset(x: frame.minX, y: frame.minY).allowsHitTesting(amount > 0.5).transition(.identity)
                }
                if (amount < 1) {
                    let scale = full.width > 0 ? frame.width / full.width : 1
                    TripScreen().frame(width: space.size.width, height: space.size.height).scaleEffect(scale, anchor: .topLeading).offset(x: frame.minX - full.minX * scale, y: frame.minY - full.minY * scale).background {
                        // The screen only fills the space above the safe area while it is in place
                        Cutout(frame: frame, shape: shape).fill(TripScreen.background)
                    }.clipShape(Cutout(frame: frame, shape: shape)).opacity(1 - self.progress(from: 0.35, to: 0.85)).allowsHitTesting(amount < 0.5).transition(.identity)
                }
            }
        }
    }
    @ViewBuilder
    private var card: some View {
        if let origin = self.origin {
            TripStartCard(trip: origin.trip, canStart: true)
        } else {
            ActiveTripCard(plan: self.plan, status: self.status)
        }
    }
    private static func between(_ a: CGRect, _ b: CGRect, _ amount: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            return a + (b - a) * amount
        }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
    /// A shape somewhere else than where the view it cuts is. That can be outside of the safe area.
    private struct Cutout: SwiftUI.Shape {
        let frame: CGRect
        let shape: RoundedRectangle
        func path(in rect: CGRect) -> Path {
            return self.shape.path(in: self.frame)
        }
    }
}

/// Where the trip goes, when it gets there and how far along it is.
private struct TripBar: View {
    let plan: LiveTripPlan
    let status: LiveTripStatus
    @ObservedObject var trip = ActiveTrip.shared
    @State var confirmEnd = false
    private var hasArrived: Bool {
        return self.status.phase == .arrived
    }
    
    var body: some View {
        // Keeps going even when nothing else changes
        TimelineView(.periodic(from: .now, by: 5)) {context in
            let now = context.date.timeIntervalSince1970
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    let minutes = max(0, self.status.finishes - Int(now)) / 60
                    // A long name gets a line of its own
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 0) {
                                self.name.fixedSize()
                                self.arrival
                            }
                            Spacer(minLength: 0)
                            self.timeLeft(minutes)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            self.name.minimumScaleFactor(0.6)
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .lastTextBaseline, spacing: 12) {
                                    self.arrival
                                    Spacer(minLength: 0)
                                    self.timeLeft(minutes)
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    self.arrival
                                    self.timeLeft(minutes)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if (!self.hasArrived) {
                        TripShareButton()
                    }
                    Button(action: {
                        withAnimation {
                            self.trip.isShowing = false
                        }
                    }) {
                        Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).background(Color("TextColor").opacity(0.1), in: Circle()).contentShape(Circle())
                    }.buttonStyle(.plain).accessibilityLabel("Hide trip")
                }
                HStack(spacing: 14) {
                    TripProgressBar(parts: self.parts, now: self.hasArrived ? .infinity : now)
                    self.endButton
                }
            }
        }.foregroundColor(Color("TextColor")).padding(.horizontal, 16).padding(.vertical, 12).modifier(Glass(shape: ArrivalShape.floating)).dynamicTypeSize(...DynamicTypeSize.xxxLarge) // Any larger and it would cover the steps
    }
    private var name: some View {
        Text(self.plan.to.name).font(.title3).bold().lineLimit(1).accessibilityAddTraits(.isHeader)
    }
    private var arrival: some View {
        HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text(self.hasArrived ? "arrived" : "arrives").font(.subheadline)
            TripTimeText(self.status.finishes, font: .subheadline.bold()).late(TimeInterval(self.status.finishes - self.plan.to.arrives))
        }.lineLimit(1).fixedSize().accessibilityElement(children: .combine)
    }
    /// For example "24 min left"
    @ViewBuilder
    private func timeLeft(_ minutes: Int) -> some View {
        if (!self.hasArrived) {
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                if (minutes >= 60) {
                    Text("\(minutes / 60)").font(.title2.weight(.heavy))
                    Text("hr").font(.subheadline.bold())
                }
                Text(minutes < 1 ? "<1" : "\(minutes % 60)").font(.title2.weight(.heavy))
                Text("min left").font(.subheadline.bold())
            }.monospacedDigit().lineLimit(1).fixedSize().accessibilityElement(children: .combine)
        }
    }
    /// Each train, and the waits before them.
    private var parts: [TripProgressBar.Part] {
        var parts: [TripProgressBar.Part] = []
        for index in self.plan.legs.indices {
            let visits = self.trip.visits(leg: index)
            guard let first = visits.first, let last = visits.last else {
                continue
            }
            parts.append(.init(color: Color(bartColor: self.plan.legs[index].color), starts: Double(first.departs), ends: Double(last.arrives)))
        }
        return TripProgressBar.Part.filling(parts, since: self.trip.began.map(Double.init))
    }
    @ViewBuilder
    private var endButton: some View {
        if (self.hasArrived) {
            Button("done") {
                self.end()
            }.buttonStyle(TripButtonStyle(isProminent: true))
        } else {
            Button("end trip") {
                self.confirmEnd = true
            }.buttonStyle(TripButtonStyle(color: .red)).confirmationDialog("End this trip?", isPresented: self.$confirmEnd, titleVisibility: .visible) {
                Button("End trip", role: .destructive) {
                    self.end()
                }
            }
        }
    }
    private func end() {
        Task {
            await self.trip.end()
        }
    }
}

/// The whole trip by time: each train in its line's color, gray while waiting for the next one, and a dot for now.
struct TripProgressBar: View {
    struct Part {
        /// Nothing while waiting.
        let color: Color?
        let starts: Double
        let ends: Double
        var length: Double {
            return max(0, self.ends - self.starts)
        }
        /// Trains with the time in between them.
        /// - Parameter start: when the wait for the first train starts, to have that too.
        static func filling(_ trains: [Part], since start: Double? = nil) -> [Part] {
            var parts: [Part] = []
            for train in trains {
                if let before = parts.last?.ends ?? start, before < train.starts {
                    parts.append(.init(color: nil, starts: before, ends: train.starts))
                }
                parts.append(train)
            }
            return parts
        }
    }
    let parts: [Part]
    /// Leaves out the dot if there is none.
    var now: Double? = nil
    private let height: CGFloat = 8
    private let dot: CGFloat = 16
    private let spacing: CGFloat = 2
    
    var body: some View {
        GeometryReader {space in
            let widths = self.widths(in: space.size.width)
            ZStack(alignment: .leading) {
                HStack(spacing: self.spacing) {
                    ForEach(self.parts.indices, id: \.self) {index in
                        Rectangle().fill(self.parts[index].color ?? Color(white: 0.7)).frame(width: widths[index])
                    }
                }.frame(height: self.height).clipShape(Capsule()).padding(1.5).background(.white, in: Capsule()).padding(-1.5)
                if let now = self.now {
                    Circle().fill(.white).overlay {
                        Circle().strokeBorder(Color("ArrivalBlue"), lineWidth: 3)
                    }.frame(width: self.dot, height: self.dot).shadow(color: .black.opacity(0.3), radius: 2, y: 1).offset(x: min(max(self.position(now, in: widths) - self.dot / 2, 0), max(0, space.size.width - self.dot)))
                }
            }.frame(maxHeight: .infinity)
        }.frame(height: self.dot).animation(.default, value: self.now).accessibilityElement(children: .ignore).accessibilityLabel("Trip progress").accessibilityValue("\(Int(self.progress * 100))%")
    }
    /// By how long each part takes. Short ones are still wide enough to see.
    private func widths(in width: CGFloat) -> [CGFloat] {
        let smallest: CGFloat = 4, total = self.parts.reduce(0) { $0 + $1.length }
        let space = max(0, width - CGFloat(self.parts.count - 1) * self.spacing - CGFloat(self.parts.count) * smallest)
        return self.parts.map({ smallest + (total > 0 ? space * $0.length / total : 0) })
    }
    private func position(_ now: Double, in widths: [CGFloat]) -> CGFloat {
        var x: CGFloat = 0
        for (part, width) in zip(self.parts, widths) {
            if (now < part.ends) {
                return x + (part.length > 0 ? width * max(0, now - part.starts) / part.length : 0)
            }
            x += width + self.spacing
        }
        return max(0, x - self.spacing)
    }
    private var progress: Double {
        guard let now = self.now, let first = self.parts.first?.starts, let last = self.parts.last?.ends, last > first else {
            return 0
        }
        return min(max((now - first) / (last - first), 0), 1)
    }
}

/// What there is between two trains: how long, and where to go. Stands out when there's hardly any time, so that someone knows
/// before they get off.
struct TripChangeText: View {
    let leg: LiveTripPlan.Leg
    let connection: LiveTripStatus.Connection
    /// - Parameter station: whether to say where. The trains before and after this say so too.
    private func text(station: Bool) -> String {
        let place = station ? " at \(self.leg.from.name)" : ""
        let time: String
        if (self.connection.mayWait == true) {
            time = "change quickly\(place), the train may wait"
        } else if (self.leg.isConnector || self.connection.departs < self.connection.arrives) {
            time = "change trains\(place)"
        } else if (self.connection.isTight) {
            time = self.connection.minutes < 1 ? "less than a minute to change\(place)" : "only \(self.connection.minutes) min to change\(place)"
        } else {
            time = "wait for \(self.connection.minutes) min\(place)"
        }
        return [time, self.connection.place].compactMap({ $0 }).joined(separator: ", ")
    }
    private func line(station: Bool) -> Text {
        let text = self.text(station: station)
        guard self.connection.isTight else {
            return Text(text).font(.subheadline)
        }
        return (Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundColor(.orange) + Text(" \(text)")).font(.subheadline.bold())
    }
    var body: some View {
        // On one line if at all possible
        ViewThatFits(in: .horizontal) {
            self.line(station: true).fixedSize()
            self.line(station: false).fixedSize()
            self.line(station: false).fixedSize(horizontal: false, vertical: true)
        }.multilineTextAlignment(.center).accessibilityElement(children: .ignore).accessibilityLabel(self.text(station: true))
    }
}

extension ActiveTrip.Backup {
    /// For the train to take now, such as "next one in 15 minutes, arrives 9:02am"
    func text(at now: Date) -> String {
        let minutes = Int(self.departs.timeIntervalSince(now)) / 60
        return self.text(minutes < 1 ? "now" : "in \(Self.length(minutes))")
    }
    /// For a train later on, such as "next one 15 minutes later, arrives 9:02am". How long that is from now says little then.
    /// - Parameter train: when the train that this is instead of leaves.
    func text(after train: Date) -> String {
        return self.text("\(Self.length(max(1, Int((self.departs.timeIntervalSince(train) / 60).rounded())))) later")
    }
    private func text(_ wait: String) -> String {
        return "next one \(wait), arrives \(self.arrives.bayTime.lowercased().filter({ !$0.isWhitespace }))"
    }
    private static func length(_ minutes: Int) -> String {
        return "\(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }
}

/// The card around a train's step, with its line's color down the side like in the trip's details, or all the way around for
/// the current one.
struct TripStepCard: ViewModifier {
    let color: Color
    /// Whether the whole card has the line's color.
    var isLit = false
    /// Whether this is what to do now.
    var isCurrent = false
    func body(content: Content) -> some View {
        content.padding(.leading, self.isCurrent ? 16 : 20).padding([.vertical, .trailing]).card(self.isLit ? self.color : TripScreen.card, line: self.isCurrent ? nil : self.color).overlay {
            if (self.isCurrent) {
                ArrivalShape.card.strokeBorder(self.color, lineWidth: 3)
            }
        }
    }
}

/// A train that someone is done with, in gray. Its stops are there to look back at.
struct TripDoneStep: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    @State var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").accessibilityLabel("done")
                Text("\(self.leg.from.name) to \(self.leg.to.name)").lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                TripTimeText(self.visits.last!.arrives, font: .headline)
            }.font(.headline).accessibilityElement(children: .combine)
            DisclosureGroup(TripWords.ride(self.visits), isExpanded: self.$expanded) {
                ForEach(self.leg.stops.indices, id: \.self) {index in
                    HStack {
                        Text(self.leg.stops[index].name).strikethrough(self.visits[index].isSkipped).lineLimit(1)
                        Spacer()
                        TripStopTime(visit: self.visits[index], time: index == 0 ? self.visits[index].departs : self.visits[index].arrives, planned: index == 0 ? self.leg.stops[index].departs : self.leg.stops[index].arrives, font: .subheadline, lateColor: .secondary, isEnd: index == 0 || index == self.leg.stops.count - 1)
                    }.padding(.top, 8).accessibilityElement(children: .combine)
                }
            }.font(.subheadline)
        }.foregroundColor(.secondary).tint(.secondary).modifier(TripStepCard(color: .gray)).opacity(0.7)
    }
}

/// The end of the trip, and whether it got there when it was meant to.
private struct TripArrivedStep: View {
    let name: String
    /// When it was meant to get there.
    let due: Int
    /// In seconds. Nil if BART didn't say.
    let lateness: Int?
    /// Less than a minute doesn't count, like everywhere else.
    private var minutes: Int {
        return (self.lateness ?? 0) / 60
    }
    private var color: Color {
        return self.lateness == nil ? Color("ArrivalBlue") : self.minutes > 0 ? .orange : .green
    }
    private var punctuality: String {
        if (self.minutes == 0) {
            return "On time"
        }
        return self.minutes > 0 ? "Delayed \(self.minutes) min" : "\(-self.minutes) min early"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: "flag.checkered").font(.title2.bold()).foregroundColor(self.color).frame(width: 52, height: 52).background(self.color.opacity(0.15), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("You've arrived at").font(.headline)
                    Text(self.name).font(.title.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.6)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            }
            Rectangle().fill(Color("TextColor").opacity(0.15)).frame(height: 1)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline) {
                    self.result
                    if (self.lateness != nil) {
                        Spacer()
                    }
                    self.schedule
                }
                VStack(alignment: .leading, spacing: 4) {
                    self.result
                    self.schedule
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).modifier(TripStepCard(color: self.color, isCurrent: true))
    }
    @ViewBuilder
    private var result: some View {
        if (self.lateness != nil) {
            Label(self.punctuality, systemImage: self.minutes > 0 ? "clock.badge.exclamationmark" : "checkmark.circle.fill").font(.headline).foregroundColor(self.color).fixedSize()
        }
    }
    private var schedule: some View {
        HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text("scheduled for").font(.subheadline)
            TripTimeText(self.due, font: .subheadline.bold())
        }.lineLimit(1).minimumScaleFactor(0.6).accessibilityElement(children: .combine)
    }
}

/// A train to change to later on. Its stops are there to look at, but don't take up space until then.
struct TripLaterStep: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    /// The next train after this one, if this one could be missed.
    var backup: ActiveTrip.Backup? = nil
    @State var expanded = false
    var body: some View {
        let between = 1..<(self.leg.stops.count - 1)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    TripTrainName(leg: self.leg)
                    Text("From \(self.leg.from.name)").font(.subheadline)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    TripStopTime(visit: self.visits[0], time: self.visits[0].departs, planned: self.leg.from.departs)
                    LiveLabel(isPredicted: TripWords.isPredicted(self.visits))
                }
            }.accessibilityElement(children: .combine)
            if let backup = self.backup {
                Text(backup.text(after: Date(timeIntervalSince1970: TimeInterval(self.visits[0].departs)))).font(.subheadline).foregroundColor(.secondary)
            }
            if (between.isEmpty) {
                Text(TripWords.ride(self.visits)).font(.subheadline)
            } else {
                DisclosureGroup(TripWords.ride(self.visits), isExpanded: self.$expanded) {
                    ForEach(between, id: \.self) {index in
                        self.row(index, font: .subheadline)
                    }
                }.font(.subheadline)
            }
            // Where it ends is there to see without opening the list
            self.row(self.leg.stops.count - 1, font: .headline)
        }.modifier(TripStepCard(color: Color(bartColor: self.leg.color)))
    }
    private func row(_ index: Int, font: Font) -> some View {
        HStack {
            Text(self.leg.stops[index].name).font(font).strikethrough(self.visits[index].isSkipped).lineLimit(1)
            Spacer()
            TripStopTime(visit: self.visits[index], time: self.visits[index].arrives, planned: self.leg.stops[index].arrives, font: font, isEnd: index == self.leg.stops.count - 1)
        }.padding(.top, 8).accessibilityElement(children: .combine)
    }
}

/// What to do now, and everything there is to say or ask about it.
private struct TripCurrentStep: View {
    let plan: LiveTripPlan
    let status: LiveTripStatus
    let visits: [LiveTripPlan.Visit]
    let choose: () -> Void
    @Environment(\.dynamicTypeSize) var typeSize
    @EnvironmentObject var appState: AppState
    @ObservedObject var trip = ActiveTrip.shared
    @State var expanded = false
    
    private var leg: LiveTripPlan.Leg {
        return self.plan.legs[self.status.leg]
    }
    private var isRiding: Bool {
        return self.status.phase == .riding
    }
    private var isNextStop: Bool {
        return self.isRiding && self.status.stopsLeft <= 1
    }
    private var lineColor: Color {
        return Color(bartColor: self.leg.color)
    }
    private var textColor: Color {
        guard self.isNextStop else {
            return Color("TextColor")
        }
        return ActiveTripCard.isLight(self.leg.color) ? .black : .white
    }
    /// Blue can't be read on most lines' colors.
    private var buttonStyle: TripButtonStyle {
        return self.isNextStop ? TripButtonStyle(color: self.textColor) : TripButtonStyle()
    }
    private var mainButtonStyle: TripButtonStyle {
        return self.isNextStop ? TripButtonStyle(isProminent: true, color: self.textColor, prominentText: self.lineColor) : TripButtonStyle(isProminent: true)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Counts down even when nothing else changes
            TimelineView(.periodic(from: .now, by: 5)) {context in
                let now = Int(context.date.timeIntervalSince1970)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top, spacing: 12) {
                            self.instruction
                            Spacer(minLength: 0)
                            self.countdown(at: now)
                        }
                        let detail = self.detail(at: now)
                        if (!detail.isEmpty) {
                            // A little smaller if that keeps it on one line
                            ViewThatFits(in: .horizontal) {
                                Text(detail).font(.title3.bold()).fixedSize()
                                Text(detail).font(.headline).fixedSize()
                                Text(detail).font(.headline).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let backup = self.trip.backup, !self.isRiding, backup.trip == self.leg.trip {
                            Text(backup.text(at: context.date)).font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    self.question(at: now)
                }
            }
            HStack {
                Button(action: self.choose) {
                    Label(self.isRiding ? "I'm on a different train" : "take a different train", systemImage: "arrow.left.arrow.right").font(.subheadline.bold()).foregroundColor(self.isNextStop ? self.textColor : .accentColor).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                LiveLabel(isPredicted: TripWords.isPredicted(self.visits))
            }
            Rectangle().fill(self.textColor.opacity(0.15)).frame(height: 1).padding(.bottom, 10)
            self.stops
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundColor(self.textColor).modifier(TripStepCard(color: self.lineColor, isLit: self.isNextStop, isCurrent: true))
    }
    /// What to do, with the train or station on a line of its own so that long names don't take up a few big ones.
    private var instruction: some View {
        let name = self.isRiding ? self.leg.to.name : self.leg.destination
        return VStack(alignment: .leading, spacing: 0) {
            Text(self.lead).font(.headline)
            if (self.isRiding) {
                self.big(name)
            } else {
                // Without "train" there is more room for the name
                ViewThatFits(in: .horizontal) {
                    self.big("\(name) train").fixedSize()
                    self.big(name)
                }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(self.isNextStop ? "Get off at the next stop, \(name)" : "\(self.lead) \(name)\(self.isRiding ? "" : " train")").accessibilityAddTraits([.isStaticText, .isHeader])
    }
    private var lead: String {
        switch self.status.phase {
        case .waiting:
            return "Take the"
        case .changing:
            return "Change to the"
        case .riding, .arrived:
            return "Get off at"
        }
    }
    private func big(_ text: String) -> some View {
        Text(text).font(.title.weight(.heavy)).lineLimit(self.typeSize.isAccessibilitySize ? 3 : 1).minimumScaleFactor(0.6)
    }
    /// How long until the train leaves, or how many stops are left.
    @ViewBuilder
    private func countdown(at now: Int) -> some View {
        let minutes = (self.status.target - now) / 60
        if (self.isRiding) {
            // The instruction already says that it's next to VoiceOver
            self.corner(self.isNextStop ? "next" : "\(self.status.stopsLeft)", unit: self.isNextStop ? nil : "stops").accessibilityHidden(self.isNextStop).accessibilityLabel("\(self.status.stopsLeft) stops left")
        } else if (minutes < 100) {
            // Hundreds of minutes are harder to read than the time, which is right below this
            self.corner(minutes < 1 ? "now" : "\(minutes)", unit: minutes < 1 ? nil : "min").accessibilityLabel(minutes < 1 ? "leaves now" : "leaves in \(minutes) min")
        }
    }
    private func corner(_ text: String, unit: String?) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 3) {
            Text(text).font(.largeTitle.weight(.heavy)).monospacedDigit()
            if let unit {
                Text(unit).font(.headline)
            }
        }.lineLimit(1).fixedSize().accessibilityElement(children: .ignore)
    }
    private func detail(at now: Int) -> String {
        guard !self.isRiding else {
            return self.status.isArriving == true ? "arriving now" : TripWords.until(self.status.target, at: now)
        }
        var parts: [String] = []
        if let place = self.status.connection?.place ?? self.status.platform.map({ "platform \($0)" }) {
            parts.append(place)
        }
        // How late it is goes with the times below
        return parts.joined(separator: ", ")
    }
    /// The one thing that needs an answer or to be read, if there is any.
    @ViewBuilder
    private func question(at now: Int) -> some View {
        if let problem = self.status.problem {
            TripPrompt(title: problem.explanation, color: self.isNextStop ? self.textColor : .yellow) {
                Button("find another way") {
                    guard let from = self.trip.nextStation else {
                        return
                    }
                    let to = self.plan.to.station
                    Task {
                        await self.trip.end()
                        await self.appState.plan(from: from, to: to)
                    }
                }.buttonStyle(self.mainButtonStyle)
            }
        } else if (self.status.isUnsure == true) {
            TripPrompt(title: "Did you get on?", color: self.isNextStop ? self.textColor : Color("ArrivalBlue")) {
                Button("missed it") {
                    Task {
                        await self.trip.answer(isOnTrain: false)
                    }
                }.buttonStyle(self.buttonStyle)
                Button("yes") {
                    Task {
                        await self.trip.answer(isOnTrain: true)
                    }
                }.buttonStyle(self.mainButtonStyle)
            }
        } else if let better = self.trip.better, better.legs.indices.contains(self.status.leg) {
            TripPrompt(title: "\(better.legs[self.status.leg].destination) train at \(Date(timeIntervalSince1970: TimeInterval(better.legs[self.status.leg].from.departs)).bayTime.filter({ $0.isNumber || $0 == ":" })) gets you to \(self.plan.to.name) \(self.trip.betterBy) minutes sooner") {
                Button("take it") {
                    self.trip.takeBetter()
                }.buttonStyle(self.mainButtonStyle)
            }
        } else if (self.status.isBoarding == true) {
            // Nobody has to say this. It helps where the location can't tell
            Button("I'm on") {
                Task {
                    await self.trip.answer(isOnTrain: true)
                }
            }.buttonStyle(self.mainButtonStyle).padding(.top, 10)
        }
    }
    
    // MARK: Stops
    
    /// The stop the train is at, or gets to next.
    private var current: Int? {
        guard self.isRiding else {
            return nil
        }
        return self.visits.indices.first(where: { !self.visits[$0].hasLeft && !self.visits[$0].isSkipped })
    }
    @ViewBuilder
    private var stops: some View {
        let between = 1..<(self.leg.stops.count - 1)
        VStack(spacing: 8) {
            self.row(0)
            if (self.isRiding) {
                ForEach(between, id: \.self) {index in
                    self.row(index)
                }
            } else if (between.isEmpty) {
                Text(TripWords.ride(self.visits)).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                DisclosureGroup(TripWords.ride(self.visits), isExpanded: self.$expanded) {
                    ForEach(between, id: \.self) {index in
                        self.row(index).padding(.top, 6)
                    }
                }.font(.subheadline)
            }
            self.row(self.leg.stops.count - 1)
        }
    }
    private func row(_ index: Int) -> some View {
        let visit = self.visits[index]
        let isEnd = index == 0 || index == self.leg.stops.count - 1
        let isCurrent = index == self.current
        let hasLeft = self.isRiding && visit.hasLeft
        return HStack {
            HStack(spacing: 4) {
                if (self.isRiding) {
                    Image(systemName: self.symbol(index, hasLeft: hasLeft, isCurrent: isCurrent)).font(.subheadline).foregroundColor(self.isNextStop ? self.textColor : self.lineColor).frame(width: 22, alignment: .leading).accessibilityHidden(true)
                }
                Text(self.leg.stops[index].name).font(isEnd || isCurrent ? .headline : .subheadline).strikethrough(visit.isSkipped).lineLimit(1)
            }
            Spacer()
            TripStopTime(visit: visit, time: index == 0 ? visit.departs : visit.arrives, planned: index == 0 ? self.leg.from.departs : self.leg.stops[index].arrives, font: isEnd || isCurrent ? .headline : .subheadline, lateColor: self.isNextStop ? self.textColor : nil, isEnd: isEnd)
        }.opacity(hasLeft ? 0.5 : 1).accessibilityElement(children: .combine).accessibilityValue(hasLeft ? "passed" : isCurrent ? (index == 0 ? "current stop" : "next stop") : "")
    }
    /// The arrow is only for where to get off.
    private func symbol(_ index: Int, hasLeft: Bool, isCurrent: Bool) -> String {
        if (index == self.leg.stops.count - 1) {
            return "arrow.forward.circle.fill"
        }
        return hasLeft ? "checkmark.circle" : isCurrent ? "circle.fill" : "circle"
    }
}

/// Where a train goes, next to its line's color.
struct TripTrainName: View {
    let leg: LiveTripPlan.Leg
    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "arrow.forward.circle.fill").foregroundColor(Color(bartColor: self.leg.color)).symbolRenderingMode(self.leg.color == "FFFF33" ? .monochrome : .hierarchical).accessibilityHidden(true)
            Text(self.leg.destination).font(.headline).lineLimit(1)
        }
    }
}

/// When a train is at a stop.
struct TripStopTime: View {
    let visit: LiveTripPlan.Visit
    let time: Int
    /// When it was planned.
    let planned: Int
    var font: Font = .headline
    /// Something else than red for when it's late, where that can't be read.
    var lateColor: Color? = nil
    /// Whether this is where someone gets on or off. A late train is late everywhere, so only those say so.
    var isEnd = true
    var body: some View {
        TripTimeText(self.time, font: self.font).late(self.isEnd ? TimeInterval(self.time - self.planned) : nil, color: self.lateColor)
    }
}

enum TripWords {
    /// Whether BART says when a train gets to the stops that are left.
    static func isPredicted(_ visits: [LiveTripPlan.Visit]) -> Bool {
        return visits.contains(where: { $0.isLive && !$0.hasLeft })
    }
    /// Goes after "Get off at Daly City", such as "in 2 min".
    static func until(_ time: Int, at now: Int) -> String {
        let minutes = (time - now) / 60
        return minutes < 1 ? "now" : "in \(minutes) min"
    }
    /// For example "12 min, 3 stops"
    static func ride(_ visits: [LiveTripPlan.Visit]) -> String {
        let minutes = max(0, visits.last!.arrives - visits[0].departs) / 60
        let stops = visits.dropFirst().filter({ !$0.isSkipped }).count
        return "\(minutes) min, \(stops) \(stops == 1 ? "stop" : "stops")"
    }
}

/// A small, round button, such as for starting a trip.
struct TripButtonStyle: ButtonStyle {
    var isProminent = false
    var color = Color("ArrivalBlue")
    var prominentText = Color.white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold()).lineLimit(1).fixedSize().foregroundColor(self.isProminent ? self.prominentText : self.color).padding(.horizontal, 14).padding(.vertical, 8).background(self.color.opacity(self.isProminent ? 1 : 0.15), in: Capsule()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A line that asks or says something about a step.
private struct TripPrompt<Buttons: View>: View {
    let title: String
    var color = Color("ArrivalBlue")
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack {
            Text(self.title).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            self.buttons
        }.padding(12).background(self.color.opacity(0.15), in: ArrivalShape.inner).padding(.top, 10)
    }
}

/// A time such as "7:30am", also once it has passed.
private struct TripTimeText: View {
    let time: String
    let font: Font
    init(_ time: Int, font: Font = .headline) {
        self.font = font
        self.time = Date(timeIntervalSince1970: TimeInterval(time)).bayTime
    }
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            Text(self.time.filter({ $0.isNumber || $0 == ":" })).font(self.font)
            Text(self.time.filter(\.isLetter).lowercased()).font(.caption)
        }.accessibilityElement(children: .ignore).accessibilityLabel(self.time)
    }
}

extension LiveTripStatus.Problem {
    var explanation: String {
        switch self {
        case .canceled:
            return "A train on this trip was canceled"
        case .skipped:
            return "A train is skipping a stop you need"
        case .missed:
            return "You may miss your next train"
        }
    }
}

/// The trains around now at a station, for someone who is on another one or wants to be.
private struct TripTrainChooser: View {
    let leg: LiveTripPlan.Leg
    let destination: LiveTripPlan.Stop
    @Environment(\.dismiss) var dismiss
    @State var choices: [TripChoice]? = nil
    @State var isTaking = false
    @State var isUseless = false
    
    var body: some View {
        NavigationView {
            List {
                Section(footer: Text("Pick the train you caught or want to take.").foregroundColor(.gray)) {
                    if let choices = self.choices {
                        if (choices.isEmpty) {
                            Text("No trains to \(self.destination.name) right now")
                        }
                        ForEach(choices, id: \.run.leg) {choice in
                            Button(action: {
                                self.isTaking = true
                                Task {
                                    if (await ActiveTrip.shared.take(choice.run)) {
                                        self.dismiss()
                                    } else {
                                        self.isUseless = true
                                        ActiveTrip.shared.mark(.useless)
                                    }
                                    self.isTaking = false
                                }
                            }) {
                                self.row(choice)
                            }.disabled(self.isTaking)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }.foregroundColor(Color("TextColor")).navigationTitle("Trains at \(self.leg.from.name)").navigationBarTitleDisplayMode(.inline).navigationBarItems(trailing: Button("Close") {
                self.dismiss()
            }).alert("You can't get to \(self.destination.name) from that train", isPresented: self.$isUseless) {
                Button("OK", role: .cancel) {}
            }
        }.task {
            ActiveTrip.shared.mark(.looked)
            self.choices = await ActiveTrip.shared.trainsToChoose()
        }
    }
    /// For example "7:30am"
    private static func short(_ date: Date) -> String {
        return date.bayTime.lowercased().filter({ !$0.isWhitespace })
    }
    /// Looks like `late`, but as part of a sentence.
    private static func arrival(_ choice: TripChoice) -> Text {
        let time = Self.short(choice.arrives)
        guard let minutes = Lateness.minutes(choice.delay) else {
            return Text(time)
        }
        return Text("\(time) (+\(minutes))").bold().foregroundColor(Lateness.color).accessibilityLabel("\(time), \(minutes) min late")
    }
    private func row(_ choice: TripChoice) -> some View {
        let run = choice.run
        let now = Int(Date.now.timeIntervalSince1970)
        let visit = run.leg.visits(train: run.train, at: now)[0]
        let time = Self.short(Date(timeIntervalSince1970: TimeInterval(visit.departs)))
        let isPlanned = run.leg.trip == self.leg.trip && run.leg.day == self.leg.day
        return HStack {
            RoundedRectangle(cornerRadius: 2).fill(Color(bartColor: run.leg.color)).frame(width: 5, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(run.leg.destination).font(.headline)
                (Text("Arrives at ") + Self.arrival(choice) + Text(", \(choice.changes.isEmpty ? "direct" : "change at \(choice.changes.joined(separator: " and "))")")).font(.caption)
            }
            Spacer()
            if (isPlanned) {
                Image(systemName: "checkmark").accessibilityLabel("Your trip")
            }
            Text(visit.hasLeft ? "left \(time)" : time).font(.subheadline).monospacedDigit().late(TimeInterval(visit.departs - run.leg.from.departs))
        }.opacity(visit.hasLeft ? 0.6 : 1).accessibilityElement(children: .combine)
    }
}

/// Something that just changed about the trip. Pops up over whatever is on screen, except for the next stop on the trip's own
/// screen, where its step says so.
struct TripMessage: View {
    @ObservedObject var trip = ActiveTrip.shared
    var body: some View {
        if let message = self.trip.message, !(message.isNextStop && self.trip.isShowing) {
            Button(action: {
                withAnimation {
                    self.trip.message = nil
                }
            }) {
                HStack(spacing: 12) {
                    Image(systemName: message.isNextStop ? "bell.fill" : "info.circle.fill").font(.title2).foregroundColor(Color("ArrivalBlue")).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(message.title).font(.headline)
                        Text(message.body).font(.subheadline)
                    }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "xmark").font(.subheadline.bold()).opacity(0.5).accessibilityHidden(true)
                }.foregroundColor(Color("TextColor")).padding(16).contentShape(ArrivalShape.floating).modifier(Glass(shape: ArrivalShape.floating, isInteractive: true))
            }.buttonStyle(.plain).padding(.horizontal).accessibilityElement(children: .combine).accessibilityHint("Dismisses this").transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// The trip while the home screen is on screen. Opens the trip again.
struct ActiveTripCard: View {
    let plan: LiveTripPlan
    let status: LiveTripStatus
    var body: some View {
        let isLit = self.status.phase == .riding && self.status.stopsLeft <= 1
        let lineColor = Color(bartColor: status.color), onLine: Color = Self.isLight(status.color) ? .black : .white
        Button(action: {
            withAnimation {
                ActiveTrip.shared.isShowing = true
            }
        }) {
            HStack(spacing: 12) {
                Image(systemName: self.symbol(status)).font(.headline).foregroundColor(isLit ? lineColor : status.problem == nil ? onLine : .black).frame(width: 40, height: 40).background(isLit ? onLine : status.problem == nil ? lineColor : .yellow, in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.title(status, plan: plan)).font(.headline)
                    // Counts down even when nothing else changes
                    TimelineView(.periodic(from: .now, by: 5)) {context in
                        Text(self.detail(status, plan: plan, at: Int(context.date.timeIntervalSince1970))).font(.subheadline).opacity(0.7)
                    }
                }.lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if (status.phase == .riding) {
                    // Like on the trip's screen
                    HStack(alignment: .lastTextBaseline, spacing: 3) {
                        Text(isLit ? "next" : "\(status.stopsLeft)").font(.title.weight(.heavy)).monospacedDigit()
                        if (!isLit) {
                            Text("stops").font(.subheadline.bold())
                        }
                    }.lineLimit(1).fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(isLit ? "next stop" : "\(status.stopsLeft) stops left")
                } else if (status.phase != .arrived) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("leaves").font(.caption).opacity(0.7)
                        // Counts down even when nothing else changes
                        TimelineView(.periodic(from: .now, by: 5)) {_ in
                            TimeDisplayText(Date(timeIntervalSince1970: TimeInterval(status.target)), mode: .timeTill, font: .title3.bold()).late(TimeInterval(status.late))
                        }
                    }.fixedSize()
                }
                Image(systemName: "chevron.up").font(.subheadline.bold()).opacity(0.5).accessibilityHidden(true)
            }.foregroundColor(isLit ? onLine : Color("TextColor")).padding(.horizontal, 14).padding(.vertical, 12).contentShape(ArrivalShape.floating).background(isLit ? lineColor : .clear, in: ArrivalShape.floating)
        }.buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityHint("Shows your trip")
    }
    /// Whether black is easier to read on a line's color than white, such as on yellow.
    static func isLight(_ color: String?) -> Bool {
        guard let value = color.flatMap({ UInt32($0, radix: 16) }) else {
            return false
        }
        return 0.299 * Double(value >> 16 & 0xFF) + 0.587 * Double(value >> 8 & 0xFF) + 0.114 * Double(value & 0xFF) > 150
    }
    private func symbol(_ status: LiveTripStatus) -> String {
        guard status.problem == nil else {
            return "exclamationmark.triangle.fill"
        }
        switch status.phase {
        case .arrived:
            return "flag.checkered"
        case .changing:
            return "arrow.triangle.swap"
        case .waiting, .riding:
            return "tram.fill"
        }
    }
    private func title(_ status: LiveTripStatus, plan: LiveTripPlan) -> String {
        switch status.phase {
        case .waiting, .changing:
            return "\(plan.legs[status.leg].destination) train"
        case .riding:
            return "Get off at \(plan.legs[status.leg].to.name)"
        case .arrived:
            return "You're at \(plan.to.name)"
        }
    }
    private func detail(_ status: LiveTripStatus, plan: LiveTripPlan, at now: Int) -> String {
        if let problem = status.problem {
            return problem.explanation
        }
        switch status.phase {
        case .waiting, .changing:
            return "Trip to \(plan.to.name)"
        case .riding:
            return status.isArriving == true ? "arriving now" : TripWords.until(status.target, at: now)
        case .arrived:
            return "Your trip is over"
        }
    }
}
