//
//  TripProgressBar.swift
//  Arrival
//

import SwiftUI

/// The whole trip by time: each train in its line's color, gray while waiting for the next one, and a dot for now. The app and the watch both
/// show it.
struct TripProgressBar: View {
    struct Part {
        /// Nothing while waiting.
        let color: Color?
        let starts: Double
        let ends: Double
        var length: Double {
            return max(0, self.ends - self.starts)
        }
        /// Trains with the time in between them.
        /// - Parameter start: when the wait for the first train starts, to have that too.
        static func filling(_ trains: [Part], since start: Double? = nil) -> [Part] {
            var parts: [Part] = []
            for train in trains {
                if let before = parts.last?.ends ?? start, before < train.starts {
                    parts.append(.init(color: nil, starts: before, ends: train.starts))
                }
                parts.append(train)
            }
            return parts
        }
    }
    let parts: [Part]
    /// Leaves out the dot if there is none.
    var now: Double? = nil
    /// Smaller, and without the white around it.
    var isOnWatch = false
    private var height: CGFloat {
        return self.isOnWatch ? 6 : 8
    }
    private var dot: CGFloat {
        return self.isOnWatch ? 12 : 16
    }
    private let spacing: CGFloat = 2
    
    var body: some View {
        GeometryReader {space in
            let widths = self.widths(in: space.size.width)
            ZStack(alignment: .leading) {
                HStack(spacing: self.spacing) {
                    ForEach(self.parts.indices, id: \.self) {index in
                        Rectangle().fill(self.parts[index].color ?? Color(white: self.isOnWatch ? 0.4 : 0.7)).frame(width: widths[index])
                    }
                }.frame(height: self.height).clipShape(Capsule()).padding(1.5).background(self.isOnWatch ? .clear : .white, in: Capsule()).padding(-1.5)
                if let now = self.now {
                    Circle().fill(.white).overlay {
                        Circle().strokeBorder(self.isOnWatch ? .black : Color("ArrivalBlue"), lineWidth: self.isOnWatch ? 2 : 3)
                    }.frame(width: self.dot, height: self.dot).shadow(color: .black.opacity(0.3), radius: 2, y: 1).offset(x: min(max(self.position(now, in: widths) - self.dot / 2, 0), max(0, space.size.width - self.dot)))
                }
            }.frame(maxHeight: .infinity)
        }.frame(height: self.dot).animation(.default, value: self.now).accessibilityElement(children: .ignore).accessibilityLabel("Trip progress").accessibilityValue("\(Int(self.progress * 100))%")
    }
    /// By how long each part takes. Short ones are still wide enough to see.
    private func widths(in width: CGFloat) -> [CGFloat] {
        let smallest: CGFloat = 4, total = self.parts.reduce(0) { $0 + $1.length }
        let space = max(0, width - CGFloat(self.parts.count - 1) * self.spacing - CGFloat(self.parts.count) * smallest)
        return self.parts.map({ smallest + (total > 0 ? space * $0.length / total : 0) })
    }
    private func position(_ now: Double, in widths: [CGFloat]) -> CGFloat {
        var x: CGFloat = 0
        for (part, width) in zip(self.parts, widths) {
            if (now < part.ends) {
                return x + (part.length > 0 ? width * max(0, now - part.starts) / part.length : 0)
            }
            x += width + self.spacing
        }
        return max(0, x - self.spacing)
    }
    private var progress: Double {
        guard let now = self.now, let first = self.parts.first?.starts, let last = self.parts.last?.ends, last > first else {
            return 0
        }
        return min(max((now - first) / (last - first), 0), 1)
    }
}
