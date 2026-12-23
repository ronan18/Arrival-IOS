//
//  TripScreen.swift
//  Arrival
//

import ArrivalCore
import ArrivalLive
import SwiftUI

/// The trip someone is on, which takes the place of the home screen until they put it away or it is over.
struct TripScreen: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var trip = ActiveTrip.shared
    @State var confirmEnd = false
    
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status {
            VStack(spacing: 0) {
                self.header(plan, status)
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        TripStatusCard(plan: plan, status: status)
                        if let problem = status.problem {
                            self.problemCard(problem, plan: plan)
                        }
                        ForEach(plan.legs.indices, id: \.self) {index in
                            if (index > 0) {
                                Text("\(Image(systemName: "arrow.triangle.swap")) change trains at \(plan.legs[index].from.name)").font(.subheadline).frame(maxWidth: .infinity)
                            }
                            TripLegCard(leg: plan.legs[index], visits: self.trip.visits(leg: index), isOver: index < status.leg || status.phase == .arrived)
                        }
                        Text("\(Image(systemName: "flag.checkered")) arrive at \(plan.to.name)").font(.subheadline).frame(maxWidth: .infinity)
                        if (status.phase != .arrived) {
                            Button(role: .destructive, action: {
                                self.confirmEnd = true
                            }) {
                                Text("end trip").frame(maxWidth: .infinity)
                            }.buttonStyle(.bordered).confirmationDialog("End this trip?", isPresented: self.$confirmEnd, titleVisibility: .visible) {
                                Button("End trip", role: .destructive) {
                                    Task {
                                        await self.trip.end()
                                    }
                                }
                            }
                        }
                    }.padding()
                }
            }.background(Color(.systemBackground)).foregroundColor(Color("TextColor"))
        }
    }
    private func header(_ plan: LiveTripPlan, _ status: LiveTripStatus) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("Trip to").font(.caption)
                Text(plan.to.name).font(.title2).fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(status.phase == .arrived ? "arrived" : "arrives").font(.caption)
                Text(Date(timeIntervalSince1970: TimeInterval(status.finishes)).bayTime).font(.headline).monospacedDigit()
            }
            Button(action: {
                withAnimation {
                    self.trip.isShowing = false
                }
            }) {
                Image(systemName: "chevron.down.circle.fill").font(.title2).symbolRenderingMode(.hierarchical)
            }.accessibilityLabel("Hide trip").padding(.leading, 5)
        }.foregroundColor(.white).padding().background(LinearGradient(gradient: Gradient(colors: [Color("ArrivalBlue"), Color("ArrivalBlue"), Color("arrivalBlueBGDark")]), startPoint: .topLeading, endPoint: .bottomTrailing))
    }
    private func problemCard(_ problem: LiveTripStatus.Problem, plan: LiveTripPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(problem.explanation, systemImage: "exclamationmark.triangle.fill").font(.headline)
            Button(action: {
                guard let from = self.trip.nextStation else {
                    return
                }
                Task {
                    await self.trip.end()
                    await self.appState.plan(from: from, to: plan.to.station)
                }
            }) {
                Text("find another way").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
        }.padding().frame(maxWidth: .infinity, alignment: .leading).background(Color.yellow.opacity(0.25)).cornerRadius(10)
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

/// What to do now, and how long there is.
private struct TripStatusCard: View {
    let plan: LiveTripPlan
    let status: LiveTripStatus
    
    private var leg: LiveTripPlan.Leg {
        return self.plan.legs[self.status.leg]
    }
    private var title: String {
        switch self.status.phase {
        case .waiting:
            return "Take the \(self.leg.destination) train"
        case .changing:
            return "Change to the \(self.leg.destination) train"
        case .riding:
            return "Get off at \(self.leg.to.name)"
        case .arrived:
            return "You're at \(self.plan.to.name)"
        }
    }
    private var detail: String {
        switch self.status.phase {
        case .waiting, .changing:
            return ([self.leg.from.name] + (self.status.platform.map({ ["platform \($0)"] }) ?? [])).joined(separator: ", ")
        case .riding where self.status.stopsLeft <= 1:
            return "This is the next stop"
        case .riding:
            return "Next stop \(self.status.nextStop ?? ""), \(self.status.stopsLeft) stops left"
        case .arrived:
            return "Your trip is over"
        }
    }
    private var target: Date {
        return Date(timeIntervalSince1970: TimeInterval(self.status.phase == .riding ? self.status.arrives : self.status.departs))
    }
    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(self.title).font(.title3).bold()
                Text(self.detail).font(.subheadline)
                if (self.status.phase != .arrived && self.status.late >= 60) {
                    Text("\(self.status.late / 60) min late").font(.subheadline).bold().foregroundColor(.orange)
                }
            }
            Spacer()
            if (self.status.phase == .arrived) {
                Button("done") {
                    Task {
                        await ActiveTrip.shared.end()
                    }
                }.buttonStyle(.borderedProminent)
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    HStack(spacing: 0) {
                        Text(self.status.phase == .riding ? "arrives " : "leaves ").font(.caption)
                        if (self.status.isLive) {
                            LiveBadge()
                        }
                    }
                    // Counts down even when nothing else changes
                    TimelineView(.periodic(from: .now, by: 5)) {_ in
                        TimeDisplayText(self.target, mode: .timeTill, font: .title)
                    }
                }
            }
        }.padding().padding(.leading, 10).background(Color("CardBG")).overlay(alignment: .leading) {
            Rectangle().frame(width: 10).foregroundColor(Color(bartColor: self.leg.color))
        }.overlay(RoundedRectangle(cornerRadius: 10).stroke(Color("CardBorder"), lineWidth: 3)).cornerRadius(10).accessibilityElement(children: .contain)
    }
}

/// A train's stops, with the ones that are behind it faded.
private struct TripLegCard: View {
    let leg: LiveTripPlan.Leg
    let visits: [LiveTripPlan.Visit]
    let isOver: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(self.leg.destination).font(.headline).padding(.bottom, 8)
            ForEach(Array(zip(self.leg.stops, self.visits).enumerated()), id: \.offset) {index, item in
                let (stop, visit) = item
                let isEnd = index == 0 || index == self.leg.stops.count - 1
                let hasLeft = self.isOver || visit.hasLeft
                HStack {
                    Image(systemName: hasLeft ? "checkmark.circle.fill" : isEnd ? "circle.inset.filled" : "circle").font(.caption).foregroundColor(Color(bartColor: self.leg.color)).accessibilityHidden(true)
                    Text(stop.name).font(isEnd ? .subheadline.bold() : .subheadline).strikethrough(visit.isSkipped).lineLimit(1)
                    Spacer()
                    if (visit.isLive && !hasLeft) {
                        LiveBadge()
                    }
                    Text(Date(timeIntervalSince1970: TimeInterval(index == 0 ? visit.departs : visit.arrives)).bayTime).font(.subheadline).monospacedDigit()
                }.padding(.vertical, 5).opacity(hasLeft ? 0.5 : 1).accessibilityElement(children: .combine).accessibilityValue(hasLeft ? "passed" : "")
            }
        }.padding().padding(.leading, 10).background(Color("CardBG")).overlay(alignment: .leading) {
            Rectangle().frame(width: 10).foregroundColor(Color(bartColor: self.leg.color))
        }.overlay(RoundedRectangle(cornerRadius: 10).stroke(Color("CardBorder"), lineWidth: 3)).cornerRadius(10)
    }
}

/// Goes back to the trip from the home screen.
struct ActiveTripBar: View {
    @ObservedObject var trip = ActiveTrip.shared
    var body: some View {
        if let plan = self.trip.plan, let status = self.trip.status, !self.trip.isShowing {
            Button(action: {
                withAnimation {
                    self.trip.isShowing = true
                }
            }) {
                HStack {
                    Image(systemName: status.problem == nil ? "tram.fill" : "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text("Trip to \(plan.to.name)").font(.headline).lineLimit(1)
                    Spacer()
                    Text(status.phase == .arrived ? "arrived" : "arrives \(Date(timeIntervalSince1970: TimeInterval(status.finishes)).bayTime)").font(.subheadline).monospacedDigit().lineLimit(1)
                    Image(systemName: "chevron.up").font(.caption).accessibilityHidden(true)
                }.foregroundColor(.white).padding(.horizontal).padding(.vertical, 10).background(Color("ArrivalBlue"))
            }.accessibilityHint("Shows your trip")
        }
    }
}
