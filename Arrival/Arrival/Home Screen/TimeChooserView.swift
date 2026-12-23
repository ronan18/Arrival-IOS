//
//  TimeChooserView.swift
//  TimeChooserView
//
//  Created by Ronan Furuta on 8/29/21.
//

import SwiftUI
import ArrivalCore

struct TimeChooserView: View {
    @EnvironmentObject var appState: AppState
    @Binding var chooseDestinationNext: Bool
    @State var leaveArrive = 1
    @State var customTime: Date = Date()
    // The extra 30 seconds keep these from showing as 9 and 19, since minutes are rounded down
    @State var leaveTimes: [TripTime] = [TripTime(type: .now), TripTime(type: .leave, time: Date(timeIntervalSinceNow: 60*10 + 30)), TripTime(type: .leave, time: Date(timeIntervalSinceNow: 60*20 + 30))]
    @State var arriveTimes: [TripTime] = [TripTime(type: .arrive, time: Date(timeIntervalSinceNow: 60*20)), TripTime(type: .arrive, time: Date(timeIntervalSinceNow: 60*40)), TripTime(type: .arrive, time: Date(timeIntervalSinceNow: 60*60))]
    
    func choose(_ time: TripTime) {
        self.appState.timeChooser = false
        Task {
            await self.appState.setTripTime(time)
        }
    }
    /// From now until the end of the last schedule on this device.
    var range: ClosedRange<Date> {
        let now = Date()
        let status = self.appState.scheduleSummary?.status
        guard let lastDay = (status?.next ?? status?.current)?.lastDay else {
            return now...now.addingTimeInterval(60*60*24*7)
        }
        return now...max(now, lastDay.addingTimeInterval(60*60*12 - 60))
    }
    var body: some View {
        NavigationView {
            ZStack {
                GeometryReader { geo in
                    ScrollView {
                        VStack {
                            Picker(selection: self.$leaveArrive, label: Text("Leave or Arrive")) {
                                Text("Leave").tag(1)
                                Text("Arrive").tag(2)
                            }.pickerStyle(SegmentedPickerStyle()).padding(.bottom)
                            
                            TimesChooser(times: (self.leaveArrive == 1 ? leaveTimes : arriveTimes), choose: choose, geo: geo)
                            
                            ChooseCustomTime(choose: choose, range: self.range, customTime: $customTime, leaveArrive: $leaveArrive)
                        }
                        
                        
                        Spacer()
                    }.padding().navigationBarTitle("Choose Trip Time").navigationBarItems(trailing:Button(action: {
                        self.appState.timeChooser = false
                    }) {
                        Text("Done")
                            .foregroundColor(Color("TextColor"))
                    }).navigationBarTitleDisplayMode(.inline).onAppear {
                        self.leaveArrive = self.appState.timeConfig.type == .arrive ? 2 : 1
                        self.customTime = max(Date(), self.appState.timeConfig.time)
                    }
                }
                if (self.appState.toStation == nil) {
                    ChooseADestination(chooseDestinationNext: self.$chooseDestinationNext).environmentObject(self.appState)
                }
            }
        }
    }
}

struct ChooseADestination: View {
    @EnvironmentObject var appState: AppState
    @Binding var chooseDestinationNext: Bool
    var body: some View {
        ZStack {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    
                }
                
                Spacer()
            }.background(.regularMaterial).opacity(0.9)
            VStack {
                Spacer()
                
                Text("No Destination Station Specified").foregroundColor(Color("TextColor")).font(.title).bold().multilineTextAlignment(.center).padding(.bottom, 5)
                Text("Please choose a destination station before choosing a time").multilineTextAlignment(.center).foregroundColor(Color("TextColor"))
                HStack {
                    Spacer()
                    Button(action: {
                        self.chooseDestinationNext = true
                        self.appState.timeChooser = false
                    }) {
                        Image(systemName: "list.dash")
                        Text("Choose destination station")
                    }.buttonStyle(.borderedProminent).controlSize(.small).buttonBorderShape(.capsule)
                    
                    Spacer()
                }.padding()
                Spacer()
            }.padding(.horizontal)
        }
    }
}

struct ChooseCustomTime: View {
    var choose: (TripTime) -> ()
    var range: ClosedRange<Date>
    @Binding var customTime: Date
    @Binding var leaveArrive: Int
    var body: some View {
        VStack {
            HStack {
                Text("Or choose a custom time")
                    .font(.caption)
                    .foregroundColor(Color("TextColor"))
                Spacer()
            }.padding(.top)
            Divider()
            DatePicker("Specify a custom time", selection: $customTime, in: range)
                .datePickerStyle(GraphicalDatePickerStyle()).frame(maxHeight: 400).environment(\.timeZone, .bayArea)
            
            
            LargeButton("Choose", action: {
                self.choose(TripTime(type: self.leaveArrive == 1 ? .leave : .arrive, time: self.customTime))
            })
        }
    }
}

struct TimesChooser: View {
    var times: [TripTime]
    var choose: (TripTime) -> ()
    var geo: GeometryProxy
    var body: some View {
        HStack {
            TripTimeOption(times[0], choose: self.choose, size: geo.size.width / 5.2)
            Spacer()
            TripTimeOption(times[1], choose: self.choose, size: geo.size.width / 5.2)
            Spacer()
            TripTimeOption(times[2], choose: self.choose, size: geo.size.width / 5.2)
        }.padding(.bottom)
    }
}

struct TripTimeOption: View {
    let tripTime: TripTime
    let choose: (TripTime) -> ()
    let size: Double
    init(_ tripTime: TripTime, choose: @escaping (TripTime) -> (), size: Double = 60) {
        self.tripTime = tripTime
        self.choose = choose
        self.size = size
    }
    var body: some View {
        Button(action: {choose(self.tripTime)}) {
            TimeDisplayText(self.tripTime.time, mode: self.tripTime.type == .arrive ? .etd : .timeTill).foregroundColor(Color("TextColor")).frame(width: size, height: 20).padding().background(Color("CardBG"), in: Capsule()).overlay(Capsule().strokeBorder(Color("CardBorder"), lineWidth: 1.5)).contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct LargeButton: View {
    let text: String
    let action: () -> ()
    init(_ text: String, action: @escaping () -> ()) {
        self.text = text
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(self.text).frame(maxWidth: 400).font(.headline)
        }.tint(.accentColor).buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
    }
}
