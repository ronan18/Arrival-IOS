//
//  TimeDisplayText.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import SwiftUI

extension TimeZone {
    /// BART's own time, which is what every time in the app is shown in.
    static let bayArea = TimeZone(identifier: "America/Los_Angeles")!
}
extension Date {
    private func bayFormat(_ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = .bayArea
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: self)
    }
    /// For example "Thu, Dec 24"
    var bayDay: String {
        return self.bayFormat("EEEMMMd")
    }
    /// For example "Dec 24"
    var bayShortDay: String {
        return self.bayFormat("MMMd")
    }
    /// For example "Dec 24, 2026"
    var bayFullDay: String {
        return self.bayFormat("yMMMd")
    }
    /// For example "Dec 24, 8:05 AM"
    var bayDayAndTime: String {
        return self.bayFormat("MMMdjm")
    }
    /// For example "8:05 AM"
    var bayTime: String {
        return self.bayFormat("jm")
    }
    /// For example "8:05am"
    var bayShortTime: String {
        let time = self.bayTime
        return time.dropLast(3) + time.suffix(2).lowercased()
    }
    var isTodayInBayArea: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .bayArea
        return calendar.isDateInToday(self)
    }
}

/// How late something is, as it goes after a time.
enum Lateness {
    /// BART's own timetable is about a minute later than the published one, and trains usually leave a bit after that. So
    /// one or two minutes aren't late yet.
    static let least: TimeInterval = 3 * 60
    /// Whole minutes. Nil if it isn't late enough to show.
    static func minutes(_ delay: TimeInterval?) -> Int? {
        return delay.flatMap({ $0 >= Self.least ? Int($0 / 60) : nil })
    }
    /// Brighter in the dark, to be easy to read on both.
    static let color = Color(uiColor: UIColor(dynamicProvider: { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.42, blue: 0.38, alpha: 1) : UIColor(red: 0.84, green: 0.1, blue: 0.1, alpha: 1) }))
}
extension View {
    /// Puts how many minutes late it is after a time, such as "(+6)", and makes it red.
    /// - Parameter color: something else than red, where that can't be read.
    /// - Parameter scheduled: when it should have been, to show that crossed out instead of the minutes.
    /// - Parameter onTap: for a tap on only the minutes or the scheduled time.
    func late(_ delay: TimeInterval?, color: Color? = nil, scheduled: Date? = nil, onTap: (() -> Void)? = nil) -> some View {
        self.modifier(LateTime(minutes: Lateness.minutes(delay), color: color ?? Lateness.color, scheduled: scheduled, onTap: onTap))
    }
    /// Makes small text easier to tap, without taking up more room.
    func tapTarget(_ action: @escaping () -> Void) -> some View {
        self.padding(.vertical, 8).contentShape(Rectangle()).onTapGesture(perform: action).accessibilityAddTraits(.isButton).padding(.vertical, -8)
    }
}
private struct LateTime: ViewModifier {
    let minutes: Int?
    let color: Color
    let scheduled: Date?
    let onTap: (() -> Void)?
    func body(content: Content) -> some View {
        if let minutes = self.minutes {
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                content
                if let onTap = self.onTap {
                    self.lateness(minutes).tapTarget(onTap)
                } else {
                    self.lateness(minutes)
                }
            }.foregroundColor(self.color).lineLimit(1).fixedSize()
        } else {
            content
        }
    }
    @ViewBuilder private func lateness(_ minutes: Int) -> some View {
        if let scheduled = self.scheduled {
            Text(scheduled.bayShortTime).font(.caption).strikethrough().foregroundColor(.secondary).accessibilityLabel("\(minutes) min late, scheduled for \(scheduled.bayTime)")
        } else {
            Text("(+\(minutes))").font(.caption.bold()).accessibilityLabel("\(minutes) min late")
        }
    }
}

public struct TimeDisplayText: View {
    let font: Font
    let timeText: String
    let timeUnit: String
    public init(_ date: Date, mode: TimeDisplayType, font: Font = .headline) {
        self.font = font
        let timeInterval = date.timeIntervalSinceNow
        
        // Far away, such as the first train of the morning, a time is easier to read than hundreds of minutes
        switch (timeInterval >= 100 * 60 ? .etd : mode) {
        case .timeTill:
            if (timeInterval < 60) {
                self.timeText = "now"
                self.timeUnit = ""
                return
            } else {
                let formatter = DateComponentsFormatter()
                formatter.allowedUnits = [.minute]
                formatter.unitsStyle = .abbreviated
                formatter.maximumUnitCount = 1
                var time = formatter.string(from: timeInterval)!
                time = String(time.dropLast())
                self.timeText = time
                self.timeUnit = "min"
                return
            }
        case .etd:
            if (timeInterval < 60) {
                self.timeText = "now"
                self.timeUnit = ""
                return
            } else {
                let dateFormatter = DateFormatter()
                dateFormatter.locale = Locale(identifier: "en_US")
                
                dateFormatter.timeZone = TimeZone(abbreviation: "PST")
                dateFormatter.timeStyle = .short
                dateFormatter.dateStyle = .none
                let time: String = dateFormatter.string(from: date)
                self.timeText = String(time.dropLast(3))
                self.timeUnit = String(time.suffix(2).lowercased())
                return
            }
        }
        
    }
    public var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            Text(timeText).font(font)
            Text(timeUnit).font(.caption)
        }
    }
}

public enum TimeDisplayType {
    case timeTill
    case etd
}
