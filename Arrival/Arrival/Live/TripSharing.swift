//
//  TripSharing.swift
//  Arrival
//

import ArrivalLive
import SwiftUI

/// Shares the trip as a link that shows others when someone gets there. The page (Arrival-Share) gets it from the server,
/// which works out the times itself, so this only has to say when the trip changes to other trains.
@MainActor
final class TripSharing: ObservableObject {
    static let shared = TripSharing()
    
    /// Where the pages are. iOS opens links to it in the app.
    static let site: URL = {
        #if DEBUG
        // For trying a page on this Mac from the simulator
        if let address = ProcessInfo.processInfo.environment["SHARE_SITE"].flatMap(URL.init(string:)) {
            return address
        }
        #endif
        return URL(string: "https://share.arrival.city")!
    }()
    
    private struct Share: Codable, Equatable {
        let id: String
        /// Only this phone has it, to change or stop the link with.
        let key: String
        var request: ShareRequest
        /// Whether the server doesn't know about the last change yet.
        var isUnsent = false
        /// Whether the trip is over, so that this can be forgotten once everything is sent.
        var isFinished = false
    }
    private struct Saved: Codable {
        var share: Share?
        /// Links to stop, until the server has heard.
        var stops: [ShareRegistration] = []
    }
    private static let key = "tripSharing"
    @Published private var saved: Saved {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(self.saved), forKey: Self.key)
        }
    }
    /// Whether the link is being made.
    @Published private(set) var isStarting = false
    /// Goes up when the trip ends, for a link that is still being made then.
    private var trips = 0
    private var isSending = false
    private var lastTry = Date.distantPast
    
    private init() {
        self.saved = UserDefaults.standard.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) ?? Saved()
    }
    
    /// Where others can see the trip, if it is shared.
    var link: URL? {
        return self.saved.share.flatMap({ $0.isFinished ? nil : Self.site.appendingPathComponent($0.id) })
    }
    
    /// Makes the link. Nil if the server can't be reached or the trip is over.
    func start() async -> URL? {
        if let link = self.link {
            return link
        }
        guard !self.isStarting, let server = LiveServer.shared, let plan = ActiveTrip.shared.plan else {
            return nil
        }
        self.isStarting = true
        defer { self.isStarting = false }
        let request = ShareRequest(channel: Usage.channel, plan: plan, began: ActiveTrip.shared.began, isCounted: Usage.isOn)
        let trip = self.trips
        guard let made = try? await server.share(request) else {
            return nil
        }
        guard trip == self.trips, let latest = ActiveTrip.shared.plan else {
            self.saved.stops.append(made)
            self.send()
            return nil
        }
        Usage.count(.share)
        self.saved.share = Share(id: made.id, key: made.key, request: request)
        self.change(to: latest)
        return self.link
    }
    /// Call when the trip goes on with other trains.
    func change(to plan: LiveTripPlan) {
        guard let share = self.saved.share, !share.isFinished, share.request.plan != plan else {
            return
        }
        self.saved.share?.request.plan = plan
        self.saved.share?.isUnsent = true
        self.lastTry = .distantPast
        self.send()
    }
    /// Takes the page away.
    func stop() {
        self.trips += 1
        guard let share = self.saved.share else {
            return
        }
        self.saved.share = nil
        self.saved.stops.append(ShareRegistration(id: share.id, key: share.key))
        self.lastTry = .distantPast
        self.send()
    }
    /// Call when someone arrives. The page goes on saying so for a while, until the server takes it away.
    func finish() {
        self.trips += 1
        self.saved.share?.isFinished = true
        self.forgetFinished()
        self.send()
    }
    private func forgetFinished() {
        if let share = self.saved.share, share.isFinished, !share.isUnsent {
            self.saved.share = nil
        }
    }
    
    /// Tells the server what it doesn't know yet. Call this now and then, because there often is no signal underground.
    func send() {
        guard !self.isSending, self.lastTry.timeIntervalSinceNow < -10, self.saved.share?.isUnsent == true || !self.saved.stops.isEmpty, let server = LiveServer.shared else {
            return
        }
        self.isSending = true
        self.lastTry = .now
        Task {
            let isDone = await self.sendAll(to: server)
            self.isSending = false
            if (isDone) {
                // Something can have changed right at the end
                self.lastTry = .distantPast
                self.send()
            }
        }
    }
    /// - Returns: whether there was an answer to everything.
    private func sendAll(to server: LiveServer) async -> Bool {
        while let stop = self.saved.stops.first {
            guard await Self.isAnswered({ try await server.stopSharing(stop) }) != nil else {
                return false
            }
            self.saved.stops.removeAll(where: { $0 == stop })
        }
        while let share = self.saved.share, share.isUnsent {
            guard let isKnown = await Self.isAnswered({ try await server.changeShare(ShareRegistration(id: share.id, key: share.key), to: share.request) }) else {
                return false
            }
            guard self.saved.share?.id == share.id else {
                continue
            }
            if (!isKnown) {
                // The server took it away, such as after 8 hours
                self.saved.share = nil
            } else if (self.saved.share?.request == share.request) {
                self.saved.share?.isUnsent = false
                self.forgetFinished()
            }
        }
        return true
    }
    /// Whether the server has that link. Nil if it has to be tried again.
    private static func isAnswered(_ request: () async throws -> Void) async -> Bool? {
        do {
            try await request()
            return true
        } catch {
            let status = (error as? URLError)?.userInfo[LiveServer.statusKey] as? Int
            return status.map({ (400..<500).contains($0) && $0 != 429 }) == true ? false : nil
        }
    }
}

/// Makes a link to the trip, and then lets someone share it again or stop that.
struct TripShareButton: View {
    @ObservedObject private var sharing = TripSharing.shared
    @State private var sheet: Link? = nil
    @State private var hasFailed = false
    private struct Link: Identifiable {
        let url: URL
        var id: URL {
            return self.url
        }
    }
    
    var body: some View {
        Group {
            if let link = self.sharing.link {
                Menu {
                    Button {
                        self.sheet = Link(url: link)
                    } label: {
                        Label("Share again", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        self.sharing.stop()
                    } label: {
                        Label("Stop sharing", systemImage: "xmark.circle")
                    }
                } label: {
                    self.icon(isOn: true)
                }.accessibilityLabel("Sharing your arrival time")
            } else {
                Button {
                    Task {
                        if let link = await self.sharing.start() {
                            self.sheet = Link(url: link)
                        } else if (ActiveTrip.shared.plan != nil) {
                            self.hasFailed = true
                        }
                    }
                } label: {
                    self.icon(isOn: false)
                }.disabled(self.sharing.isStarting).accessibilityLabel("Share arrival time")
            }
        }.buttonStyle(.plain).sheet(item: self.$sheet) {link in
            ShareSheet(url: link.url).presentationDetents([.medium, .large]).ignoresSafeArea()
        }.alert("Can't share your trip", isPresented: self.$hasFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Arrival couldn't make a link. Try again when you have a signal.")
        }
    }
    private func icon(isOn: Bool) -> some View {
        ZStack {
            if (self.sharing.isStarting) {
                ProgressView()
            } else {
                Image(systemName: "square.and.arrow.up").font(.headline).offset(y: -1.5) // Looks too low otherwise
            }
        }.frame(width: 44, height: 44).foregroundColor(isOn ? .white : Color("TextColor")).background(isOn ? Color("ArrivalBlue") : Color("TextColor").opacity(0.1), in: Circle()).contentShape(Circle())
    }
}

/// `ShareLink` needs the link before someone taps it, and this one is only made then.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        return UIActivityViewController(activityItems: [self.url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
