//
//  RideRecorder.swift
//  Arrival
//

#if DEBUG
import ArrivalCore
import ArrivalLive
import CoreLocation
import CoreMotion
import SwiftUI

/// Writes down everything the app gets to go by during a ride, with what really happens, to run it again in `RideReplayTests`.
///
/// Only in builds from Xcode. The files say where someone was, so they stay on this phone and out of its backups until someone shares them.
@MainActor
final class RideRecorder: NSObject, ObservableObject {
    static let shared = RideRecorder()
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rides")
    
    @Published private(set) var isRecording = false
    @Published private(set) var began: Date? = nil
    @Published private(set) var marks: [(time: Date, mark: RideMark)] = []
    @Published private(set) var leg: LiveTripPlan.Leg? = nil
    /// How many of each it got, to see on the train that it works.
    @Published private(set) var spots = 0
    @Published private(set) var seconds = 0
    @Published private(set) var predictions = 0
    /// Where the train is by how the phone moves. Nothing else in the app uses this.
    @Published private(set) var guess: MotionTracker.Guess? = nil
    /// The stop where the doors open next.
    @Published var next: String? = nil
    @Published private(set) var files: [URL] = []
    @Published private(set) var failure: String? = nil
    
    private var handle: FileHandle? = nil
    private var tracker: MotionTracker? = nil
    private var lastTrain: LiveTrain? = nil
    private let altimeter = CMAltimeter()
    private let motion = MotionCollector()
    /// Motion stops in the background without one of these, also once the trip is over. It asks for as little as possible, to not change what the
    /// trip itself gets.
    private let keeper = CLLocationManager()
    
    private override init() {
        super.init()
        self.keeper.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        self.keeper.pausesLocationUpdatesAutomatically = false
        self.updateFiles()
    }
    private static var now: Int {
        return Int(Date.now.timeIntervalSince1970)
    }
    
    // MARK: Files
    
    func updateFiles() {
        let found = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        self.files = found.filter({ $0.pathExtension == "jsonl" }).sorted(by: { $0.lastPathComponent > $1.lastPathComponent })
    }
    func delete(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        self.updateFiles()
    }
    private static func newFile() throws -> URL {
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        var folder = self.folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .bayArea
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let file = self.folder.appendingPathComponent("Ride \(formatter.string(from: .now)).jsonl")
        // Rides go on while the phone is locked
        try Data().write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        return file
    }
    private func write(_ line: RideRecording.Line) {
        guard self.isRecording, let data = line.encoded() else {
            return
        }
        do {
            try self.handle?.write(contentsOf: data)
        } catch {
            self.failure = "Can't write: \(error.localizedDescription)"
        }
    }
    
    // MARK: Recording
    
    func start() {
        guard !self.isRecording else {
            return
        }
        do {
            self.handle = try FileHandle(forWritingTo: try Self.newFile())
        } catch {
            self.failure = "Can't start: \(error.localizedDescription)"
            return
        }
        (self.failure, self.began, self.marks, self.leg, self.lastTrain) = (nil, .now, [], nil, nil)
        (self.spots, self.seconds, self.predictions, self.guess, self.tracker, self.next) = (0, 0, 0, nil, nil, nil)
        self.isRecording = true
        self.write(.init(time: Self.now, note: "\(Self.model), iOS \(UIDevice.current.systemVersion)"))
        if ([.authorizedWhenInUse, .authorizedAlways].contains(self.keeper.authorizationStatus)) {
            self.keeper.allowsBackgroundLocationUpdates = true
            self.keeper.startUpdatingLocation()
        }
        self.motion.start {[weak self] time, samples in
            Task { @MainActor in
                self?.add(samples, at: time)
            }
        }
        if (CMAltimeter.isRelativeAltitudeAvailable()) {
            self.altimeter.startRelativeAltitudeUpdates(to: .main) {[weak self] data, _ in
                guard let pressure = data?.pressure.doubleValue else {
                    return
                }
                MainActor.assumeIsolated {
                    // It comes in kPa
                    self?.write(.init(time: Self.now, pressure: (pressure * 1000).rounded() / 100))
                }
            }
        }
        self.updateFiles()
    }
    func stop() {
        guard self.isRecording else {
            return
        }
        self.motion.stop()
        self.altimeter.stopRelativeAltitudeUpdates()
        self.keeper.stopUpdatingLocation()
        self.keeper.allowsBackgroundLocationUpdates = false
        self.isRecording = false
        try? self.handle?.close()
        self.handle = nil
        self.updateFiles()
    }
    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
    
    /// Call for the train someone is on or waits for.
    func follow(_ leg: LiveTripPlan.Leg) {
        guard self.isRecording, self.leg != leg else {
            return
        }
        let isSame = self.leg?.trip == leg.trip && self.leg?.day == leg.day && self.leg?.stops.map(\.station) == leg.stops.map(\.station)
        self.leg = leg
        let usual = RideSharing.shared.settings.usual
        self.write(.init(time: Self.now, leg: leg, usual: usual))
        if (!isSame) {
            self.tracker = MotionTracker(leg: leg, usual: usual)
            self.guess = nil
            self.lastTrain = nil
            self.next = leg.stops.first(where: { $0.departs > Self.now })?.station ?? leg.to.station
        }
    }
    func add(_ spots: [LiveSpot]) {
        guard self.isRecording, self.leg != nil else {
            return
        }
        for spot in spots {
            self.write(.init(time: Self.now, spot: spot))
        }
        self.spots += spots.count
    }
    /// - Parameter train: what BART says, without anything from phones.
    func add(_ train: LiveTrain?) {
        guard self.isRecording, let train = train, train != self.lastTrain else {
            return
        }
        self.lastTrain = train
        self.predictions += 1
        self.write(.init(time: Self.now, train: train))
    }
    private func add(_ samples: [SIMD3<Double>], at time: Int) {
        guard self.isRecording else {
            return
        }
        self.write(.init(time: time, samples: MotionSecond.pack(samples)))
        self.seconds += 1
        if let second = MotionSecond(time: time, samples: samples) {
            self.tracker?.add(second)
        }
    }
    /// Has the guess go on from the last good location.
    func update(_ estimator: RideEstimator?) {
        guard self.isRecording, self.tracker != nil else {
            return
        }
        if let estimator = estimator {
            self.tracker?.follow(estimator)
        }
        self.tracker?.update(to: Self.now)
        if (self.tracker?.guess != self.guess) {
            self.guess = self.tracker?.guess
        }
    }
    
    // MARK: What really happens
    
    func mark(_ kind: RideMark.Kind) {
        guard self.isRecording else {
            return
        }
        let mark = RideMark(kind, station: kind == .opened ? self.next : nil)
        self.write(.init(time: Self.now, mark: mark))
        self.marks.append((.now, mark))
        if (kind == .opened), let stops = self.leg?.stops, let index = stops.firstIndex(where: { $0.station == self.next }), index + 1 < stops.count {
            self.next = stops[index + 1].station
        }
    }
    func undo() {
        guard let last = self.marks.popLast() else {
            return
        }
        self.write(.init(time: Self.now, mark: RideMark(.undo)))
        if (last.mark.kind == .opened) {
            self.next = last.mark.station
        }
    }
}

/// Measures how the phone moves, away from the main thread, and hands it on every second.
private final class MotionCollector: @unchecked Sendable {
    private let manager = CMMotionManager()
    /// One at a time, so nothing else touches what is collected.
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var second = 0
    private var samples: [SIMD3<Double>] = []
    
    func start(_ done: @escaping @Sendable (Int, [SIMD3<Double>]) -> ()) {
        guard self.manager.isDeviceMotionAvailable else {
            return
        }
        self.manager.deviceMotionUpdateInterval = 1 / Double(MotionSecond.rate)
        // Which way is north doesn't matter, only which way is up
        self.manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: self.queue) {[self] motion, _ in
            guard let motion = motion else {
                return
            }
            let time = Int(Date.now.timeIntervalSince1970)
            if (time != self.second) {
                if (!self.samples.isEmpty) {
                    done(self.second + 1, self.samples)
                }
                (self.second, self.samples) = (time, [])
            }
            self.samples.append(Self.level(motion))
        }
    }
    func stop() {
        self.manager.stopDeviceMotionUpdates()
        self.queue.addOperation {
            self.samples = []
        }
    }
    /// In m/s², with the third number up, however the phone is held.
    private static func level(_ motion: CMDeviceMotion) -> SIMD3<Double> {
        // This turns the ground's directions into the phone's, so its columns do the opposite
        let turn = motion.attitude.rotationMatrix, push = motion.userAcceleration
        return 9.81 * SIMD3(turn.m11 * push.x + turn.m21 * push.y + turn.m31 * push.z, turn.m12 * push.x + turn.m22 * push.y + turn.m32 * push.z, turn.m13 * push.x + turn.m23 * push.y + turn.m33 * push.z)
    }
}

/// Starts and stops recording, and is where to say what the train does.
struct RideRecorderScreen: View {
    @ObservedObject private var recorder = RideRecorder.shared
    @ObservedObject private var trip = ActiveTrip.shared
    
    private func name(_ station: String?) -> String {
        return self.recorder.leg?.stops.first(where: { $0.station == station })?.name ?? "the station"
    }
    var body: some View {
        List {
            if (self.recorder.isRecording) {
                self.buttons
                self.progress
            }
            Section(footer: Text(self.recorder.isRecording ? "Say what happens right when it does. Keep recording until you're off the train." : "Start a trip first, then record from before the train leaves. This saves your location and how your phone moves, only on this phone.")) {
                Button(self.recorder.isRecording ? "Stop Recording" : "Start Recording", role: self.recorder.isRecording ? .destructive : nil) {
                    self.recorder.isRecording ? self.recorder.stop() : self.recorder.start()
                }
                if let failure = self.recorder.failure {
                    Text(failure).foregroundColor(.red)
                }
            }
            if (!self.recorder.isRecording && !self.recorder.files.isEmpty) {
                Section(header: Text("Recordings"), footer: Text("Only share these with someone who may know where you were.")) {
                    ForEach(self.recorder.files, id: \.self) {file in
                        ShareLink(item: file) {
                            Label(file.deletingPathExtension().lastPathComponent, systemImage: "square.and.arrow.up")
                        }
                    }.onDelete {indexes in
                        for file in indexes.map({ self.recorder.files[$0] }) {
                            self.recorder.delete(file)
                        }
                    }
                }
            }
        }.navigationTitle("Record Rides").navigationBarTitleDisplayMode(.inline)
    }
    private var buttons: some View {
        Section {
            Button {
                self.recorder.mark(.opened)
            } label: {
                Label("Doors opened at \(self.name(self.recorder.next))", systemImage: "door.left.hand.open").frame(maxWidth: .infinity, minHeight: 56)
            }.buttonStyle(.borderedProminent).disabled(self.recorder.leg == nil)
            Button {
                self.recorder.mark(.moved)
            } label: {
                Label("Train started moving", systemImage: "tram.fill").frame(maxWidth: .infinity, minHeight: 56)
            }.buttonStyle(.bordered)
            Button {
                self.recorder.mark(.halted)
            } label: {
                Label("Stopped between stations", systemImage: "pause.fill").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered)
            if let leg = self.recorder.leg {
                Picker("Next station", selection: self.$recorder.next) {
                    ForEach(leg.stops, id: \.station) {stop in
                        Text(stop.name).tag(Optional(stop.station))
                    }
                }
            } else {
                Text("Waiting for a trip").foregroundColor(.secondary)
            }
            if let last = self.recorder.marks.last {
                Button("Undo “\(self.describe(last.mark))”") {
                    self.recorder.undo()
                }
            }
            Button("I missed something, don't count this ride", role: .destructive) {
                self.recorder.mark(.unsure)
            }
        }.listRowSeparator(.hidden)
    }
    private func describe(_ mark: RideMark) -> String {
        switch mark.kind {
        case .opened:
            return "doors opened at \(self.name(mark.station))"
        case .moved:
            return "started moving"
        case .halted:
            return "stopped between stations"
        case .unsure:
            return "don't count this ride"
        case .undo:
            return "undo"
        }
    }
    private var progress: some View {
        Section(header: Text("What it knows"), footer: Text("The guess is only by how your phone moves since the last good location. The app doesn't use it yet.")) {
            if let began = self.recorder.began {
                HStack {
                    Text("Recording for")
                    Spacer()
                    Text(began, style: .timer).monospacedDigit()
                }
            }
            SettingsRow("Seconds of motion", "\(self.recorder.seconds)")
            SettingsRow("Locations", "\(self.recorder.spots)")
            SettingsRow("News from BART", "\(self.recorder.predictions)")
            SettingsRow("Next stop in the app", self.trip.status?.nextStop ?? "-")
            if let guess = self.recorder.guess, let stops = self.recorder.leg?.stops {
                SettingsRow("Guess by motion", "\(guess.isStanding ? "at " : "")\(stops[guess.stop].name), \(Int((guess.chance * 100).rounded()))%")
            }
        }
    }
}

/// Opens that during a trip.
struct RideRecordButton: View {
    @ObservedObject private var recorder = RideRecorder.shared
    @State private var isShown = false
    var body: some View {
        Button {
            self.isShown = true
        } label: {
            Label(self.recorder.isRecording ? "Recording this ride" : "Record this ride", systemImage: "record.circle").font(.subheadline.bold()).foregroundColor(self.recorder.isRecording ? .red : .secondary).frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.plain).sheet(isPresented: self.$isShown) {
            NavigationStack {
                RideRecorderScreen().toolbar {
                    Button("Done") {
                        self.isShown = false
                    }
                }
            }
        }
    }
}
#endif
