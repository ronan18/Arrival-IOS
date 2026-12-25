//
//  TripMoment.swift
//  Arrival
//

import ArrivalLive
import SwiftUI

// The trip's Live Activity and the watch say the same things. ArrivalWidgets and ArrivalWatch both include this file.

/// A trip's status in words.
struct TripMoment {
    struct Leg {
        let destination: String
        let color: String?
        let from: String
        let to: String
    }
    let status: LiveTripStatus
    /// Where the trip goes.
    let destination: String
    let isStale: Bool
    private let leg: Leg?
    
    /// - Parameter planned: the train it was started with, for a status from a server that doesn't say which one it is.
    init(status: LiveTripStatus, destination: String, isStale: Bool, planned: Leg? = nil) {
        self.status = status
        self.destination = destination
        self.isStale = isStale
        // Someone can be on another train than when this started
        self.leg = status.destination.map({ Leg(destination: $0, color: status.color, from: status.from ?? "", to: status.to ?? "") }) ?? planned
    }
    /// Whether to ask if they got on.
    var isAsking: Bool {
        return self.status.isUnsure == true && self.status.problem == nil
    }
    /// Whether to offer saying that they're on the train that is about to leave.
    var isBoarding: Bool {
        return self.status.isBoarding == true && !self.isRiding && self.status.problem == nil
    }
    /// Whether the stop to get off at is next, which fills the Lock Screen with the line's color. The same rule as in the app,
    /// also when there's a problem.
    var isLit: Bool {
        return self.status.phase == .riding && self.status.stopsLeft <= 1
    }
    /// What can be read on the line's color.
    var textColor: Color {
        return self.isLit ? self.onLineColor : .white
    }
    /// Black or white, whichever is easier to see on the line's color.
    var onLineColor: Color {
        guard let value = self.leg?.color.flatMap({ UInt32($0, radix: 16) }) else {
            return .black
        }
        return 0.299 * Double(value >> 16 & 0xFF) + 0.587 * Double(value >> 8 & 0xFF) + 0.114 * Double(value & 0xFF) > 150 ? .black : .white
    }
    /// Without updates, a train that should have left by now probably has.
    var isRiding: Bool {
        return self.status.phase == .riding || (self.isStale && self.status.phase != .arrived && Date.now.timeIntervalSince1970 > Double(self.status.departs))
    }
    var symbol: String {
        if (self.status.problem != nil) {
            return "exclamationmark.triangle.fill"
        }
        switch self.status.phase {
        case .arrived:
            return "flag.checkered"
        case .changing where !self.isRiding:
            return "arrow.triangle.swap"
        default:
            return "tram.fill"
        }
    }
    var lineColor: Color {
        return Color(line: self.leg?.color)
    }
    var tint: Color {
        return self.status.problem != nil ? .yellow : self.lineColor
    }
    /// What to do, in the same words as in the app.
    var title: String {
        if (self.isLit) {
            if (self.status.isRough) {
                // Nobody should get off without looking
                return self.status.isArriving == true ? "\(self.place) should be soon" : "Your stop is coming up"
            }
            return self.status.isArriving == true ? "Arriving, get off here" : "Get off at the next stop"
        }
        return self.lead == "Change to" ? "Change to the \(self.place)" : "\(self.lead) \(self.place)"
    }
    /// What to do, without where.
    var lead: String {
        return self.status.phase == .arrived ? "You're at" : self.isRiding ? (self.isLit && self.status.isArriving == true && !self.status.isRough ? "Arriving at" : self.status.stopsLeft <= 1 ? "Next stop" : "Get off at") : self.status.phase == .changing ? "Change to" : "Take the"
    }
    var place: String {
        if (self.status.phase == .arrived) {
            return self.destination
        }
        return self.isRiding ? self.leg?.to ?? "" : "\(self.leg?.destination ?? "") train"
    }
    var detail: String {
        switch self.status.problem {
        case .canceled:
            return "This train was canceled"
        case .skipped:
            return "Skipping a stop you need"
        case .missed:
            return "You may miss your next train"
        case nil:
            break
        }
        if (self.isStale && self.status.phase != .arrived) {
            return "Open Arrival for the latest times"
        }
        switch self.status.phase {
        case .waiting, .changing:
            var parts = [self.leg?.from ?? ""]
            if let place = self.status.connection?.place ?? self.status.platform.map({ "platform \($0)" }) {
                parts.append(place)
            }
            return parts.joined(separator: ", ")
        case .riding:
            guard self.status.stopsLeft <= 1 else {
                return self.status.isRough ? "About \(self.status.stopsLeft) stops, this is an estimate" : "\(self.status.stopsLeft) stops, next is \(self.status.nextStop ?? "")"
            }
            guard !self.status.isRough else {
                return "This is an estimate, watch for \(self.leg?.to ?? "your stop")"
            }
            // Where to go once they're off
            let next: [String?] = self.status.connection.map({ $0.isTight ? ["change quickly", $0.place] : ["then change", $0.place] }) ?? []
            return ([self.leg?.to] + next).compactMap({ $0 }).joined(separator: ", ")
        case .arrived:
            return "Your trip is over"
        }
    }
    /// How many minutes late what the countdown is to is. Old news and trains that won't come aren't just late.
    var late: Int? {
        return self.isStale || self.status.problem != nil || self.status.phase == .arrived ? nil : LateMinutes.of(self.status.late)
    }
    /// How many minutes late the trip is over.
    var finishesLate: Int? {
        return self.isStale || self.status.problem != nil ? nil : LateMinutes.of(self.status.finishesLate)
    }
    /// For a time, red if it's late. That can't be read on every line's color, which only the Lock Screen is filled with.
    func timeColor(late: Int?, isOnLine: Bool) -> Color {
        return self.isLit && isOnLine ? self.textColor : late == nil ? .white : LateMinutes.color
    }
    /// What the countdown is to.
    var target: Int? {
        return self.status.phase == .arrived ? nil : self.isRiding ? self.status.arrives : self.status.departs
    }
    var caption: String {
        let isNow = Double(self.target ?? 0) - Date.now.timeIntervalSince1970 < 60
        return (self.isRiding ? "arrives" : "leaves") + (isNow ? "" : " in")
    }
}
