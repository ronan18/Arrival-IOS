//
//  TripArrivalFullView.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/13/23.
//

import Foundation
import SwiftUI
import ArrivalGTFS
import ArrivalCore
struct TripArrivalFullView: View {
    @EnvironmentObject var appState: AppState
    var trip: TripPlan
    @State var starting = false
    @State var startFailed = false
    /// Whether it is close enough to start. A trip for tomorrow can't be followed yet.
    var startsSoon: Bool {
        return self.trip.connections.first!.expectedStartTime.timeIntervalSinceNow < 2 * 60 * 60 && self.trip.connections.last!.expectedEndTime > .now
    }
    /// What to do before the first train. Waiting only makes sense for one that is coming soon.
    var beforeTrip: String {
        let start = self.trip.connections.first!.expectedStartTime
        let station = ArrivalDataManager.shared.stations.byStopID(self.trip.connections.first!.startStation)?.shortName ?? ""
        guard start.timeIntervalSinceNow > 60 * 60 else {
            return "wait \(max(0, Int(start.timeIntervalSinceNow / 60))) min at \(station)"
        }
        return "leave from \(station) on \(start.bayDay)"
    }
    var body: some View {
        NavigationView {
            ScrollView{
                LazyVStack(pinnedViews: [.sectionHeaders]) {
                    Section(header:
                        VStack {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Departs").font(.caption)
                                TimeDisplayText(self.trip.connections.first!.expectedStartTime, mode: .etd)
                            }
                            Spacer()
                            VStack(alignment: .center) {
                                Text("travel").font(.caption)
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    Text(String(Int(self.trip.time / 60))).font(.headline)
                                    Text("min").font(.caption)
                                }
                               // TimeDisplayText(self.trip.connections.first!.startTime, mode: .etd)
                            }
                            Spacer()
                            VStack(alignment: .leading) {
                                Text("Arrives").font(.caption)
                                TimeDisplayText(self.trip.connections.last!.expectedEndTime, mode: .etd)
                            }
                        }.padding()
                        Divider()
                    }.background(Color("TripDetailsBar"))) {
                        VStack {
                            if (self.startsSoon) {
                                Button(action: {
                                    self.starting = true
                                    Task {
                                        if (await ActiveTrip.shared.start(self.trip)) {
                                            self.appState.arrivalToDisplay = nil
                                        } else {
                                            self.startFailed = true
                                        }
                                        self.starting = false
                                    }
                                }) {
                                    Label("start trip", systemImage: "tram.fill").font(.headline).frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(self.starting).padding(.top, 10).alert("This trip isn't in the schedule anymore", isPresented: self.$startFailed) {
                                    Button("OK", role: .cancel) {}
                                }
                            }
                            Text("\(Image(systemName: "clock")) \(self.beforeTrip)").font(.subheadline).multilineTextAlignment(.center)
                            
                            ForEach(self.trip.steps) {step in
                                switch step {
                                case .ride(let ride):
                                    PlanRideStep(ride: ride, startDelay: self.trip.connections.first(where: { $0.startStopTimeId == ride.startStopTime })?.startDelay ?? 0, endDelay: self.trip.connections.first(where: { $0.endStopTimeId == ride.endStopTime })?.endDelay ?? 0).environmentObject(appState)
                                case .tranfer(let transfer):
                                    let station = ArrivalDataManager.shared.stations.byStopID(transfer.station)?.shortName ?? ""
                                    Text(transfer.isConnector ? "change trains at \(station)" : "wait for \(Int(transfer.duration / 60)) min at \(station)").font(.subheadline).multilineTextAlignment(.center)
                                }
                            }
                            Text("\(Image(systemName: "flag.checkered")) arrive at \(ArrivalDataManager.shared.stations.byStopID(trip.connections.last!.endStation)?.shortName ?? "")").font(.subheadline).multilineTextAlignment(.center)
                        }.padding(.horizontal)
                    }
                   
                }
            }.navigationTitle("Trip Details").navigationBarItems(trailing: Button(action: {
                self.appState.arrivalToDisplay = nil
            }){
                Text("Close")
            })
        }
    }
}
struct PlanRideStep: View {
    @EnvironmentObject var appState: AppState
    @State var redacted = false
    @State var start: StopTime? = nil
    @State var end: StopTime? = nil
    @State var trip: Trip? = nil
    @State var route: Route? = nil
    @State var intermediates: [StopTime] = []
    @State var expanded = false
   
    var ride: TripPlanRide
    /// The delays the trip was planned with. BART doesn't predict every stop, but a late train stays late.
    var startDelay: TimeInterval = 0
    var endDelay: TimeInterval = 0
    var departs: Date {
        return self.date(self.start?.departureTime) + (self.appState.realtime(self.start?.id, on: self.ride.serviceDay)?.departure ?? self.startDelay)
    }
    var arrives: Date {
        return self.date(self.end?.arrivalTime) + (self.appState.realtime(self.end?.id, on: self.ride.serviceDay)?.arrival ?? self.endDelay)
    }
    /// The moment of a GTFS time on the day of this ride.
    func date(_ time: String?) -> Date {
        return Date(bartTime: time ?? "25:00", on: self.ride.serviceDay)
    }
    public var body: some View {
        HStack {
            VStack {
                HStack {
                    VStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            Image(systemName: "arrow.forward.circle.fill").foregroundColor(self.route?.routeColor == "FFFF33" ? Color("DarkYellow") :  Color(bartColor: self.route?.routeColor)).symbolRenderingMode(self.route?.routeColor == "FFFF33" ? .monochrome :/*@START_MENU_TOKEN@*/.hierarchical/*@END_MENU_TOKEN@*/)
                            
                            Text(self.trip?.destination ?? "").font(.headline).lineLimit(1)
                        }
                        Text(ArrivalDataManager.shared.stations.byStopID(start?.stopId ?? "")?.shortName ?? trip?.id ?? "")
                    }
                    Spacer()
                    if(self.appState.realtime(start?.id, on: self.ride.serviceDay) != nil) {
                       
                   // Text(String(self.appState.realtimeStopTimes[train.stopTime.id]?.arrival.delay ?? 0)).font(.system(size: 9))
                    LiveBadge()
                        
                    }
                    TimeDisplayText(self.departs, mode: .etd)
                }
                if (self.intermediates.count > 0 && self.end != nil && self.start != nil) {
                    DisclosureGroup("\(Int(self.arrives.timeIntervalSince(self.departs) / 60)) min, \(self.intermediates.count) \(self.intermediates.count == 1 ? "stop" : "stops")", isExpanded: self.$expanded) {
                        ForEach(intermediates.sorted(by: {a, b in
                            return a.arrivalTime < b.arrivalTime
                        })) {stopTime in
                            HStack {
                                Text(ArrivalDataManager.shared.stations.byStopID(stopTime.stopId)?.shortName ?? stopTime.stopId).font(.subheadline)
                                Spacer()
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    Text(String(Int(self.date(stopTime.arrivalTime).timeIntervalSince(self.date(intermediates.last(where: {time in
                                        return time.stopSequence < stopTime.stopSequence
                                    })?.departureTime ?? self.start?.departureTime ?? "11:00:00")) / 60))).font(.subheadline)
                                    Text(" min").font(.caption)
                                }
                              
                            }
                        }
                    }.padding(.bottom).padding(.top, 2).font(.subheadline)
                } else {
                    if (self.start != nil && end != nil) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                          
                           
                            Text(String(Int(self.arrives.timeIntervalSince(self.departs) / 60))).font(.subheadline)
                            Text(" min").font(.caption)
                            Spacer()
                        }.padding(.vertical, 2)
                    }
                }
                HStack {
                    VStack(alignment: .leading) {
                      
                        Text(ArrivalDataManager.shared.stations.byStopID(end?.stopId ?? "")?.shortName ?? trip?.id ?? "").font(.headline)
                    }
                    Spacer()
                    if(self.appState.realtime(end?.id, on: self.ride.serviceDay) != nil) {
                       
                   // Text(String(self.appState.realtimeStopTimes[train.stopTime.id]?.arrival.delay ?? 0)).font(.system(size: 9))
                    LiveBadge()
                        
                    }
                    TimeDisplayText(self.arrives, mode: .etd)
                }
            }.padding(.leading, 20).padding([.vertical,.trailing]).foregroundColor(Color("TextColor"))
        }.cornerRadius(10).background(Color("CardBG")).overlay(HStack{Rectangle().frame(width: 10).foregroundColor(self.redacted ? Color.gray : Color(bartColor: self.route?.routeColor)); Spacer()}).overlay(
            RoundedRectangle(cornerRadius: CGFloat(10.0)).stroke(Color("CardBorder"), lineWidth:3)
        ).cornerRadius(10.0).task {
            self.trip = await ArrivalDataManager.shared.trip(tripId: self.ride.trip)
            self.route = await ArrivalDataManager.shared.route(id: self.trip?.routeId ?? "")
            self.ride.intermediaryStopTimes.forEach {time in
                
                Task {
                  
                    guard let result = await ArrivalDataManager.shared.stopTime(by: time) else {
                        return
                    }
                    self.intermediates.append(result)
                   
                }
               
            }
            
            self.start = await ArrivalDataManager.shared.stopTime(by: self.ride.startStopTime)
            self.end = await ArrivalDataManager.shared.stopTime(by: self.ride.endStopTime)
           
        }
    }
}
