//
//  ScheduleRefresher.swift
//  Arrival
//

import ArrivalCore
import BackgroundTasks
import UIKit

/// Gets BART's new schedule about once a day while the app isn't open, so that it is there before it is needed.
@MainActor
enum ScheduleRefresher {
    /// Also in Arrival-Info.plist.
    static let task = "com.ronanfuruta.arrival.schedule"
    private static let interval: TimeInterval = 24 * 60 * 60
    /// When the last check didn't work.
    private static let retryInterval: TimeInterval = 60 * 60
    
    /// Call before the app finishes launching, because iOS doesn't allow it later.
    static func register() {
        // SwiftUI's `backgroundTask` can't do this kind, which gets minutes instead of seconds
        BGTaskScheduler.shared.register(forTaskWithIdentifier: self.task, using: .main) {task in
            MainActor.assumeIsolated {
                self.run(task)
            }
        }
    }
    /// Call when the app goes off screen.
    static func close() {
        let application = UIApplication.shared
        var time = UIBackgroundTaskIdentifier.invalid
        let end = {
            application.endBackgroundTask(time)
            time = .invalid
        }
        time = application.beginBackgroundTask(expirationHandler: end)
        Task {
            await self.schedule()
            end()
        }
    }
    private static func run(_ task: BGTask) {
        var isDone = false
        let finish = {(success: Bool) in
            guard !isDone else {
                return
            }
            isDone = true
            task.setTaskCompleted(success: success)
        }
        let work = Task {
            finish(await self.refresh())
        }
        task.expirationHandler = {
            work.cancel()
            // Not everything stops right away, and iOS doesn't wait. A schedule only replaces another once it is complete
            Task { @MainActor in
                finish(false)
            }
        }
    }
    /// - Returns: whether BART could be asked.
    private static func refresh() async -> Bool {
        // First, so that there is another one even if this runs out of time
        await self.schedule()
        let manager = ArrivalDataManager.shared
        do {
            let changed = try await manager.checkForUpdates(onStage: {_ in})
            await manager.finishSaving()
            if (changed && !Task.isCancelled) {
                await WidgetPublisher.publish()
            }
        } catch {
            print("error updating schedule in the background", error)
            Usage.fail(.schedule, error)
            return false
        }
        // Again, now that it is known when the last check was
        await self.schedule()
        return true
    }
    /// Asks for the next time. iOS decides when it really happens.
    private static func schedule() async {
        let checked = await ArrivalDataManager.shared.lastScheduleCheck() ?? .distantPast
        let request = BGProcessingTaskRequest(identifier: self.task)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = max(checked + self.interval, .now + self.retryInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("error scheduling schedule update", error)
        }
    }
}
