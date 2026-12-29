//
//  DownloadLiveActivity.swift
//  PC Commander
//

import ActivityKit
import Foundation

/// Starts, updates and ends the downloads Live Activity from the app's polling.
@MainActor
enum DownloadLiveActivity {
    private static let staleAfter: TimeInterval = 30

    /// Called after each downloads poll. Shows the fastest active transfer, or
    /// ends the activity when nothing is downloading.
    static func sync(downloads: [DownloadItem], host: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let active = downloads.filter { !$0.isRecent }
        guard let current = active.max(by: { $0.rate < $1.rate }) else {
            endAll()
            return
        }

        let state = DownloadActivityAttributes.ContentState(
            name: current.name,
            rate: current.rate,
            fraction: current.fraction,
            size: current.size,
            done: current.doneBytes
        )
        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(staleAfter)
        )

        if let activity = Activity<DownloadActivityAttributes>.activities.first {
            Task { await activity.update(content) }
        } else {
            let attributes = DownloadActivityAttributes(host: host)
            Task {
                _ = try? await Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
            }
        }
    }

    static func endAll() {
        for activity in Activity<DownloadActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
