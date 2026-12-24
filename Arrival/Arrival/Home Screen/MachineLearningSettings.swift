//
//  MachineLearningSettings.swift
//  Arrival
//

import SwiftUI
import ArrivalCore

struct MachineLearningSettings: View {
    @EnvironmentObject var appState: AppState
    @State var directionChoices = 0
    @State var destinationChoices = 0
    @State var resetDirections = false
    @State var resetDestinations = false
    @AppStorage(SiriSharing.key) var shareWithSiri = true
    
    func countChoices() async {
        self.directionChoices = await SuggestionService.shared.directionCount
        self.destinationChoices = await SuggestionService.shared.destinationCount
    }
    var body: some View {
        Form {
            Section {
                Text("Arrival uses on device machine learning to suggest and show BART information to you. To protect your privacy, this happens on your device, and what it learns never leaves it.").font(.subheadline)
            }
            Section(header: Text("Direction Filter"), footer: Text("Predicts which train direction you are most likely to want at a station and shows it first.").foregroundColor(.gray)) {
                SettingsRow("Direction choices", self.directionChoices.formatted())
                Button(role: .destructive, action: {
                    self.resetDirections = true
                }) {
                    Text("Reset direction suggestions")
                }.foregroundColor(.red).confirmationDialog("Reset direction suggestions? This action cannot be undone.", isPresented: self.$resetDirections, titleVisibility: .visible) {
                    Button("Reset direction suggestions", role: .destructive) {
                        Task {
                            await SuggestionService.shared.resetDirections()
                            await WidgetPublisher.publish(forgetting: true)
                            await self.countChoices()
                        }
                    }
                }
            }
            Section(header: Text("Destinations"), footer: Text("Predicts which station you are most likely to travel to and puts it at the top of the list. Widgets also use this to show the trips you usually take.").foregroundColor(.gray)) {
                SettingsRow("Destination choices", self.destinationChoices.formatted())
                Button(role: .destructive, action: {
                    self.resetDestinations = true
                }) {
                    Text("Reset destination suggestions")
                }.foregroundColor(.red).confirmationDialog("Reset destination suggestions? This action cannot be undone.", isPresented: self.$resetDestinations, titleVisibility: .visible) {
                    Button("Reset destination suggestions", role: .destructive) {
                        Task {
                            await SuggestionService.shared.resetDestinations()
                            await self.appState.updateStationSuggestions()
                            await WidgetPublisher.publish(forgetting: true)
                            await self.countChoices()
                        }
                    }
                }
            }
            if #available(iOS 27.0, *) {
                Section(header: Text("Siri"), footer: Text("Shares the stations and trips you choose with iOS, so Siri and Spotlight can suggest them. Turning this off also removes what was already shared.").foregroundColor(.gray)) {
                    Toggle("Siri suggestions", isOn: self.$shareWithSiri).onChange(of: self.shareWithSiri, perform: {isOn in
                        if (!isOn) {
                            Task {
                                await SiriSharing.forget()
                            }
                        }
                    })
                }
            }
        }.foregroundColor(Color("TextColor")).navigationTitle("Machine Learning").task {
            await self.countChoices()
        }
    }
}
