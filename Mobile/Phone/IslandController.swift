import ActivityKit
import Foundation
import UIKit

@MainActor
enum IslandController {
    static var supported: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    // Keep lock-screen content aggregate-only. A disabled toggle also ends
    // activities left over from a previous launch of this app.
    static func show(_ frame: MobileFrame?, enabled: Bool) async {
        let current = Activity<IslandAttributes>.activities
        let working = frame?.tasks.filter { $0.state == "working" } ?? []
        let waiting = max(frame?.tasks.filter { $0.state == "waiting" }.count ?? 0,
                          frame?.events.filter { $0.canRespond(at:Date()) }.count ?? 0)
        guard enabled, supported, let frame, frame.fresh(), !working.isEmpty || waiting > 0 else {
            for activity in current { await activity.end(nil,dismissalPolicy:.immediate) }
            return
        }
        let state = IslandAttributes.ContentState(working:working.count,waiting:waiting,since:working.map(\.since).min())
        let content = ActivityContent(state:state,staleDate:frame.sampled + 52)
        if let activity = current.first {
            for duplicate in current.dropFirst() { await duplicate.end(nil,dismissalPolicy:.immediate) }
            if activity.content.state != state || (activity.content.staleDate ?? .distantPast) < frame.sampled + 32 {
                await activity.update(content)
            }
        } else if UIApplication.shared.applicationState == .active {
            _ = try? Activity.request(attributes:IslandAttributes(),content:content,pushType:nil)
        }
    }
}
