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

/// Keeps what is in the expanded Dynamic Island out of its round corners.
enum IslandInset {
    static let side: CGFloat = 10
    static let top: CGFloat = 4
    static let bottom: CGFloat = 8
}

/// Counts down the minutes by itself, without any updates.
struct Countdown: View {
    let date: Date
    init(_ time: Int) {
        self.date = Date(timeIntervalSince1970: TimeInterval(time))
    }
    var body: some View {
        if (self.date.timeIntervalSinceNow > 60 * 60) {
            Text(Self.clock(self.date))
        } else if (self.date.timeIntervalSinceNow >= 60) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                self.minutes
                Text("min").font(.caption)
            }.fixedSize()
        } else {
            Text("now")
        }
    }
    /// Only iOS's own timer keeps going without updates, and it always has seconds. So this is the part of it before them:
    /// the timer ends where "00:00" does, and only as much of it as "00" takes up is shown.
    private var minutes: some View {
        Text("00").hidden().overlay(alignment: .leading) {
            Text("00:00").hidden().overlay(alignment: .trailing) {
                Text(timerInterval: Date.now...self.date, countsDown: true, showsHours: false).multilineTextAlignment(.trailing)
            }.fixedSize()
        }.clipped().monospacedDigit()
    }
    /// BART's own time, wherever the phone is. In words already, because a Live Activity shows dates in the phone's time zone
    /// even with a format that has another one.
    static func clock(_ date: Date) -> String {
        return date.formatted(Self.clockStyle).lowercased().filter({ !$0.isWhitespace })
    }
    private static let clockStyle: Date.FormatStyle = {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = Locale(identifier: "en_US")
        style.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return style
    }()
}

/// How many minutes late something is, after its time. Looks like `late` in the app.
struct LateMinutes: View {
    let minutes: Int
    var body: some View {
        Text("(+\(self.minutes))").font(.caption.bold()).fixedSize().accessibilityLabel("\(self.minutes) min late")
    }
    /// The app's red for dark backgrounds, which Live Activities always have.
    static let color = Color(red: 1, green: 0.42, blue: 0.38)
    /// Nil if it isn't late enough to show. The same as `Lateness.least` in the app: one or two minutes are normal.
    static func of(_ delay: Int?) -> Int? {
        return delay.flatMap({ $0 >= 3 * 60 ? $0 / 60 : nil })
    }
}
