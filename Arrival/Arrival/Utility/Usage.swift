//
//  Usage.swift
//  Arrival
//

import ArrivalLive
import Foundation
import MetricKit
import UIKit

/// Counts which features are used, which trips are taken and what goes wrong, and now and then sends the counts to
/// Arrival's own server. They don't say who someone is: see `UsageReport`.
enum Usage {
    /// On unless someone turns it off in Settings.
    static let key = "shareUsage"
    static var isOn: Bool {
        return UserDefaults.standard.object(forKey: self.key) as? Bool ?? true
    }
    private static let ledgerKey = "usageLedger"
    /// How long to save up counts for.
    private static let interval: TimeInterval = 3 * 60 * 60
    private static let queue = DispatchQueue(label: "Usage", qos: .utility)
    
    // Only used on the queue
    private static var ledger = UserDefaults.standard.data(forKey: ledgerKey).flatMap({ try? JSONDecoder().decode(UsageLedger.self, from: $0) }) ?? UsageLedger()
    private static var isSending = false
    
    private static func change(_ change: @escaping (inout UsageLedger) -> Void) {
        self.queue.async {
            guard self.isOn else {
                return
            }
            change(&self.ledger)
            self.save()
        }
    }
    private static func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self.ledger), forKey: self.ledgerKey)
    }
    
    // MARK: Counting
    
    static func count(_ feature: UsageFeature, at date: Date = .now) {
        self.count(feature: feature.rawValue, at: date)
    }
    static func count(feature name: String, at date: Date) {
        self.change({ $0.count(.feature, name, at: date) })
    }
    /// Use `ActiveTrip.mark(_:)` for a trip that is going on.
    static func count(ride: UsageRide) {
        let now = Date.now
        self.change({ $0.count(.ride, ride.rawValue, at: now) })
    }
    static func fail(_ failure: UsageFailure, _ reason: String? = nil) {
        let now = Date.now
        self.change({ $0.count(.fail, failure.rawValue + (reason.map({ "." + $0 }) ?? ""), at: now) })
    }
    /// Having no connection is normal underground, so that isn't counted.
    static func fail(_ failure: UsageFailure, _ error: Error) {
        guard let reason = self.reason(for: error) else {
            return
        }
        self.fail(failure, reason)
    }
    private static func reason(for error: Error) -> String? {
        if (error is CancellationError) {
            return nil
        }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled, .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return nil
            case .timedOut:
                return "timeout"
            default:
                return "url\(error.errorCode)"
            }
        }
        // Only what kind of error it is, since a description can have anything in it
        return String("\(type(of: error)).\((error as NSError).code)".unicodeScalars.filter({ $0.isASCII && $0 != "/" && $0.value > 32 && $0.value < 127 }).prefix(40).map(Character.init))
    }
    static func started(_ plan: LiveTripPlan) {
        let now = Date.now
        self.change({
            $0.count(.feature, UsageFeature.start.rawValue, at: now)
            $0.count(plan, at: now)
        })
    }
    static func searched(from: String, to: String, leaving: Date) {
        let now = Date.now
        self.change({ $0.count(.search, from: from, to: to, leaving: leaving, at: now) })
    }
    /// How long it took until there were trains on screen.
    static func launched(in seconds: TimeInterval) {
        let now = Date.now
        self.change({ $0.count(.launch, seconds < 1 ? "0-1" : seconds < 2 ? "1-2" : seconds < 5 ? "2-5" : "5+", at: now) })
    }
    fileprivate static func add(_ crashes: [UsageCrash]) {
        self.change({ledger in crashes.forEach({ ledger.add($0) }) })
    }
    
    // MARK: Sending
    
    /// Call when the app is on screen.
    /// - Parameter settings: how the app is set up, such as "dark.on". Counted once a day.
    static func open(settings: [String]) {
        let now = Date.now
        let system = Self.system
        self.change({ledger in
            guard ledger.open(at: now) else {
                return
            }
            ledger.count(.system, system, at: now)
            settings.forEach({ ledger.count(.setting, $0, at: now) })
        })
    }
    /// Call when the app goes away. Asks iOS for the time to send what there is.
    @MainActor
    static func close() {
        guard self.isOn else {
            return
        }
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        Task { @MainActor in
            await self.send()
            end()
        }
    }
    /// Call when the setting changes.
    static func settingChanged() {
        self.queue.async {
            guard !self.isOn else {
                return
            }
            self.ledger.clear()
            self.save()
        }
    }
    private static func send() async {
        guard let server = LiveServer.shared, let report = self.queue.sync(execute: self.take) else {
            return
        }
        var request = URLRequest(url: server.url.appendingPathComponent("usage"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(report)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let status = ((try? await self.session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
        self.queue.sync {
            // It would refuse the same again. Anything else is tried again later
            if let status = status, (200..<300).contains(status) || status == 400 || status == 413 {
                self.ledger.finish(report.id)
                self.save()
            }
            self.isSending = false
        }
    }
    private static func take() -> UsageReport? {
        guard self.isOn, !self.isSending, (self.ledger.sent?.timeIntervalSinceNow ?? -.infinity) < -self.interval || self.ledger.sending != nil else {
            return nil
        }
        guard let report = self.ledger.take(channel: self.channel, version: self.version) else {
            return nil
        }
        self.save()
        self.isSending = true
        return report
    }
    /// Without cookies or anything else that lasts.
    private static let session = URLSession(configuration: .ephemeral)
    
    // MARK: About the app
    
    private static let system: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }()
    static let version = Self.version(build: nil)
    /// Such as "4.0.0 (20231)".
    fileprivate static func version(_ version: String? = nil, build: String?) -> String {
        let info = Bundle.main.infoDictionary
        return "\(version ?? info?["CFBundleShortVersionString"] as? String ?? "?") (\(build ?? info?["CFBundleVersion"] as? String ?? "?"))"
    }
    /// Whether this is a version for testing, from TestFlight or Xcode.
    static var isTesting: Bool {
        return self.channel != .appstore
    }
    static let channel: UsageChannel = {
        #if DEBUG
        return .development
        #else
        // Only apps that didn't come from Apple have this
        if (Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil) {
            return .development
        }
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? .testflight : .appstore
        #endif
    }()
}

/// Gets crashes and hangs from iOS, which reports them the next time the app opens.
/// To try it from Xcode: Debug ▸ Simulate MetricKit Payloads.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReports()
    
    func start() {
        MXMetricManager.shared.add(self)
    }
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        Usage.add(payloads.flatMap({payload -> [UsageCrash] in
            let crashes = (payload.crashDiagnostics ?? []).map({crash -> UsageCrash in
                // Not the message of an exception, because that can have anything in it
                let reason = [crash.exceptionType.map({ Self.exception($0.intValue) }), crash.signal.map({ Self.signal($0.int32Value) })]
                return Self.crash(.crash, crash, reason: reason.compactMap({ $0 }).joined(separator: ", "), stacks: crash.callStackTree)
            })
            let hangs = (payload.hangDiagnostics ?? []).map({ Self.crash(.hang, $0, reason: "", stacks: $0.callStackTree) })
            return crashes + hangs
        }))
    }
    private static func crash(_ kind: UsageCrash.Kind, _ diagnostic: MXDiagnostic, reason: String, stacks: MXCallStackTree) -> UsageCrash {
        // Such as "iPhone OS 27.3 (24D50)"
        let system = diagnostic.metaData.osVersion.split(separator: " ").first(where: { $0.first?.isNumber == true }).map(String.init) ?? "?"
        return UsageCrash(kind: kind, version: Usage.version(diagnostic.applicationVersion, build: diagnostic.metaData.applicationBuildVersion), system: String(system.prefix(20)), reason: reason, frames: self.frames(stacks.jsonRepresentation()))
    }
    /// The calls of the thread that crashed or hung, the latest first.
    static func frames(_ json: Data) -> [String] {
        guard let file = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let stacks = (file["callStackTree"] as? [String: Any] ?? file)["callStacks"] as? [[String: Any]] else {
            return []
        }
        let stack = stacks.first(where: { $0["threadAttributed"] as? Bool == true }) ?? stacks.first
        var next = (stack?["callStackRootFrames"] as? [[String: Any]])?.first
        var frames: [String] = []
        while let frame = next, frames.count < 40 {
            let name = (frame["binaryName"] as? String ?? "?").filter({ $0.isASCII }).prefix(60)
            frames.append("\(name) \(frame["binaryUUID"] as? String ?? "?") +\(frame["offsetIntoBinaryTextSegment"] as? Int ?? 0)")
            next = (frame["subFrames"] as? [[String: Any]])?.first
        }
        return frames
    }
    private static func exception(_ type: Int) -> String {
        return [1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 5: "EXC_SOFTWARE", 6: "EXC_BREAKPOINT", 10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD"][type] ?? "EXC_\(type)"
    }
    private static func signal(_ signal: Int32) -> String {
        return [SIGABRT: "SIGABRT", SIGSEGV: "SIGSEGV", SIGBUS: "SIGBUS", SIGILL: "SIGILL", SIGTRAP: "SIGTRAP", SIGKILL: "SIGKILL"][signal] ?? "SIG\(signal)"
    }
}
