//
//  DownloadActivityAttributes.swift
//  PC Commander
//
//  Shared attributes type for the downloads Live Activity.
//  The same file exists in the widget extension target.
//

import ActivityKit
import Foundation

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var name: String
        var rate: Double
        var fraction: Double?
        var size: Double
        var done: Double
    }

    /// Name of the PC shown in the activity.
    var host: String
}
