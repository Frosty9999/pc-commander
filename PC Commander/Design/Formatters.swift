//
//  Formatters.swift
//  PC Commander
//

import Foundation

enum Fmt {
    static func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, value)
        var index = 0
        while v >= 1024, index < units.count - 1 {
            v /= 1024
            index += 1
        }
        return index == 0
            ? String(format: "%.0f %@", v, units[index])
            : String(format: "%.1f %@", v, units[index])
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        bytes(bytesPerSecond) + "/s"
    }

    static func uptime(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    static func eta(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0, seconds < 86_400 * 99 else { return "—" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return "\(hours)h \(minutes)m left" }
        if minutes > 0 { return "\(minutes)m \(secs)s left" }
        return "\(secs)s left"
    }

    static func percent(_ fraction: Double) -> String {
        String(format: "%.0f%%", min(1, max(0, fraction)) * 100)
    }
}
