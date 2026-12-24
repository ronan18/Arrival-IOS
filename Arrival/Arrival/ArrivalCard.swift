//
//  ArrivalCard.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS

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

struct ArrivalCard: View {
    @EnvironmentObject var appState: AppState
    let arrival: Arrival
    /// The line's color. For a trip, the first line taken.
    var color: Color {
        switch arrival.type {
        case .train(let train):
            return Color(bartColor: train.route.routeColor)
        case .tripPlan(let trip):
            return Color(bartColor: ArrivalDataManager.shared.routeColor(id: trip.connections.first?.routeId ?? ""))
        }
    }

    let redacted: Bool = false
    var body: some View {
        HStack {
            Group {
                switch arrival.type {
                case .train(let train):
                    ArrivalTrain(train: train).environmentObject(appState)
                case .tripPlan(let trip):
                    ArrivalPlan(trip: trip).environmentObject(appState)
                }
            }.padding(.leading, 20).padding([.vertical,.trailing]).foregroundColor(Color("TextColor"))
        }.card(line: self.redacted ? Color.gray : color)
     
    }
}

/*struct ArrivalCard_Previews: PreviewProvider {
    static var previews: some View {
        ArrivalCard(arrival: Arrival(type: .train(<#T##Train#>)))
    }
}
*/
/// How many doors each car has. Shows nothing until BART says.
private struct TrainDoors: View {
    let type: TrainType?
    var body: some View {
        if let type = self.type, type != .unknown {
            VStack(alignment:.trailing) {
                Text("doors").font(.caption)
                Text(type == .threeDoor ? "3" : "2").font(.headline)
            }
        }
    }
}

struct ArrivalPlan: View {
    @EnvironmentObject var appState: AppState
    @State var direction: String = ""
    @State var train: Train? = nil
    let trip: TripPlan
    var body: some View {
        HStack {
            VStack(alignment:.leading) {
               
                    HStack(spacing: 0) {
                        Text("direction ").font(.caption)
                       // Text(train?.stopTime.id ?? "no train")
                        if(self.appState.realtime(trip.connections.first?.startStopTimeId, on: trip.connections.first?.serviceDay ?? .now) != nil) {
                           
                       // Text(String(self.appState.realtimeStopTimes[train.stopTime.id]?.arrival.delay ?? 0)).font(.system(size: 9))
                        LiveBadge()
                            
                        }
                    }
               // Text("id \(train?.stopTime.id ?? "no train")")
               
                Text(self.train?.direction ?? "").font(.headline).lineLimit(1)
            
            }
            Spacer()
            TrainDoors(type: self.appState.realtime(trip.connections.first?.startStopTimeId, on: trip.connections.first?.serviceDay ?? .now)?.trainType)
            VStack(alignment:.trailing) {
             
                    
                    Text("departs").font(.caption)
                TimeDisplayText(self.appState.departure(of: Arrival(type: .tripPlan(self.trip))), mode: self.appState.tripDepartTimeDisplayMode).late(self.appState.departureDelay(of: Arrival(type: .tripPlan(self.trip))))
            }.onTapGesture {
                withAnimation {
                    self.appState.tripDepartTimeDisplayMode =  self.appState.tripDepartTimeDisplayMode == .etd ? .timeTill : .etd
                }
            }
            VStack(alignment:.trailing) {
             
                    
                    Text("arrives").font(.caption)
               
                    TimeDisplayText(self.trip.connections.last?.expectedEndTime ?? Date(), mode: self.appState.tripArriveTimeDisplayMode).late(self.trip.connections.last?.endDelay)
                
            }.onTapGesture {
                withAnimation {
                    self.appState.tripArriveTimeDisplayMode =  self.appState.tripArriveTimeDisplayMode == .etd ? .timeTill : .etd
                }
            }
         
        }.transition(.opacity).task {
            if let firstStopTime = await ArrivalDataManager.shared.stopTime(by: trip.connections.first?.startStopTimeId ?? "") {
                guard let trip = await ArrivalDataManager.shared.trip(tripId: firstStopTime.tripId) else {
                    return
                }
                guard let route = await ArrivalDataManager.shared.route(id: trip.routeId) else {
                    return
                }
                self.train = Train(stopTime: firstStopTime, trip: trip, route: route)
                
            }
        }
    }
}

struct ArrivalTrain: View {
    @EnvironmentObject var appState: AppState
    let train: Train
    var body: some View {
        HStack {
            VStack(alignment:.leading) {
               
                    HStack(spacing: 0) {
                        Text("direction ").font(.caption)
                        if(self.appState.realtime(train.stopTime.id, on: train.stopTime.serviceDay ?? .now) != nil) {
                           
                       // Text(String(self.appState.realtimeStopTimes[train.stopTime.id]?.arrival.delay ?? 0)).font(.system(size: 9))
                        LiveBadge()
                        }
                    }
                
               
                Text(self.train.direction).font(.headline).lineLimit(1)
            
            }
            Spacer()
            TrainDoors(type: self.appState.realtime(train.stopTime.id, on: train.stopTime.serviceDay ?? .now)?.trainType)
            VStack(alignment:.trailing) {
             
                    
                    Text("departs").font(.caption)
                
                
                    TimeDisplayText(self.appState.departure(of: Arrival(type: .train(self.train))), mode: self.appState.trainTimeDisplayMode).late(self.appState.departureDelay(of: Arrival(type: .train(self.train))))
               
            }.onTapGesture {
                withAnimation {
                    self.appState.trainTimeDisplayMode =  self.appState.trainTimeDisplayMode == .etd ? .timeTill : .etd
                }
            }
         
        }.transition(.opacity)
    }
}

extension Arrival {
    /// The train, unless this is a trip.
    var train: Train? {
        guard case .train(let train) = self.type else {
            return nil
        }
        return train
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
