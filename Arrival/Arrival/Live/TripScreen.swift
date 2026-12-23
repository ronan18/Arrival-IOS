//
//  TripScreen.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import SwiftUI

/// The trip someone is on, which takes the place of the home screen until they put it away or it is over.
///
/// It is one list of steps. The step to do now is opened up and says everything about it, what is done shrinks to a line,
/// and what comes later stays short. Nothing is said twice.
struct TripScreen: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var trip = ActiveTrip.shared
    @State var confirmEnd = false
    @State var isChoosing = false
    
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status {
            VStack(spacing: 0) {
                self.header(plan, status)
                Divider()
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(plan.legs.indices, id: \.self) {index in
                            let leg = plan.legs[index]
                            let visits = self.trip.visits(leg: index)
                            if (index < status.leg || status.phase == .arrived) {
                                TripDoneStep(leg: leg, visits: visits)
                            } else if (index == status.leg) {
                                TripCurrentStep(plan: plan, status: status, visits: visits) {
                                    self.isChoosing = true
                                }
                            } else {
                                if let connection = self.trip.connection(after: index - 1) {
                                    TripChangeText(leg: leg, connection: connection, backup: self.trip.backup)
                                }
                                TripLaterStep(leg: leg, visits: visits)
                            }
                        }
                        if (status.phase == .arrived) {
                            Text("You're at \(plan.to.name)").font(.title2).bold().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).accessibilityAddTraits(.isHeader)
                        }
                        self.endButton(status).padding(.top, 12)
                    }.padding()
                }
            }.background(Color(.systemBackground)).foregroundColor(Color("TextColor")).sheet(isPresented: self.$isChoosing) {
                TripTrainChooser(leg: plan.legs[status.leg], destination: plan.to)
            }
        }
    }
    /// Where this goes, and when it gets there.
    private func header(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: {
                withAnimation {
                    self.trip.isShowing = false
                }
            }) {
                Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).contentShape(Circle()).modifier(Glass(shape: Circle(), isInteractive: true))
            }.buttonStyle(.plain).accessibilityLabel("Hide trip")
            VStack(alignment: .leading, spacing: 0) {
                Text(plan.to.name).font(.headline).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(status.phase == .arrived ? "arrived" : "arrives").font(.subheadline)
                    TripTimeText(status.finishes, font: .subheadline.bold())
                }.accessibilityElement(children: .combine)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.top, 4).padding(.bottom, 12)
    }
    @ViewBuilder
    private func endButton(_ status: LiveTripStatus) -> some View {
        if (status.phase == .arrived) {
            Button(action: {
                Task {
                    await self.trip.end()
                }
            }) {
                Text("done").font(.headline).foregroundColor(.white).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule).tint(Color("ArrivalBlue"))
        } else {
            Button(action: {
                self.confirmEnd = true
            }) {
                Text("end trip").font(.subheadline.bold()).foregroundColor(.red).padding(.horizontal, 24).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).confirmationDialog("End this trip?", isPresented: self.$confirmEnd, titleVisibility: .visible) {
                Button("End trip", role: .destructive) {
                    Task {
                        await self.trip.end()
                    }
                }
            }
        }
    }
}

/// What there is between two trains: how long, and where to go. Stands out when there's hardly any time, so that someone knows
/// before they get off.
private struct TripChangeText: View {
    let leg: LiveTripPlan.Leg
    let connection: LiveTripStatus.Connection
    let backup: ActiveTrip.Backup?
    private var text: String {
        let station = self.leg.from.name
        let time: String
        if (self.leg.isConnector || self.connection.departs < self.connection.arrives) {
            time = "change trains at \(station)"
        } else if (self.connection.isTight) {
            time = self.connection.minutes < 1 ? "less than a minute to change at \(station)" : "only \(self.connection.minutes) min to change at \(station)"
        } else {
            time = "wait for \(self.connection.minutes) min at \(station)"
        }
        return [time, self.connection.place].compactMap({ $0 }).joined(separator: ", ")
    }
    var body: some View {
        VStack(spacing: 2) {
            if (self.connection.isTight) {
                (Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundColor(.orange) + Text(" \(self.text)")).font(.subheadline.bold())
                if let backup = self.backup, backup.trip == self.leg.trip {
                    Text(backup.text).font(.subheadline)
                }
            } else {
                Text(self.text).font(.subheadline)
            }
        }.multilineTextAlignment(.center).accessibilityElement(children: .combine)
    }
}

extension ActiveTrip.Backup {
    /// For example "next one at 8:37am, arrives 9:02am"
    var text: String {
        func short(_ date: Date) -> String {
            return date.bayTime.lowercased().filter({ !$0.isWhitespace })
        }
        return "next one at \(short(self.departs)), arrives \(short(self.arrives))"
    }
}

/// The card around a train's step, with its line's color down the side like in the trip's details.
private struct TripStepCard: ViewModifier {
    let color: Color
    /// Whether the whole card has the line's color.
    var isLit = false
    /// Whether this is what to do now, which gets its line's color all the way around.
    var isCurrent = false
    func body(content: Content) -> some View {
        content.padding(.leading, 20).padding([.vertical, .trailing]).card(self.isLit ? self.color : Color("CardBG"), line: self.isLit ? nil : self.color).overlay {
            if (self.isCurrent) {
                ArrivalShape.card.strokeBorder(self.color, lineWidth: 3)
            }
        }
    }
}

/// A train that someone is done with.
private struct TripDoneStep: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle").foregroundColor(Color(bartColor: self.leg.color)).accessibilityLabel("done")
            Text("\(self.leg.from.name) to \(self.leg.to.name)").font(.subheadline).lineLimit(1)
            Spacer()
            TripTimeText(self.visits.last!.arrives, font: .subheadline)
        }.padding(.horizontal, 4).opacity(0.6).accessibilityElement(children: .combine)
    }
}

/// A train to change to later on. Its stops are there to look at, but don't take up space until then.
private struct TripLaterStep: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    @State var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    TripTrainName(leg: self.leg)
                    Text("\(self.leg.from.name) to \(self.leg.to.name)").font(.subheadline)
                }
                Spacer()
                TripStopTime(visit: self.visits[0], time: self.visits[0].departs)
            }.accessibilityElement(children: .combine)
            DisclosureGroup(TripWords.ride(self.visits), isExpanded: self.$expanded) {
                ForEach(1..<self.leg.stops.count, id: \.self) {index in
                    let font: Font = index == self.leg.stops.count - 1 ? .headline : .subheadline
                    HStack {
                        Text(self.leg.stops[index].name).font(font).strikethrough(self.visits[index].isSkipped).lineLimit(1)
                        Spacer()
                        TripStopTime(visit: self.visits[index], time: self.visits[index].arrives, font: font)
                    }.padding(.top, 8).accessibilityElement(children: .combine)
                }
            }.font(.subheadline)
        }.modifier(TripStepCard(color: Color(bartColor: self.leg.color)))
    }
}

/// What to do now, and everything there is to say or ask about it.
private struct TripCurrentStep: View {
    let plan: LiveTripPlan
    let status: LiveTripStatus
    let visits: [LiveTripPlan.Visit]
    let choose: () -> Void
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
                        Text(self.step).font(.title.weight(.heavy)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        Text(self.detail(at: now)).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                        if let backup = self.trip.backup, !self.isRiding, backup.trip == self.leg.trip {
                            Text(backup.text).font(.subheadline)
                        }
                    }
                    self.question(at: now)
                }
            }
            Button(action: self.choose) {
                Label(self.isRiding ? "I'm on a different train" : "take a different train", systemImage: "arrow.left.arrow.right").font(.subheadline.bold()).foregroundColor(self.isNextStop ? self.textColor : .accentColor).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Rectangle().fill(self.textColor.opacity(0.15)).frame(height: 1).padding(.bottom, 10)
            self.stops
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundColor(self.textColor).modifier(TripStepCard(color: self.lineColor, isLit: self.isNextStop, isCurrent: true))
    }
    private var step: String {
        switch self.status.phase {
        case .waiting:
            return "Take the \(self.leg.destination) train"
        case .changing:
            return "Change to the \(self.leg.destination) train"
        case .riding, .arrived:
            return self.isNextStop ? "Get off at the next stop" : "Get off at \(self.leg.to.name)"
        }
    }
    private func detail(at now: Int) -> String {
        let minutes = (self.status.target - now) / 60
        guard !self.isRiding else {
            return "\(self.isNextStop ? self.leg.to.name : "\(self.status.stopsLeft) stops"), \(minutes < 1 ? "arriving now" : "\(minutes) min")"
        }
        var parts: [String] = []
        if let place = self.status.connection?.place ?? self.status.platform.map({ "platform \($0)" }) {
            parts.append(place)
        }
        // Hundreds of minutes are harder to read than the time, which is right below this
        if (minutes < 100) {
            parts.append(minutes < 1 ? "leaves now" : "leaves in \(minutes) min")
        }
        if (self.status.late >= 60) {
            parts.append("\(self.status.late / 60) min late")
        }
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
            TripStopTime(visit: visit, time: index == 0 ? visit.departs : visit.arrives, font: isEnd || isCurrent ? .headline : .subheadline)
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
private struct TripTrainName: View {
    let leg: LiveTripPlan.Leg
    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "arrow.forward.circle.fill").foregroundColor(Color(bartColor: self.leg.color)).symbolRenderingMode(self.leg.color == "FFFF33" ? .monochrome : .hierarchical).accessibilityHidden(true)
            Text(self.leg.destination).font(.headline).lineLimit(1)
        }
    }
}

/// When a train is at a stop, and whether BART says so.
private struct TripStopTime: View {
    let visit: LiveTripPlan.Visit
    let time: Int
    var font: Font = .headline
    var body: some View {
        HStack {
            if (self.visit.isLive && !self.visit.hasLeft) {
                LiveBadge()
            }
            TripTimeText(self.time, font: self.font)
        }
    }
}

private enum TripWords {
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

/// The trip while the home screen is on screen. Floats at the bottom, and opens the trip again.
struct ActiveTripCard: View {
    @ObservedObject var trip = ActiveTrip.shared
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status, self.trip.isMinimized {
            let isLit = status.phase == .riding && status.stopsLeft <= 1
            let lineColor = Color(bartColor: status.color), onLine: Color = Self.isLight(status.color) ? .black : .white
            Button(action: {
                withAnimation {
                    self.trip.isShowing = true
                }
            }) {
                HStack(spacing: 12) {
                    Image(systemName: self.symbol(status)).font(.headline).foregroundColor(isLit ? lineColor : status.problem == nil ? onLine : .black).frame(width: 40, height: 40).background(isLit ? onLine : status.problem == nil ? lineColor : .yellow, in: Circle()).accessibilityHidden(true)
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
                }.foregroundColor(isLit ? onLine : Color("TextColor")).padding(.horizontal, 14).padding(.vertical, 12).contentShape(ArrivalShape.floating).background(isLit ? lineColor : .clear, in: ArrivalShape.floating).modifier(Glass(shape: ArrivalShape.floating, isInteractive: true))
            }.buttonStyle(.plain).padding(.horizontal).accessibilityElement(children: .combine).accessibilityHint("Shows your trip").transition(.move(edge: .bottom).combined(with: .opacity))
        }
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
