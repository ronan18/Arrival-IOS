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
    var train: Train
    private var serviceDay: Date {
        return self.selected?.serviceDay ?? .now
    }
    /// How late the train gets to a stop. BART never says for the last one, so a delay carries on from the stop before.
    private func delay(at time: StopTime) -> TimeInterval? {
        let before = self.tripStopTimes.filter({ $0.stopSequence <= time.stopSequence }).sorted(by: { $0.stopSequence > $1.stopSequence })
        return before.lazy.compactMap({ self.appState.realtime($0.id, on: self.serviceDay)?.arrival }).first ?? self.appState.realtime(self.selected?.id, on: self.serviceDay)?.departure
    }
    /// A late train is late everywhere, so only the first and last stops say so.
    private func isEnd(_ time: StopTime) -> Bool {
        return time.id == self.tripStopTimes.first?.id || time.id == self.tripStopTimes.last?.id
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
                            VStack {
                                HStack {
                                    Text(ArrivalDataManager.shared.stations.byStopID(time.stopId)?.shortName ?? "").font(.headline)
                                    Spacer()
                                    HStack {
                                       
                                        TimeDisplayText(Date(bartTime: time.arrivalTime, on: self.serviceDay) + (self.delay(at: time) ?? 0), mode: self.timeDisplayMode).late(self.isEnd(time) ? self.delay(at: time) : nil)
                                    }.onTapGesture(perform: {
                                        withAnimation {
                                            self.timeDisplayMode = self.timeDisplayMode == .etd ? .timeTill : .etd
                                        }
                                    })
                                }.padding(.vertical, 5)
                                Divider()
                            }.padding(.horizontal)
                        }
                    }
                    
                }
            }.siriTrain((self.selected ?? self.train.stopTime).id, on: (self.selected ?? self.train.stopTime).serviceDay).navigationTitle(train.route.routeShortName ?? "").navigationBarItems(trailing: Button(action: {
                self.appState.arrivalToDisplay = nil
            }){
                Text("Close")
            }).navigationBarTitleDisplayMode(.inline).onAppear {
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
                            return time.stopSequence > self.selected?.stopSequence ?? 0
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
