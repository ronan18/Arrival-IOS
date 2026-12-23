//
//  DestinationBar.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/9/23.
//

import Foundation
import SwiftUI
import ArrivalCore
public struct DestinationBar: View {
    @EnvironmentObject var appState: AppState
    let navItemWidth: Double = 125
    @State var chooseDestinationNext = false
    var timeCaption: String {
        let action = self.appState.timeConfig.type == .arrive ? "Arrive" : "Leave"
        guard self.appState.timeConfig.type != .now && !self.appState.timeConfig.time.isTodayInBayArea else {
            return action
        }
        return "\(action) \(self.appState.timeConfig.time.bayShortDay)"
    }
    public var body: some View {
        
        HStack {
            Button(action: {
                self.appState.fromStationChooser = true
            }) {
                HStack {
                    
                    VStack(alignment:.leading, spacing: 0) {
                        HStack(spacing: 5) {
                        Text("From").font(.caption)
                            if (self.appState.fromStation != nil && self.appState.fromStation == self.appState.closestStation) {
                        Image(systemName: "location.fill").resizable().aspectRatio(contentMode: .fill).frame(width: 8, height: 8)
                            }
                        }
                        if (self.appState.fromStation == nil && !self.appState.needsFromStation) {
                            Text("Station").font(.headline).redacted(reason: .placeholder).lineLimit(1)
                        } else if (self.appState.fromStation == nil) {
                           
                          
                            Text("Choose").font(.headline).lineLimit(1)
                               
                            
                            
                        } else {
                            Text(self.appState.fromStation!.shortName).font(.headline).lineLimit(1)
                        }
                        
                    }
                    Spacer()
                }
            }.frame(width: navItemWidth).disabled(self.appState.stations.isEmpty).siriStation(self.appState.fromStation?.stopId)
            Spacer()
            Button(action: {
                self.appState.timeChooser = true
            }) {
                VStack(alignment:.center) {
                    Text(self.timeCaption).font(.caption).lineLimit(1)
                    if (self.appState.fromStation == nil && !self.appState.needsFromStation) {
                        Text("Now").font(.headline).redacted(reason: .placeholder)
                    } else if (self.appState.timeConfig.type == .now) {
                        Text("Now").font(.headline)
                    } else {
                        TimeDisplayText(self.appState.timeConfig.time, mode: .etd)
                    }
                }
            }.disabled(self.appState.fromStation == nil).opacity(self.appState.needsFromStation ? 0.5 : 1)
            Spacer()
            Button(action: {
             self.appState.toStationChooser = true
               
            }) {
                HStack {
                    Spacer()
                    VStack(alignment:.trailing) {
                        Text("To").font(.caption)
                       
                        Text(self.appState.toStation?.shortName ?? "None").font(.headline).lineLimit(1)
                     
                    }
                }
            }.frame(width: navItemWidth).disabled(self.appState.fromStation == nil).opacity(self.appState.needsFromStation ? 0.5 : 1)
            
            
        }.foregroundColor(Color("LightText")).padding().background(Color("DestinationBar")).sheet(isPresented: self.$appState.fromStationChooser, content: {
            FromStationChooser().environmentObject(self.appState)
        }).sheet(isPresented: self.$appState.toStationChooser, content: {
            ToStationChooser().environmentObject(self.appState)
        }).sheet(isPresented: self.$appState.timeChooser, onDismiss: {
            // A second sheet can only open once the first has gone
            if (self.chooseDestinationNext) {
                self.chooseDestinationNext = false
                self.appState.toStationChooser = true
            }
        }, content: {
            TimeChooserView(chooseDestinationNext: self.$chooseDestinationNext).environmentObject(self.appState)
        })
        
        
    }
}
