//
//  TripExport.swift
//  ArrivalMac
//

import AppKit
import ArrivalCore
import ArrivalLive
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A train or trip outside of Arrival: as text, and for a trip also as a calendar event.
struct TripExport: Transferable, Equatable {
    struct Event: Equatable {
        let title: String
        let starts: Date
        let ends: Date
    }
    let text: String
    var event: Event? = nil
    
    /// - Parameter zone: this Mac's time zone. Times are BART's, so somewhere else they say so.
    init(_ arrival: Arrival, realtime: [String: StopTimeUpdate], zone: TimeZone = .current, name: (String) -> String) {
        let departs = arrival.departure(with: realtime)
        func time(_ date: Date) -> String {
            let day = date.isTodayInBayArea ? "" : "\(date.bayDay), "
            return day + date.formatted(.bay).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        let suffix = zone.secondsFromGMT(for: departs) == TimeZone.bayArea.secondsFromGMT(for: departs) ? "" : " (Pacific Time)"
        switch arrival.type {
        case .train(let train):
            self.text = "BART train to \(train.direction) departs \(name(train.stopTime.stopId)) at \(time(departs))\(suffix)"
        case .tripPlan(let trip):
            guard let first = trip.connections.first, let last = trip.connections.last else {
                self.text = ""
                return
            }
            let arrives = arrival.arrival(with: realtime) ?? last.expectedEndTime
            let changes = trip.changes.map(name)
            let change = changes.isEmpty ? "" : ", changing at \(changes.joined(separator: " and "))"
            self.text = "BART from \(name(first.startStation)) at \(time(departs)), arrives \(name(last.endStation)) at \(time(arrives))\(change)\(suffix)"
            self.event = Event(title: "BART to \(name(last.endStation))", starts: departs, ends: max(arrives, departs))
        }
    }
    
    /// The event as a file for any calendar.
    func calendar(now: Date = .now) -> Data? {
        guard let event = self.event else {
            return nil
        }
        // Exact moments, so that it's right in every time zone
        func stamp(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return formatter.string(from: date)
        }
        func escaped(_ text: String) -> String {
            return ["\\", ";", ","].reduce(text, { $0.replacingOccurrences(of: $1, with: "\\" + $1) }).replacingOccurrences(of: "\n", with: "\\n")
        }
        let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Ronan Furuta//Arrival//EN", "BEGIN:VEVENT",
                     "UID:\(UUID().uuidString)@arrival.city", "DTSTAMP:\(stamp(now))", "DTSTART:\(stamp(event.starts))", "DTEND:\(stamp(event.ends))",
                     "SUMMARY:\(escaped(event.title))", "DESCRIPTION:\(escaped(self.text))", "END:VEVENT", "END:VCALENDAR"]
        return Data(lines.map({ Self.folded($0) + "\r\n" }).joined().utf8)
    }
    /// No line in a calendar file can be longer than 75 bytes.
    private static func folded(_ line: String) -> String {
        var result = "", length = 0
        for character in line {
            let size = String(character).utf8.count
            if (length + size > 74) {
                result += "\r\n "
                length = 1
            }
            result.append(character)
            length += size
        }
        return result
    }
    private func file() throws -> URL {
        guard let data = self.calendar(), let event = self.event else {
            throw CocoaError(.fileNoSuchFile)
        }
        // One folder each, so that two trips to the same station don't replace each other
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(event.title.replacingOccurrences(of: "/", with: "-") + ".ics")
        try data.write(to: file)
        return file
    }
    
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .calendarEvent) { SentTransferredFile(try $0.file()) }.exportingCondition({ $0.event != nil })
        ProxyRepresentation(exporting: \.text)
    }
    
    @MainActor
    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(self.text, forType: .string)
    }
    /// Calendar asks which calendar to add it to by itself, so Arrival never needs access to them.
    @MainActor
    func addToCalendar() {
        do {
            NSWorkspace.shared.open(try self.file())
        } catch {
            NSSound.beep()
        }
    }
}

extension TripPlan {
    /// The stations to change trains at.
    var changes: [String] {
        return self.steps.compactMap({step in
            guard case .tranfer(let transfer) = step else {
                return nil
            }
            return transfer.station
        })
    }
}

/// What a board looks like on paper. Not a SwiftUI view, because those come out blank without a window.
struct PrintedBoard {
    let title: String
    let lines: [String]
    let note: String
    
    private var text: NSAttributedString {
        let spacing = NSMutableParagraphStyle()
        spacing.paragraphSpacing = 9
        func part(_ text: String, _ font: NSFont, _ color: NSColor = .black) -> NSAttributedString {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: spacing])
        }
        let text = NSMutableAttributedString(attributedString: part(self.title + "\n", .boldSystemFont(ofSize: 20)))
        text.append(part(self.note + "\n", .systemFont(ofSize: 10), .darkGray))
        text.append(part(self.lines.joined(separator: "\n"), .systemFont(ofSize: 12)))
        return text
    }
    /// - Parameter settings: the paper and printer to start with.
    @MainActor
    func operation(_ settings: NSPrintInfo = .shared) -> NSPrintOperation {
        let info = settings.copy() as! NSPrintInfo
        info.isVerticallyCentered = false
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: info.paperSize.width - info.leftMargin - info.rightMargin, height: 100))
        // Black on white, also while the Mac is dark
        view.appearance = NSAppearance(named: .aqua)
        view.textStorage?.setAttributedString(self.text)
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = self.title
        return operation
    }
    @MainActor
    func run() {
        let operation = self.operation()
        if let window = NSApplication.shared.keyWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }
}
