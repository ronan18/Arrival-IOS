//
//  HomeScreen.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import SwiftUI
import ArrivalCore
import ArrivalGTFS
struct HomeScreen: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.scenePhase) var scenePhase
    @ObservedObject var trip = ActiveTrip.shared
   
    var body: some View {
        VStack(spacing: 0) {
            ArrivalHeader().environmentObject(appState)
            DestinationBar().environmentObject(appState)
            if (self.appState.scheduleUpdateStyle == .large) {
                ScheduleUpdateBanner(update: self.appState.scheduleUpdate, style: .large)
            }
            VStack {
            LiveDataStatus(source: self.appState.realtimeSource)
            if (self.appState.needsFromStation) {
                AuthorizeLocationView().environmentObject(appState)
            } else {
            // There are no trains to choose from until the schedule is there
            if (self.appState.toStation == nil && !(self.appState.scheduleUpdateStyle == .large && ScheduleUpdateBanner.isShown(self.appState.scheduleUpdate))) {
                Picker(selection: .init(get: {self.appState.directionFilter}, set: {self.appState.chooseDirection($0)}), label: Text("Train Direction")) {
                    Text("Northbound").tag(TrainDirection?.some(.north))
                    Text("Southbound").tag(TrainDirection?.some(.south))
                    Text("All").tag(TrainDirection?.none)
                }.pickerStyle(SegmentedPickerStyle()).disabled(self.appState.arrivals.isEmpty).padding(.bottom, 5)
            }
            ScrollView {
                if (self.appState.isLoadingArrivals && !self.appState.needsNewSchedule) {
                    ArrivalSkeletons(isTrip: self.appState.toStation != nil)
                }
                if (self.appState.visibleArrivals.isEmpty && !self.appState.arrivals.isEmpty) {
                    Text("No trains in this direction").font(.headline).frame(maxWidth: .infinity).padding(.vertical)
                }
                ForEach(self.appState.visibleArrivals, id: \.id) {arrival in
                    Button(action: {
                        self.appState.arrivalToDisplay = arrival
                    }) {
                        ArrivalCard(arrival: arrival).padding(.vertical, 2).environmentObject(appState).siriTrain(arrival.train?.stopTime.id, on: arrival.train?.stopTime.serviceDay)
                    }
                    
                    
                }
                if (self.appState.needsNewSchedule) {
                    ScheduleEndedView().environmentObject(appState)
                } else if (self.appState.arrivals.isEmpty && !self.appState.isLoadingArrivals && !self.appState.cycling && !self.appState.scheduleUpdate.isWorking) {
                    if (self.appState.fromStation != nil) {
                        Text(self.appState.toStation == nil ? "No upcoming trains" : "No trips found for this time").font(.headline).padding(.vertical)
                    }
                }
                if (self.trip.isMinimized) {
                    // So the last train can be scrolled out from under the trip
                    Color.clear.frame(height: 90)
                }
            }.refreshable {
                await self.appState.cycle()
            }
            }
            }.padding().sheet(item: self.$appState.arrivalToDisplay, content: {arrival in
                ArrivalFullView(arrival: arrival).environmentObject(appState)
            })
            
            Spacer()
        }.edgesIgnoringSafeArea(.bottom).overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if (self.appState.scheduleUpdateStyle == .floating) {
                    ScheduleUpdateBanner(update: self.appState.scheduleUpdate, style: .floating).allowsHitTesting(false)
                }
                if let plan = self.trip.plan, let status = self.trip.status, self.trip.isMinimized {
                    // `TripSurface` shows it. This keeps its space free
                    ActiveTripCard(plan: plan, status: status).padding(.horizontal).hidden()
                }
            }.padding(.bottom, TripSurface.bottom)
        }.onChange(of: self.scenePhase) {phase in
            if (phase == .active) {
                self.appState.refreshLocation()
            }
        }
        
    }
}

struct HomeScreen_Previews: PreviewProvider {
    static var previews: some View {
        HomeScreen()
    }
}
