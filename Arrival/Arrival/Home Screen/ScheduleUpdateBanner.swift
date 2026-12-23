//
//  ScheduleUpdateBanner.swift
//  Arrival
//

import SwiftUI
import ArrivalGTFS

/// Shows when the schedule stored on this device is being downloaded or replaced.
/// Routine checks that find nothing new aren't shown.
struct ScheduleUpdateBanner: View {
    enum Style {
        /// Takes up much of the screen, for when there isn't much else to look at.
        case large
        /// Floats over the trains.
        case floating
    }
    let update: ScheduleUpdate
    let style: Style
    
    /// Whether there is anything to show for this.
    static func isShown(_ update: ScheduleUpdate) -> Bool {
        switch update {
        case .working(.downloading), .working(.installing), .updated:
            return true
        case .idle, .loading, .failed, .working(.checking):
            return false
        }
    }
    var body: some View {
        switch update {
        case .working(.downloading(let progress)):
            self.card("Downloading Schedule", icon: "arrow.down.circle.fill", color: Color("ArrivalBlue"), progress: progress)
        case .working(.installing):
            self.card("Updating Schedule", icon: "gearshape.circle.fill", color: Color("ArrivalBlue"), progress: nil)
        case .updated:
            self.card("Schedule Updated", icon: "checkmark.circle.fill", color: .green, progress: 1)
        case .idle, .loading, .failed, .working(.checking):
            EmptyView()
        }
    }
    
    /// Stays the same size from start to finish, so a quick download doesn't make the screen jump around.
    /// - Parameter progress: nil when there is no telling how long it will take.
    @ViewBuilder
    private func card(_ title: String, icon: String, color: Color, progress: Double?) -> some View {
        switch self.style {
        case .large:
            self.background(VStack(spacing: 10) {
                self.icon(icon, size: 60, color: color)
                Text(title).font(.title2).bold()
                Text("Arrival keeps BART's schedule on your device, so it works offline too.").font(.subheadline).multilineTextAlignment(.center)
                self.progress(progress, color: color).padding(.top, 5)
            }.padding(.vertical, 10)).padding([.horizontal, .top])
        case .floating:
            HStack(spacing: 10) {
                // A fixed size keeps it in place as the icon changes
                self.icon(icon, size: 22, color: color).frame(width: 26, height: 26)
                Text(title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                if let progress = progress {
                    Text("\(Int(progress * 100))%").font(.headline).monospacedDigit()
                } else {
                    ProgressView()
                }
            }.foregroundColor(Color("TextColor")).padding(.horizontal, 14).frame(height: 46).modifier(Glass(shape: Capsule())).padding(.horizontal).accessibilityElement(children: .combine).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    private func icon(_ name: String, size: CGFloat, color: Color) -> some View {
        Image(systemName: name).font(.system(size: size)).symbolRenderingMode(.hierarchical).foregroundColor(color).accessibilityHidden(true)
    }
    private func progress(_ progress: Double?, color: Color) -> some View {
        HStack(spacing: 10) {
            if let progress = progress {
                ProgressView(value: min(max(progress, 0), 1)).tint(color)
                Text("\(Int(progress * 100))%").font(.subheadline.bold()).monospacedDigit().frame(width: 50, alignment: .trailing)
            } else {
                ProgressView()
            }
        }.frame(height: 22)
    }
    private func background<Content: View>(_ content: Content) -> some View {
        content.foregroundColor(Color("TextColor")).padding().frame(maxWidth: .infinity).card().accessibilityElement(children: .combine)
    }
}

/// Liquid Glass, or the closest thing to it before iOS 26.
struct Glass<Background: SwiftUI.Shape>: ViewModifier {
    let shape: Background
    /// Whether it reacts to being touched.
    var isInteractive = false
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(self.isInteractive), in: self.shape)
        } else {
            content.background(.ultraThinMaterial, in: self.shape).shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        }
    }
}
