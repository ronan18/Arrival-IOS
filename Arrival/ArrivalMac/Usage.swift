//
//  Usage.swift
//  ArrivalMac
//

import ArrivalLive
import Foundation

/// The Mac app doesn't count anything. This is only for what it shares with the iPhone app, which asks the server for the
/// times of its kind of build.
enum Usage {
    static let channel: UsageChannel = {
        #if DEBUG
        return .development
        #else
        // Only apps that didn't come from Apple have this
        if (FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile").path)) {
            return .development
        }
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? .testflight : .appstore
        #endif
    }()
    static func count(_ feature: UsageFeature) {}
}
