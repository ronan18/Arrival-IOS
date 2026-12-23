//
//  ArrivalSkeleton.swift
//  Arrival
//

import SwiftUI

/// Stands in for the arrivals while they are being worked out. Shaped like ArrivalCard.
struct ArrivalSkeletons: View {
    /// Trips also show when they arrive.
    let isTrip: Bool
    
    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<6, id: \.self) {_ in
                HStack {
                    self.column("direction", "Station Name", alignment: .leading)
                    Spacer()
                    self.column("departs", "10min", alignment: .trailing)
                    if (self.isTrip) {
                        self.column("arrives", "10min", alignment: .trailing)
                    }
                }.redacted(reason: .placeholder).padding(.leading, 20).padding([.vertical,.trailing]).foregroundColor(Color("TextColor")).background(Color("CardBG")).overlay(HStack{Rectangle().frame(width: 10).foregroundColor(.gray.opacity(0.5)); Spacer()}).overlay(
                    RoundedRectangle(cornerRadius: CGFloat(10.0)).stroke(Color("CardBorder"), lineWidth:3)
                ).cornerRadius(10.0)
            }
        }.padding(.vertical, 2).accessibilityElement(children: .ignore).accessibilityLabel(self.isTrip ? "Loading trips" : "Loading trains")
    }
    private func column(_ caption: String, _ value: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment) {
            Text(caption).font(.caption)
            Text(value).font(.headline)
        }
    }
}
