//
//  ArrivalLegal.swift
//  Arrival
//

import SwiftUI

struct ArrivalLegal: View {
    var body: some View {
        VStack(alignment: .center, spacing: 4) {
            Text("Arrival is created by **[Ronan Furuta](https://ronanfuruta.com/?r=arrivalInApp)**")
                .font(.footnote)
            Text("By using Arrival you agree to \n **[Privacy Policy](https://arrival.city/privacypolicy)** and **[Terms of Service](https://arrival.city/termsofservice)**").tint(Color("TextColor"))
                .font(.caption2)
        }.multilineTextAlignment(.center)
    }
}
