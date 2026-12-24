//
//  TrainArrivalFullView.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/13/23.
//

import Foundation
import SwiftUI
import ArrivalGTFS
import ArrivalCore
struct TrainArrivalFullView: View {
    @EnvironmentObject var appState: AppState
    @State var selected: StopTime? = nil
    @State var tripStopTimes: [StopTime] = []
    @State var loading = true
    @State var timeDisplayMode: TimeDisplayType = .etd
    /// Whether late times come with the scheduled one crossed out, instead of how many minutes late they are.
    @State private var showsScheduled = false
    @State private var starting = false
    @State private var startFailed = false
    var train: Train
    private var serviceDay: Date {
        return self.selected?.serviceDay ?? .now
    }
    /// How late the train gets to a stop. BART never says for the last one, so a delay carries on from the stop before.
    private func delay(at time: StopTime) -> TimeInterval? {
        let before = self.tripStopTimes.filter({ $0.stopSequence <= time.stopSequence }).sorted(by: { $0.stopSequence > $1.stopSequence })
        return before.lazy.compactMap({ self.appState.realtime($0.id, on: self.serviceDay)?.arrival }).first ?? self.appState.realtime(self.selected?.id, on: self.serviceDay)?.departure
    }
    /// Goes from a time, to the scheduled one next to it if it's late, to how many minutes are left.
    private func switchTimes(isLate: Bool) {
        if (self.timeDisplayMode == .etd && isLate && !self.showsScheduled) {
            self.showsScheduled = true
        } else {
            self.showsScheduled = false
            self.timeDisplayMode = self.timeDisplayMode == .etd ? .timeTill : .etd
        }
    }
    /// Whether it leaves soon enough to start a trip on it, and hasn't left yet. The same as for a trip's details.
    private var canStart: Bool {
        guard let start = self.selected, !self.starting else {
            return false
        }
        let departs = Date(bartTime: start.departureTime, on: self.serviceDay) + (self.appState.realtime(start.id, on: self.serviceDay)?.departure ?? 0)
        return departs.timeIntervalSinceNow < 2 * 60 * 60 && departs.timeIntervalSinceNow > -60
    }
    /// Starts a trip on this train, to one of its stops.
    private func start(to time: StopTime) {
        guard let start = self.selected else {
            return
        }
        self.starting = true
        Task {
            if let trip = await ArrivalDataManager.shared.tripPlan(aboard: start.tripId, on: self.serviceDay, from: start.stopId, to: time.stopId), await ActiveTrip.shared.start(trip) {
                // The trip is right under this
                self.appState.arrivalToDisplay = nil
            } else {
                self.startFailed = true
            }
            self.starting = false
        }
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading) {
                    TrainViewHeader(selected: self.$selected, train: train).environmentObject(appState)
                    Divider()
                  
                    if (self.loading) {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                ProgressView().progressViewStyle(.circular)
                                Spacer()
                            }
                            Spacer()
                        }.frame(minHeight: 500).padding(.horizontal)
                    } else {
                        ForEach(self.tripStopTimes) {time in
                            let delay = self.delay(at: time)
                            let scheduled = Date(bartTime: time.arrivalTime, on: self.serviceDay)
                            VStack {
                                HStack {
                                    Text(ArrivalDataManager.shared.stations.byStopID(time.stopId)?.shortName ?? "").font(.headline)
                                    Spacer()
                                    HStack {
                                       
                                        TimeDisplayText(scheduled + (delay ?? 0), mode: self.timeDisplayMode).late(delay, scheduled: self.showsScheduled ? scheduled : nil)
                                    }.contentShape(Rectangle()).onTapGesture(perform: {
                                        withAnimation {
                                            self.switchTimes(isLate: Lateness.minutes(delay) != nil)
                                        }
                                    })
                                }.padding(.vertical, 5).padding(.horizontal).background(Color(uiColor: .systemBackground)).contentShape(Rectangle()).contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous)).contextMenu {
                                    if (self.canStart) {
                                        Button(action: {
                                            self.start(to: time)
                                        }) {
                                            Label("Start trip to \(ArrivalDataManager.shared.stations.byStopID(time.stopId)?.shortName ?? "here")", systemImage: "tram.fill")
                                        }
                                    }
                                }
                                Divider().padding(.horizontal)
                            }
                        }
                    }
                    
                }
            }.siriTrain((self.selected ?? self.train.stopTime).id, on: (self.selected ?? self.train.stopTime).serviceDay).navigationTitle(train.route.routeShortName ?? "").navigationBarItems(trailing: Button(action: {
                self.appState.arrivalToDisplay = nil
            }){
                Text("Close")
            }).navigationBarTitleDisplayMode(.inline).alert("This trip can't be started", isPresented: self.$startFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The train may have been canceled, or the schedule changed.")
            }.onAppear {
                switch self.appState.arrivalToDisplay?.type {
                case .train(let train):
                    self.selected = train.stopTime
               
                    return
                 default:
                    return
                }
            }.onChange(of: self.selected, perform: {val in
                self.loading = true
                self.tripStopTimes = []
                Task {
                    let data = await ArrivalDataManager.shared.stopTimes(for: val?.tripId ?? "")
                    guard val?.id == self.selected?.id else {
                        // Another train was chosen while this was loading
                        return
                    }
                    withAnimation {
                        self.loading = false
                        self.tripStopTimes = data.filter({time in
                            // Trains that turn around at SFO have two stops there in the schedule
                            return time.stopSequence > self.selected?.stopSequence ?? 0 && !data.contains(where: { $0.stopId == time.stopId && $0.stopSequence == time.stopSequence - 1 })
                        })

                    }
                }
            })
        }
    }
}

struct TrainViewHeader: View {
    @EnvironmentObject var appState: AppState
    @Binding var selected: StopTime?
   
    @State var loading = true
    var train: Train
    var body: some View {
        VStack() {
            VStack(alignment: .leading) {
                HStack(spacing: 0) {
                    Image(systemName: "arrow.forward.circle.fill").foregroundColor(train.route.routeColor == "FFFF33" ? Color("DarkYellow") : Color(bartColor: train.route.routeColor)).symbolRenderingMode(train.route.routeColor == "FFFF33" ? .monochrome :/*@START_MENU_TOKEN@*/.hierarchical/*@END_MENU_TOKEN@*/)
                    
                    Text(self.train.direction).font(.headline).lineLimit(1)
                    Spacer()
                    LiveLabel(isPredicted: self.appState.realtime((self.selected ?? self.train.stopTime).id, on: (self.selected ?? self.train.stopTime).serviceDay ?? .now) != nil)
                }
                Text(ArrivalDataManager.shared.stations.byStopID(train.stopTime.stopId)?.shortName ?? "")
            }.padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(self.appState.arrivals.filter({arr in
                        switch arr.type {
                        case .train(let train):
                            return train.route.routeId == self.train.route.routeId
                        default:
                            return false
                        }
                        
                    })) {arrival in
                        Group {
                            switch arrival.type {
                            case .train(let dispTrain):
                                Button (action: {
                                    self.selected = dispTrain.stopTime
                                }) {
                                    HStack {
                                        
                                        // No room for how many minutes late, which the stops below say
                                        let late = Lateness.minutes(self.appState.departureDelay(of: arrival))
                                        TimeDisplayText(self.appState.departure(of: arrival), mode: .timeTill).foregroundColor(dispTrain.stopTime.id == self.selected?.id ? .black : late == nil ? Color("TextColor") : Lateness.color).accessibilityHint(late.map({ "\($0) min late" }) ?? "")
                                        if (self.appState.realtime(dispTrain.stopTime.id, on: dispTrain.stopTime.serviceDay ?? .now) != nil) {
                                            LiveBadge()
                                        }
                                    }.padding(.vertical, 5).padding(.horizontal, 10).frame(width: 85).background(dispTrain.stopTime.id == self.selected?.id ? Color(bartColor: self.train.route.routeColor) : Color("CardBG"), in: Capsule()).overlay(Capsule().strokeBorder(Color(bartColor: self.train.route.routeColor), lineWidth: 1.5)).contentShape(Capsule())
                                }.foregroundColor(dispTrain.stopTime.id == self.selected?.id ? .black : Color("TextColor"))
                                
                                
                            default:
                                Text("")
                            }
                        }
                    }
                    Spacer()
                }.padding(.leading)
            }
        }
    }
}
