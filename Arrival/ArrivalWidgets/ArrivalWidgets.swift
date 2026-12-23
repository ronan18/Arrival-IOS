//
//  ArrivalWidgets.swift
//  ArrivalWidgets
//

import SwiftUI
import WidgetKit

@main
struct ArrivalWidgets: WidgetBundle {
    var body: some Widget {
        TripLiveActivity()
        StationLiveActivity()
    }
}

extension Color {
    /// A line's color. These are always on a dark background, so BART's own yellow can be read.
    init(line: String?) {
        guard let line = line, line != "000000", line != "FFFFFF", line.count == 6, let value = UInt32(line, radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// Counts down by itself, without any updates.
struct Countdown: View {
    let date: Date
    init(_ time: Int) {
        self.date = Date(timeIntervalSince1970: TimeInterval(time))
    }
    var body: some View {
        if (self.date.timeIntervalSinceNow > 60 * 60) {
            Text(self.date, format: Self.clock)
        } else if (self.date.timeIntervalSinceNow > 0) {
            Text(timerInterval: Date.now...self.date, countsDown: true, showsHours: false).monospacedDigit()
        } else {
            Text("now")
        }
    }
    /// BART's own time, wherever the phone is.
    static let clock: Date.FormatStyle = {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = Locale(identifier: "en_US")
        style.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return style
    }()
}
