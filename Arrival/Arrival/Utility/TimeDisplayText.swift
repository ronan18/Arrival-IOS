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
    var isTodayInBayArea: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .bayArea
        return calendar.isDateInToday(self)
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
