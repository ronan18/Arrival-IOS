//
//  TripScreen.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import SwiftUI

/// The trip someone is on, which takes the place of the home screen until they put it away or it is over. What to do now is
/// at the top. Under it are the same steps as in the trip's details from before it started, except that they keep up.
struct TripScreen: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var trip = ActiveTrip.shared
    @State var confirmEnd = false
    @State var isChoosing = false
    
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status {
            VStack(spacing: 0) {
                self.header(plan, status)
                self.summary(plan, status)
                Divider()
                ScrollView {
                    VStack {
                        if (status.phase != .arrived) {
                            Button(action: {
                                self.isChoosing = true
                            }) {
                                Label(status.phase == .riding ? "I'm on a different train" : "take a different train", systemImage: "arrow.left.arrow.right").font(.subheadline.bold()).foregroundColor(.accentColor).padding(.vertical, 8)
                            }
                        }
                        self.prompt(plan, status).padding(.bottom, 8)
                        ForEach(plan.legs.indices, id: \.self) {index in
                            let visits = self.trip.visits(leg: index)
                            if (index > 0) {
                                let arrived = self.trip.visits(leg: index - 1).last!.arrives
                                // Once someone is there, it's how much longer
                                TimelineView(.periodic(from: .now, by: 5)) {context in
                                    Text(self.change(to: plan.legs[index], departs: visits[0].departs, since: status.phase == .changing && status.leg == index ? max(arrived, Int(context.date.timeIntervalSince1970)) : arrived)).font(.subheadline).multilineTextAlignment(.center)
                                }.opacity(index < status.leg || (index == status.leg && status.phase != .changing) || status.phase == .arrived ? 0.5 : 1)
                            }
                            TripLegCard(leg: plan.legs[index], visits: visits, isOver: index < status.leg || status.phase == .arrived)
                        }
                        Text("\(Image(systemName: "flag.checkered")) arrive at \(plan.to.name)").font(.subheadline).multilineTextAlignment(.center)
                        self.endButton(status).padding(.top, 20)
                    }.padding([.horizontal, .bottom])
                }
            }.background(Color(.systemBackground)).foregroundColor(Color("TextColor")).sheet(isPresented: self.$isChoosing) {
                TripTrainChooser(leg: plan.legs[status.leg], destination: plan.to)
            }
        }
    }
    /// What to do now.
    private func header(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(self.step(plan, status)).font(.title).bold().lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Text(self.detail(plan, status)).font(.subheadline)
            }
            Spacer()
            Button(action: {
                withAnimation {
                    self.trip.isShowing = false
                }
            }) {
                Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).contentShape(Circle()).modifier(Glass(shape: Circle(), isInteractive: true))
            }.buttonStyle(.plain).accessibilityLabel("Hide trip")
        }.padding([.horizontal, .top])
    }
    private func endButton(_ status: LiveTripStatus) -> some View {
        Button(action: {
            if (status.phase == .arrived) {
                Task {
                    await self.trip.end()
                }
            } else {
                self.confirmEnd = true
            }
        }) {
            Text(status.phase == .arrived ? "done" : "end trip").font(.headline).foregroundColor(.white).frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large).tint(status.phase == .arrived ? Color("ArrivalBlue") : .red).confirmationDialog("End this trip?", isPresented: self.$confirmEnd, titleVisibility: .visible) {
            Button("End trip", role: .destructive) {
                Task {
                    await self.trip.end()
                }
            }
        }
    }
    private func summary(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(self.trip.visits(leg: 0)[0].hasLeft ? "Departed" : "Departs").font(.caption)
                TripTimeText(self.trip.visits(leg: 0)[0].departs)
            }
            Spacer()
            if (status.phase != .arrived) {
                VStack(alignment: .center) {
                    // Counts down even when nothing else changes
                    TimelineView(.periodic(from: .now, by: 5)) {_ in
                        let target = Date(timeIntervalSince1970: TimeInterval(status.target))
                        VStack {
                            Text((status.phase == .riding ? (status.leg + 1 < plan.legs.count ? "change" : "arrives") : "leaves") + (target.timeIntervalSinceNow < 60 ? "" : " in")).font(.caption)
                            TimeDisplayText(target, mode: .timeTill)
                        }
                    }
                }
                Spacer()
            }
            VStack(alignment: .leading) {
                Text(status.phase == .arrived ? "Arrived" : "Arrives").font(.caption)
                TripTimeText(status.finishes)
            }
        }.padding()
    }
    private func step(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> String {
        let leg = plan.legs[status.leg]
        switch status.phase {
        case .waiting:
            return "Take the \(leg.destination) train"
        case .changing:
            return "Change to the \(leg.destination) train"
        case .riding:
            return status.stopsLeft <= 1 ? "Get off at the next stop" : "Get off at \(leg.to.name)"
        case .arrived:
            return "You're at \(plan.to.name)"
        }
    }
    private func detail(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> String {
        let leg = plan.legs[status.leg]
        switch status.phase {
        case .waiting, .changing:
            var parts = [leg.from.name]
            if let platform = status.platform {
                parts.append("platform \(platform)")
            }
            if (status.late >= 60) {
                parts.append("\(status.late / 60) min late")
            }
            return parts.joined(separator: ", ")
        case .riding where status.stopsLeft <= 1:
            return leg.to.name
        case .riding:
            return "Next stop \(status.nextStop ?? ""), \(status.stopsLeft) stops left"
        case .arrived:
            return "Your trip is over"
        }
    }
    private func change(to leg: LiveTripPlan.Leg, departs: Int, since: Int) -> String {
        guard !leg.isConnector else {
            return "change trains at \(leg.from.name)"
        }
        return departs - since < 60 ? "your train at \(leg.from.name) leaves now" : "wait for \((departs - since) / 60) min at \(leg.from.name)"
    }
    /// The one thing that needs an answer or to be read, if there is any.
    @ViewBuilder
    private func prompt(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> some View {
        if let problem = status.problem {
            TripPrompt(title: problem.explanation, color: .yellow) {
                Button("find another way") {
                    guard let from = self.trip.nextStation else {
                        return
                    }
                    Task {
                        await self.trip.end()
                        await self.appState.plan(from: from, to: plan.to.station)
                    }
                }.buttonStyle(TripButtonStyle(isProminent: true))
            }
        } else if (status.isUnsure == true) {
            TripPrompt(title: "Did you get on?") {
                Button("missed it") {
                    Task {
                        await self.trip.answer(isOnTrain: false)
                    }
                }.buttonStyle(TripButtonStyle())
                Button("yes") {
                    Task {
                        await self.trip.answer(isOnTrain: true)
                    }
                }.buttonStyle(TripButtonStyle(isProminent: true))
            }
        } else if let better = self.trip.better, better.legs.indices.contains(status.leg) {
            TripPrompt(title: "\(better.legs[status.leg].destination) train at \(Date(timeIntervalSince1970: TimeInterval(better.legs[status.leg].from.departs)).bayTime.filter({ $0.isNumber || $0 == ":" })) gets you to \(plan.to.name) \(self.trip.betterBy) minutes sooner") {
                Button("take it") {
                    self.trip.takeBetter()
                }.buttonStyle(TripButtonStyle(isProminent: true))
            }
        }
    }
}

/// A small, round button, such as for starting a trip.
struct TripButtonStyle: ButtonStyle {
    var isProminent = false
    var color = Color("ArrivalBlue")
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold()).lineLimit(1).fixedSize().foregroundColor(self.isProminent ? .white : self.color).padding(.horizontal, 14).padding(.vertical, 8).background(self.color.opacity(self.isProminent ? 1 : 0.15), in: Capsule()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A line that asks or says something above the trip.
private struct TripPrompt<Buttons: View>: View {
    let title: String
    var color = Color("ArrivalBlue")
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack {
            Text(self.title).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            self.buttons
        }.padding(12).background(self.color.opacity(0.15)).cornerRadius(10).padding(.top, 10)
    }
}

/// A time such as "7:30am", also once it has passed.
private struct TripTimeText: View {
    let time: String
    init(_ time: Int) {
        self.time = Date(timeIntervalSince1970: TimeInterval(time)).bayTime
    }
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            Text(self.time.filter({ $0.isNumber || $0 == ":" })).font(.headline)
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
                Section(footer: Text("Pick the train you're on or want to take. Arrival works out the rest of the way to \(self.destination.name).").foregroundColor(.gray)) {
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
            self.choices = await ActiveTrip.shared.trainsToChoose()
        }
    }
    /// For example "7:30am"
    private static func short(_ date: Date) -> String {
        return date.bayTime.lowercased().filter({ !$0.isWhitespace })
    }
    private func row(_ choice: TripChoice) -> some View {
        let run = choice.run
        let now = Int(Date.now.timeIntervalSince1970)
        let visit = run.leg.visits(train: run.train, at: now)[0]
        let time = Date(timeIntervalSince1970: TimeInterval(visit.departs)).bayTime
        let isPlanned = run.leg.trip == self.leg.trip && run.leg.day == self.leg.day
        return HStack {
            RoundedRectangle(cornerRadius: 2).fill(Color(bartColor: run.leg.color)).frame(width: 5, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(run.leg.destination).font(.headline)
                Text("Arrives at \(Self.short(choice.arrives)), \(choice.changes.isEmpty ? "direct" : "change at \(choice.changes.joined(separator: " and "))")").font(.caption)
            }
            Spacer()
            if (isPlanned) {
                Image(systemName: "checkmark").accessibilityLabel("Your trip")
            }
            Text(visit.hasLeft ? "left \(time)" : time).font(.subheadline).monospacedDigit()
        }.opacity(visit.hasLeft ? 0.6 : 1).accessibilityElement(children: .combine)
    }
}

/// One train, like `PlanRideStep`.
private struct TripLegCard: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    let isOver: Bool
    @State var expanded = false
    private var between: Range<Int> {
        return 1..<(self.leg.stops.count - 1)
    }
    private var duration: String {
        return "\(max(0, self.visits.last!.arrives - self.visits[0].departs) / 60) min"
    }
    var body: some View {
        VStack {
            HStack {
                VStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        Image(systemName: "arrow.forward.circle.fill").foregroundColor(Color(bartColor: self.leg.color)).symbolRenderingMode(self.leg.color == "FFFF33" ? .monochrome : .hierarchical).accessibilityHidden(true)
                        Text(self.leg.destination).font(.headline).lineLimit(1)
                    }
                    Text(self.leg.from.name)
                }
                Spacer()
                self.time(0)
            }.opacity(self.hasLeft(0) ? 0.5 : 1).accessibilityElement(children: .combine)
            if (self.between.isEmpty) {
                Text(self.duration).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
            } else {
                DisclosureGroup("\(self.duration), \(self.between.count) \(self.between.count == 1 ? "stop" : "stops")", isExpanded: self.$expanded) {
                    ForEach(self.between, id: \.self) {index in
                        HStack {
                            Text(self.leg.stops[index].name).font(.subheadline).strikethrough(self.visits[index].isSkipped).lineLimit(1)
                            Spacer()
                            self.time(index)
                        }.padding(.top, 4).opacity(self.hasLeft(index) ? 0.5 : 1).accessibilityElement(children: .combine).accessibilityValue(self.hasLeft(index) ? "passed" : "")
                    }
                }.padding(.bottom).padding(.top, 2).font(.subheadline)
            }
            HStack {
                Text(self.leg.to.name).font(.headline)
                Spacer()
                self.time(self.leg.stops.count - 1)
            }.accessibilityElement(children: .combine)
        }.padding(.leading, 20).padding([.vertical, .trailing]).background(Color("CardBG")).overlay(alignment: .leading) {
            Rectangle().frame(width: 10).foregroundColor(Color(bartColor: self.leg.color))
        }.overlay(RoundedRectangle(cornerRadius: 10).stroke(Color("CardBorder"), lineWidth: 3)).cornerRadius(10).opacity(self.isOver ? 0.5 : 1)
    }
    private func hasLeft(_ index: Int) -> Bool {
        // The whole card is faded once it is over
        return !self.isOver && self.visits[index].hasLeft
    }
    @ViewBuilder
    private func time(_ index: Int) -> some View {
        if (self.visits[index].isLive && !self.visits[index].hasLeft && !self.isOver) {
            LiveBadge()
        }
        TripTimeText(index == 0 ? self.visits[index].departs : self.visits[index].arrives)
    }
}

/// Something that just changed about the trip. Pops up over whatever is on screen.
struct TripMessage: View {
    @ObservedObject var trip = ActiveTrip.shared
    var body: some View {
        if let message = self.trip.message {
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
                }.foregroundColor(Color("TextColor")).padding(16).contentShape(RoundedRectangle(cornerRadius: 26)).modifier(Glass(shape: RoundedRectangle(cornerRadius: 26), isInteractive: true))
            }.buttonStyle(.plain).padding(.horizontal).accessibilityElement(children: .combine).accessibilityHint("Dismisses this").transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// The trip while the home screen is on screen. Floats at the bottom, and opens the trip again.
struct ActiveTripCard: View {
    @ObservedObject var trip = ActiveTrip.shared
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status, self.trip.isMinimized {
            Button(action: {
                withAnimation {
                    self.trip.isShowing = true
                }
            }) {
                HStack(spacing: 12) {
                    Image(systemName: self.symbol(status)).font(.headline).foregroundColor(status.problem == nil && !Self.isLight(status.color) ? .white : .black).frame(width: 40, height: 40).background(status.problem == nil ? Color(bartColor: status.color) : .yellow, in: Circle()).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(self.title(status, plan: plan)).font(.headline)
                        Text(self.detail(status, plan: plan)).font(.subheadline).opacity(0.7)
                    }.lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    if (status.phase != .arrived) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(status.phase == .riding ? "arrives" : "leaves").font(.caption).opacity(0.7)
                            // Counts down even when nothing else changes
                            TimelineView(.periodic(from: .now, by: 5)) {_ in
                                TimeDisplayText(Date(timeIntervalSince1970: TimeInterval(status.target)), mode: .timeTill, font: .title3.bold())
                            }
                        }.fixedSize()
                    }
                    Image(systemName: "chevron.up").font(.subheadline.bold()).opacity(0.5).accessibilityHidden(true)
                }.foregroundColor(Color("TextColor")).padding(.horizontal, 14).padding(.vertical, 12).contentShape(RoundedRectangle(cornerRadius: 26)).modifier(Glass(shape: RoundedRectangle(cornerRadius: 26), isInteractive: true))
            }.buttonStyle(.plain).padding(.horizontal).accessibilityElement(children: .combine).accessibilityHint("Shows your trip").transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    /// Whether black is easier to read on a line's color than white, such as on yellow.
    private static func isLight(_ color: String?) -> Bool {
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
            return status.stopsLeft <= 1 ? "Get off at the next stop" : "Get off at \(plan.legs[status.leg].to.name)"
        case .arrived:
            return "You're at \(plan.to.name)"
        }
    }
    private func detail(_ status: LiveTripStatus, plan: LiveTripPlan) -> String {
        if let problem = status.problem {
            return problem.explanation
        }
        switch status.phase {
        case .waiting, .changing:
            return "Trip to \(plan.to.name)"
        case .riding:
            return status.stopsLeft <= 1 ? plan.legs[status.leg].to.name : "\(status.stopsLeft) stops left"
        case .arrived:
            return "Your trip is over"
        }
    }
}
