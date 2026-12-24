//
//  ArrivalCard.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/10/23.
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS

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
