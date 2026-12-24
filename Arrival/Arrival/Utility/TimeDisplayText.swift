//
//  TimeDisplayText.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import Foundation
import SwiftUI

extension Lateness {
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
