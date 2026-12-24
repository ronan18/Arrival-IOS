//
//  BayTime.swift
//  Arrival
//

import Foundation

// The iPhone and Mac apps both include this file.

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
}
