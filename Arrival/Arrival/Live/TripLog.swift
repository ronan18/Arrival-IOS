//
//  TripLog.swift
//  Arrival
//

import Foundation

/// Writes down what trip mode saw and did, to find out why when it gets something wrong underground.
///
/// Only in builds from Xcode, which is also how to get it off the device. It says how far the closest station was, but not where someone was.
enum TripLog {
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Arrival Trip Log.txt")
    private static let queue = DispatchQueue(label: "TripLog", qos: .utility)
    /// Enough for a few dozen rides.
    private static let limit = 400_000
    
    #if !DEBUG
    /// Earlier versions wrote one here too.
    private static let removeOld: Void = {
        try? FileManager.default.removeItem(at: file)
    }()
    #endif
    
    static func add(_ text: @autoclosure () -> String) {
        #if DEBUG
        self.write(text())
        #else
        _ = self.removeOld
        #endif
    }
    private static func write(_ text: String) {
        let now = Date.now
        self.queue.async {
            let line = Data("\(self.stamp.string(from: now)) \(text)\n".utf8)
            guard let handle = try? FileHandle(forWritingTo: self.file) else {
                try? FileManager.default.createDirectory(at: self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Trips go on while the phone is locked
                try? line.write(to: self.file, options: .completeFileProtectionUntilFirstUserAuthentication)
                return
            }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd() else {
                return
            }
            try? handle.write(contentsOf: line)
            if (size > self.limit) {
                self.shorten()
            }
        }
    }
    /// Drops the older half.
    private static func shorten() {
        guard let data = try? Data(contentsOf: self.file) else {
            return
        }
        let newer = data.suffix(self.limit / 2)
        let start = newer.firstIndex(of: UInt8(ascii: "\n")).map({ newer.index(after: $0) }) ?? newer.startIndex
        try? Data(newer[start...]).write(to: self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .bayArea
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()
    /// For example "8:37:20"
    static func time(_ time: Int) -> String {
        return String(self.stamp.string(from: Date(timeIntervalSince1970: TimeInterval(time))).suffix(8))
    }
}
