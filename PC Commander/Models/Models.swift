//
//  Models.swift
//  PC Commander
//

import Foundation

struct ServerSnapshot: Codable, Equatable {
    var online: Bool
    var host: String
    var os: String
    var uptime: Double
    var cpu: Double
    var cores: Int
    var memoryUsed: Double
    var memoryTotal: Double
    var memoryPercent: Double
    var disks: [DiskInfo]
    var network: NetworkInfo
    var battery: BatteryInfo?
    var time: Double

    enum CodingKeys: String, CodingKey {
        case online, host, os, uptime, cpu, cores, disks, network, battery, time
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
        case memoryPercent = "memory_percent"
    }
}

struct DiskInfo: Codable, Equatable, Identifiable {
    var mount: String
    var used: Double
    var total: Double

    var id: String { mount }
    var fraction: Double { total > 0 ? used / total : 0 }
}

struct NetworkInfo: Codable, Equatable {
    var rxRate: Double
    var txRate: Double

    enum CodingKeys: String, CodingKey {
        case rxRate = "rx_rate"
        case txRate = "tx_rate"
    }
}

struct BatteryInfo: Codable, Equatable {
    var percent: Int
    var plugged: Bool
}

struct DownloadsResponse: Codable, Equatable {
    var items: [DownloadItem]
    var time: Double
}

struct DownloadItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var size: Double
    var done: Double?
    var progress: Double?
    var rate: Double
    var eta: Double?
    var state: String?
    var source: String

    /// 0...1 when the source reports progress, otherwise nil (indeterminate).
    var fraction: Double? {
        if let progress { return min(1, max(0, progress)) }
        return nil
    }

    var doneBytes: Double { done ?? 0 }

    var isTorrent: Bool { source == "qbittorrent" }
}

struct ProcessesResponse: Codable, Equatable {
    var processes: [ProcessItem]
    var time: Double
}

struct FileEntry: Codable, Equatable, Identifiable, Hashable {
    var name: String
    var path: String
    var isDir: Bool
    var size: Double
    var modified: Double

    var id: String { path }

    var isImage: Bool {
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "tiff", "tif"]
        return imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    enum CodingKeys: String, CodingKey {
        case name, path, size, modified
        case isDir = "is_dir"
    }
}

struct FileListing: Codable, Equatable {
    var path: String
    var parent: String?
    var roots: [String]
    var entries: [FileEntry]
}

struct TimerStatus: Codable, Equatable {
    var active: Bool
    var action: String?
    var remaining: Double
    var total: Double
    var endsAt: Double?

    enum CodingKeys: String, CodingKey {
        case active, action, remaining, total
        case endsAt = "ends_at"
    }
}

struct TimerResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var timer: TimerStatus?
}

struct ShortcutItem: Codable, Equatable, Identifiable, Hashable {
    var name: String
    var target: String

    var id: String { name }
}

struct ShortcutsResponse: Codable, Equatable {
    var apps: [ShortcutItem]
    var commands: [ShortcutItem]
}

struct ShortcutUpdateResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var apps: [ShortcutItem]?
    var commands: [ShortcutItem]?
}

struct ProcessItem: Codable, Equatable, Identifiable {
    var pid: Int
    var name: String
    var memory: Double
    var cpu: Double

    var id: Int { pid }
}

struct ServerInfo: Codable, Equatable {
    var apps: [String]
    var commands: [String]
    var host: String
    var macAddress: String?

    enum CodingKeys: String, CodingKey {
        case apps, commands, host
        case macAddress = "mac_address"
    }
}

struct ActionResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
}

enum PCError: LocalizedError {
    case notConfigured
    case badAddress
    case unauthorized
    case server(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "No PC configured yet."
        case .badAddress: return "That address doesn't look right."
        case .unauthorized: return "The PC rejected the pairing token."
        case .server(let m): return m
        case .transport(let m): return m
        }
    }
}
