//
//  StationChooser.swift
//  Arrival
//
//  Created by Ronan Furuta on 8/11/23.
//

import SwiftUI
import ArrivalCore

struct FromStationChooser: View {
    @EnvironmentObject var appState: AppState
    @State var search: String = ""
    var body: some View {
        NavigationView {
            List {
                ForEach(StationSearch.results(self.appState.fromStationSuggestions, for: self.search)) {station in
                    Button(action: {
                        Task {
                            self.appState.fromStationChooser = false
                            await self.appState.updateFromStation(station)
                           
                        }
                    }) {
                        
                        StationCard(station: station, showTravelTime: self.appState.fromStationSuggestions.prefix(5).contains(station)).environmentObject(appState)
                    }.listRowSeparator(.hidden).listRowInsets(EdgeInsets()).padding(.vertical, 5)
                }
            }.padding(.horizontal).navigationTitle("From Station").searchable(text: self.$search, placement: .navigationBarDrawer(displayMode: .always)).listStyle(.plain).navigationBarItems(trailing:Button(action: {
                self.appState.fromStationChooser = false
            }) {
                Text("Close").foregroundColor(Color("TextColor"))
            }).navigationBarTitleDisplayMode(.large)
        }.onAppear {
            self.search = self.appState.fromStationSearch
            self.appState.fromStationSearch = ""
            self.appState.refreshLocation()
        }
    }
}

struct StationChooser_Previews: PreviewProvider {
    static var previews: some View {
        FromStationChooser()
    }
}
