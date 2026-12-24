//
//  PhoneLink.swift
//  ArrivalWatch
//

import Foundation
import WatchConnectivity

/// Talks to the app on the phone.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let session = WCSession.default
    /// Gets everything from the phone, also when it comes too late for whoever asked.
    @MainActor var onReply: (WatchReply) -> () = {_ in}
    
    /// Called when the phone comes close.
    @MainActor var onReach: () -> () = {}
    
    func start() {
        self.session.delegate = self
        self.session.activate()
    }
    /// Whether the phone is close by. Its app doesn't have to be open.
    var isReachable: Bool {
        return self.session.activationState == .activated && self.session.isReachable
    }
    /// Asks the phone for something, and gives what it says to `onReply`.
    /// - Returns: whether it answered in time.
    func ask(_ request: WatchRequest, atMost seconds: Double) async -> Bool {
        guard self.isReachable else {
            return false
        }
        let once = Once()
        return await withCheckedContinuation({continuation in
            self.session.sendMessage(WatchCoding.pack(request), replyHandler: {message in
                let reply = WatchCoding.unpack(WatchReply.self, from: message)
                Task { @MainActor in
                    if let reply = reply {
                        self.onReply(reply)
                    }
                    if (once.isFirst()) {
                        continuation.resume(returning: reply?.state != nil || reply?.board != nil)
                    }
                }
            }, errorHandler: {error in
                print("error asking the phone", error)
                if (once.isFirst()) {
                    continuation.resume(returning: false)
                }
            })
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if (once.isFirst()) {
                    continuation.resume(returning: false)
                }
            }
        })
    }
    /// Tells the phone something as soon as it is there again.
    func queue(_ request: WatchRequest) {
        self.session.transferUserInfo(WatchCoding.pack(request))
    }
    private func receive(_ context: [String: Any]) {
        guard let state = WatchCoding.unpack(WatchState.self, from: context) else {
            return
        }
        Task { @MainActor in
            self.onReply(WatchReply(state: state))
        }
    }
    
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        // What came in while this wasn't running
        self.receive(session.receivedApplicationContext)
    }
    func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else {
            return
        }
        Task { @MainActor in
            self.onReach()
        }
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        self.receive(applicationContext)
    }
}

/// An answer and a timeout can come at the same time, but only one of them counts.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false
    func isFirst() -> Bool {
        return self.lock.withLock {
            defer {
                self.isDone = true
            }
            return !self.isDone
        }
    }
}
