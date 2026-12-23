//
//  StationCard.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/15/23.
//

import SwiftUI
import ArrivalGTFS
import ArrivalLive
import ArrivalCore
import CoreLocation
struct StationCard: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("displayNavigationTime") var displayNavigationTime = true
    @State var travelTime: TravelTime? = nil
    @State var loadingTravelTime = false
    var station: Stop
    /// Only for the top suggestions, because Maps limits how often it can be asked. The rest show a distance.
    var showTravelTime = false
    
    var body: some View {
        HStack {
            
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(LiveNames.place(station.stopName)).font(.headline).lineLimit(1)
                    HStack(spacing: 0) {
                        ForEach(ArrivalDataManager.shared.lines(stopId: self.station.stopId)) {route in
                            Circle().frame(width: 10, height: 10).foregroundColor(Color(bartColor: route.routeColor)).padding(.trailing, 2)
                        }
                    }.padding(.top, 2)
                }
                Spacer()
                if let travelTime = self.travelTime {
                    VStack(alignment: .trailing) {
                        Text("\(travelTime.mode.rawValue) time").font(.caption)
                        HStack(alignment: .lastTextBaseline, spacing: 0) {
                            Text(String(max(1, Int((travelTime.duration / 60).rounded())))).font(.headline)
                            Text("min").font(.caption)
                        }
                    }.fixedSize()
                } else if let miles = self.appState.location.flatMap({ self.station.miles(from: $0) }) {
                    VStack(alignment: .trailing) {
                        Text("distance").font(.caption)
                        Text("\(miles, specifier: "%.1f")mi").font(.headline)
                    }.fixedSize().redacted(reason: self.loadingTravelTime ? .placeholder : [])
                }
            }.padding(.leading, 20).padding([.vertical,.trailing]).foregroundColor(Color("TextColor"))
        }.cornerRadius(10).background(Color("CardBG")).overlay(
            RoundedRectangle(cornerRadius: CGFloat(10.0)).stroke(Color("CardBorder"), lineWidth:3)
        ).cornerRadius(10.0).task(id: TravelTimeRequest(location: self.appState.location, isWanted: self.showTravelTime && self.displayNavigationTime)) {
            guard self.showTravelTime && self.displayNavigationTime, let location = self.appState.location else {
                self.travelTime = nil
                return
            }
            self.loadingTravelTime = self.travelTime == nil
            let time = await TravelTimeService.shared.time(to: self.station, from: location)
            guard !Task.isCancelled else {
                return
            }
            self.travelTime = time
            self.loadingTravelTime = false
        }
        
        
    }
}

/// When either of these changes, the travel time needs working out again.
private struct TravelTimeRequest: Equatable {
    let location: CLLocation?
    let isWanted: Bool
}

/*struct StationCard_Previews: PreviewProvider {
    static var previews: some View {
        StationCard()
    }
}
*/
