//
//  AuthorizeLocationView.swift
//  Arrival
//

import SwiftUI

/// Takes the place of the trains when there is no station to show them for.
/// Explains why Arrival wants the location before iOS asks for it.
struct AuthorizeLocationView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openURL) var openURL
    
    private var title: String {
        switch self.appState.locationAccess {
        case .notAsked:
            return "Find Your Closest Station"
        case .denied:
            return "No Departure Station Specified"
        case .allowed:
            return "Couldn't Find Your Location"
        }
    }
    private var buttonTitle: String {
        switch self.appState.locationAccess {
        case .notAsked:
            return "use location"
        case .denied:
            return "open settings"
        case .allowed:
            return "try again"
        }
    }
    
    var body: some View {
        ScrollView {
            VStack {
                Image(systemName: self.appState.locationAccess == .notAsked ? "location.circle.fill" : "exclamationmark.octagon.fill").font(.system(size: 100)).symbolRenderingMode(.hierarchical).padding().foregroundColor(self.appState.locationAccess == .notAsked ? Color("ArrivalBlue") : .yellow).accessibilityHidden(true)
                Text(self.title).font(.title2).bold()
                // Side by side when there is room, which there may not be with large text
                ViewThatFits {
                    HStack {
                        self.buttons
                    }
                    VStack {
                        self.buttons
                    }
                }.padding(.top).padding(.bottom, 5)
                Text("Arrival uses your location to show trains from the closest station, and how long it takes to get to each station.").font(.caption)
                if (self.appState.locationAccess == .denied) {
                    Text("To allow it, choose Location in Arrival's settings.").font(.caption).padding(.top, 1)
                }
            }.padding().frame(maxWidth: .infinity).multilineTextAlignment(.center).foregroundColor(Color("TextColor"))
        }
    }
    @ViewBuilder
    private var buttons: some View {
        Button(action: {
            if (self.appState.locationAccess == .denied) {
                // iOS only asks once, so it has to be changed in Settings after that
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    self.openURL(settings)
                }
            } else {
                self.appState.useLocation()
            }
        }) {
            Label(self.buttonTitle, systemImage: "location.fill.viewfinder")
        }.buttonStyle(.borderedProminent).controlSize(.small).buttonBorderShape(.capsule)
        Text("or").font(.subheadline)
        Button(action: {
            self.appState.fromStationChooser = true
        }) {
            Label("choose station", systemImage: "list.dash")
        }.buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule).disabled(self.appState.stations.isEmpty)
    }
}

struct AuthorizeLocationView_Previews: PreviewProvider {
    static var previews: some View {
        AuthorizeLocationView().environmentObject(AppState())
    }
}
