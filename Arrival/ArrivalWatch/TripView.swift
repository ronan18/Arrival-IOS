//
//  TripView.swift
//  ArrivalWatch
//

import ArrivalLive
import SwiftUI

/// What to do next on the trip. Made to fit on the screen without scrolling, so that a look at the wrist is enough.
struct TripView: View {
    let trip: WatchTrip
    var body: some View {
        Ticking {date in
            TripMomentView(trip: self.trip, status: self.trip.status(at: Int(date.timeIntervalSince1970)), date: date)
        }
    }
}

private struct TripMomentView: View {
    let trip: WatchTrip
    let status: LiveTripStatus
    let date: Date
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var isDimmed
    
    private var moment: TripMoment {
        // How old it is has a line of its own here
        return TripMoment(status: self.status, destination: self.trip.plan.to.name, isStale: false)
    }
    /// Whether what to do stands out on the line's color.
    private var isFilled: Bool {
        return self.moment.isLit && !self.isDimmed
    }
    private var hasButtons: Bool {
        return self.model.isAnswering || self.moment.isAsking || self.moment.isBoarding || self.status.phase == .arrived
    }
    
    var body: some View {
        GeometryReader {screen in
            // Only scrolls with large text, or when there is news
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    self.instruction
                    Spacer(minLength: 0)
                    self.bar
                    if (self.hasButtons) {
                        self.buttons
                    }
                    if let notice = self.model.notice, self.status.phase != .arrived {
                        WatchNews(notice: notice) {
                            self.model.dismissNotice()
                        }
                    } else if (!self.hasButtons) {
                        self.destination
                    }
                }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: screen.size.height, alignment: .topLeading)
            }.scrollBounceBehavior(.basedOnSize)
        }.toolbar {
            // A title would be below the clock, where there isn't any room for it
            ToolbarItem(placement: .topBarLeading) {
                WatchCorner(text: self.lead, color: self.moment.tint).accessibilityHidden(true)
            }
        }.containerBackground(self.moment.lineColor.opacity(self.isDimmed ? 0 : 0.3).gradient, for: .tabView)
    }
    /// Next to the clock, so it has to be short.
    private var lead: String {
        switch self.moment.lead {
        case "Change to":
            return "Change"
        case "Arriving at":
            return "Get off"
        default:
            return self.moment.lead
        }
    }
    private var instruction: some View {
        VStack(alignment: .leading, spacing: 0) {
            if (self.moment.isAsking) {
                // On one line, to have room for the question
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        self.place(self.moment.place).lineLimit(1)
                        Text(self.moment.place).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    self.minutes(.title2)
                }
            } else {
                // Without "train" there is more room for the name
                ViewThatFits(in: .horizontal) {
                    self.place(self.moment.place).lineLimit(1)
                    self.place(self.moment.place.hasSuffix(" train") ? String(self.moment.place.dropLast(6)) : self.moment.place).lineLimit(1)
                    // Such as "Pittsburg / Bay Point". A second line would leave no room for how far they are
                    Text(self.moment.place).font(.headline).lineLimit(1)
                    Text(self.moment.place).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                }.fixedSize(horizontal: false, vertical: true)
                if (self.status.phase != .arrived) {
                    HStack(alignment: .lastTextBaseline, spacing: 5) {
                        self.minutes(self.hasButtons || self.moment.isLit ? .title : .largeTitle)
                        if (self.status.phase == .riding && !self.moment.isLit) {
                            Spacer(minLength: 0)
                            Text(self.status.stopsLeft == 1 ? "1 stop" : "\(self.status.stopsLeft) stops").font(.headline).foregroundStyle(.white.opacity(0.75)).fixedSize()
                        }
                    }
                }
            }
            if (!self.moment.isAsking && !self.moment.isLit) {
                Text(self.detail).font(.caption2).lineLimit(self.status.problem == nil ? 1 : nil).minimumScaleFactor(0.7).foregroundStyle(self.status.problem == nil ? AnyShapeStyle.quiet : AnyShapeStyle.white).fixedSize(horizontal: false, vertical: true)
            } else if (self.moment.isLit && !self.moment.isAsking), let after = self.after {
                ViewThatFits(in: .horizontal) {
                    Text("Then \(after)").lineLimit(1)
                    Text(after.prefix(1).uppercased() + after.dropFirst()).lineLimit(1).minimumScaleFactor(0.7)
                }.font(.caption2).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(self.isFilled ? self.moment.onLineColor : .white).padding(.horizontal, self.moment.isLit ? 10 : 0).padding(.vertical, self.moment.isLit ? (self.moment.isAsking ? 5 : 6) : 0).background {
            if (self.moment.isLit) {
                // The same shape while the wrist is down, but not as bright
                RoundedRectangle(cornerRadius: 16).fill(self.moment.lineColor.opacity(self.isDimmed ? 0.2 : 1))
            }
        }.padding(.horizontal, self.moment.isLit ? -4 : 0).accessibilityElement(children: .ignore).accessibilityLabel(self.spoken).accessibilityAddTraits(.isHeader)
    }
    private func minutes(_ size: Font.TextStyle) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 5) {
            WatchMinutes(time: self.status.target, date: self.date, font: .system(size, design: .rounded, weight: .bold))
            if let late = self.moment.late {
                LateMinutes(minutes: late)
            }
        }.foregroundStyle(self.isFilled ? self.moment.onLineColor : self.moment.late == nil ? .white : LateMinutes.color)
    }
    private func place(_ text: String) -> some View {
        return Text(text).font(.title3.weight(.bold))
    }
    private var detail: String {
        if (self.status.problem != nil) {
            return "\(self.moment.detail). Find another way on your iPhone."
        }
        // The number of stops is already above this
        if (self.status.phase == .riding) {
            return "Next is \(self.status.nextStop ?? "")"
        }
        return self.moment.detail
    }
    /// Where to go once they're off.
    private var after: String? {
        return self.status.connection.map({connection in
            return [connection.isTight ? "change quickly" : "change", connection.place].compactMap({ $0 }).joined(separator: ", ")
        })
    }
    private var spoken: String {
        var words = [self.moment.title]
        if (self.status.phase != .arrived) {
            words.append(WatchWords.until(self.status.target, at: self.date))
        }
        if let late = self.moment.late {
            words.append("\(late) min late")
        }
        words.append(self.status.phase == .riding && !self.moment.isLit ? "\(self.status.stopsLeft) stops" : "")
        words.append(self.moment.isLit ? self.after.map({ "then \($0)" }) ?? "" : self.detail)
        return words.filter({ !$0.isEmpty }).joined(separator: ", ")
    }
    @ViewBuilder
    private var buttons: some View {
        if (self.model.isAnswering) {
            HStack {
                ProgressView().frame(width: 24)
                Text("Finding the next train").font(.footnote)
            }
        } else if (self.status.phase == .arrived) {
            Button("Done") {
                self.model.end()
            }.buttonStyle(.borderedProminent)
        } else if (self.moment.isAsking) {
            VStack(alignment: .leading, spacing: 4) {
                Text(self.model.needsPhone ? "Your iPhone has to be close by to find the next train." : "Did you get on?").font(.footnote.bold()).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Yes") {
                        self.model.answer(isOnTrain: true)
                    }
                    Button("Missed") {
                        self.model.answer(isOnTrain: false)
                    }.accessibilityLabel("Missed it")
                }.lineLimit(1).minimumScaleFactor(0.8)
            }
        } else {
            Button(action: {
                self.model.answer(isOnTrain: true)
            }) {
                Text("I'm on").bold().foregroundStyle(self.moment.onLineColor)
            }.buttonStyle(.borderedProminent).tint(self.moment.lineColor)
        }
    }
    /// How far along the whole trip is, like in the app. Always there, also while waiting and with buttons.
    private var bar: some View {
        let now = Int(self.date.timeIntervalSince1970)
        let trains = self.trip.plan.legs.indices.compactMap({index -> TripProgressBar.Part? in
            let visits = self.trip.plan.visits(leg: index, train: self.trip.trains.indices.contains(index) ? self.trip.trains[index] : nil, at: now)
            guard let first = visits.first, let last = visits.last else {
                return nil
            }
            return .init(color: Color(line: self.trip.plan.legs[index].color), starts: Double(first.departs), ends: Double(last.arrives))
        })
        return TripProgressBar(parts: TripProgressBar.Part.filling(trains, since: Double(self.trip.id)), now: self.status.phase == .arrived ? .infinity : Double(now), isOnWatch: true)
    }
    /// Where the trip goes, and when they get there.
    private var destination: some View {
        VStack(alignment: .leading, spacing: 4) {
            if (self.moment.isLit || self.moment.place == self.trip.plan.to.name) {
                // On one line next to the card, and without the name if that is already above this
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(self.moment.place == self.trip.plan.to.name ? "Arrive" : self.trip.plan.to.name).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    self.finish
                }.font(.footnote)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text(self.trip.plan.to.name).lineLimit(1)
                        Spacer(minLength: 0)
                        self.finish
                    }
                    // Such as "Downtown Berkeley" on the smallest watches
                    VStack(alignment: .leading, spacing: 0) {
                        Text(self.trip.plan.to.name).lineLimit(1).minimumScaleFactor(0.9)
                        self.finish
                    }
                }.font(.footnote)
            }
            if let age = WatchWords.age(self.model.tripUpdated, at: self.date) {
                Text(age).font(.footnote).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
    private var finish: some View {
        HStack(alignment: .lastTextBaseline, spacing: 3) {
            Text(WatchWords.clock(self.status.finishes)).bold().monospacedDigit()
            if let late = self.moment.finishesLate {
                Text("(+\(late))").bold().accessibilityLabel("\(late) min late")
            }
            if (self.status.isLive) {
                Image(systemName: "wifi").imageScale(.small).foregroundStyle(.secondary).accessibilityLabel("live")
            }
        }.foregroundStyle(self.moment.finishesLate == nil ? .white : LateMinutes.color).fixedSize()
    }
}

private extension AnyShapeStyle {
    static let quiet = AnyShapeStyle(.white.opacity(0.75))
    static let white = AnyShapeStyle(.white)
}

/// What the phone found out, such as that the next train is another one now. Not in yellow, because that is also a line.
private struct WatchNews: View {
    let notice: WatchNotice
    let dismiss: () -> ()
    var body: some View {
        Button(action: self.dismiss) {
            VStack(alignment: .leading, spacing: 1) {
                Label(self.notice.title, systemImage: "exclamationmark.circle.fill").font(.footnote.bold())
                Text(self.notice.body).font(.footnote)
            }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 14)).accessibilityHint("Dismisses this")
    }
}

/// What a page is about, across from the clock.
struct WatchCorner: View {
    let text: String
    let color: Color
    var body: some View {
        // The system centers it in whatever space it takes
        Text(self.text).font(.headline).foregroundStyle(self.color).lineLimit(1).minimumScaleFactor(0.8).frame(width: 88, alignment: .leading)
    }
}

/// The minutes, with a small "min", because the number is what matters.
struct WatchMinutes: View {
    let time: Int
    let date: Date
    let font: Font
    var body: some View {
        let words = WatchWords.until(self.time, at: self.date)
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(words.hasSuffix(" min") ? String(words.dropLast(4)) : words).font(self.font).monospacedDigit()
            if (words.hasSuffix(" min")) {
                Text("min").font(.footnote.bold())
            }
        }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(words)
    }
}
