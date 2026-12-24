//
//  ArrivalLook.swift
//  Arrival
//

import SwiftUI

// What makes it look like Arrival. The iPhone and Mac apps both include this file, and each has its own colors with these names.

/// The rounding of everything that isn't a system control, in one place so that it all matches.
enum ArrivalShape {
    /// For cards. Most are only two lines high, so they are less round than a notification to look the same.
    static let card = RoundedRectangle(cornerRadius: 18, style: .continuous)
    /// For what floats over the rest, like a notification does.
    static let floating = RoundedRectangle(cornerRadius: 24, style: .continuous)
    /// For something inside of a card, so that its corners follow the card's.
    static let inner = RoundedRectangle(cornerRadius: 12, style: .continuous)
}
extension View {
    /// Puts this on a card.
    /// - Parameter line: the color down its side, for a train. The card's corners round it off.
    func card(_ background: Color = Color("CardBG"), line: Color? = nil) -> some View {
        self.background(background).overlay(alignment: .leading) {
            if let line = line {
                Rectangle().fill(line).frame(width: 10)
            }
        }.clipShape(ArrivalShape.card).overlay(ArrivalShape.card.strokeBorder(Color("CardBorder"), lineWidth: 1.5))
    }
}

/// Between the last trains of the night and the first ones of the morning.
struct NightDivider: View {
    /// How long there are no trains.
    let length: TimeInterval
    private var text: String {
        let minutes = Int((self.length / 60).rounded())
        return [(minutes / 60, "hr"), (minutes % 60, "min")].filter({ $0.0 > 0 }).map({ "\($0.0) \($0.1)" }).joined(separator: " ")
    }
    private var line: some View {
        DashedLine().stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 6])).frame(height: 1.5)
    }
    var body: some View {
        HStack(spacing: 10) {
            self.line
            Label(self.text, systemImage: "moon.stars.fill").font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
            self.line
        }.foregroundColor(.secondary).accessibilityElement(children: .ignore).accessibilityLabel("No trains for \(self.text)")
    }
}
private struct DashedLine: SwiftUI.Shape {
    func path(in rect: CGRect) -> Path {
        Path {path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue:  Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
extension Color {
    init(bartColor: String?) {
        switch bartColor {
        // Bus bridges are listed as black, which can't be seen in dark mode
        case "FFFFFF", "000000", "", nil:
            self.init(.gray)
            return
        case "FFFF33":
            self = Color("DarkYellow")
            return
        /*
        case "339933":
            self.init(.green)
            return */
        default:
           // print("UNSUPPORTED COLOR", bartColor ?? "")
            self.init(hex: bartColor ?? "#ffffff")
            return
        }
    }
}
