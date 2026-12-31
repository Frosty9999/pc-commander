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
    var gpu: GPUInfo?
    var cursor: CursorPosition?
    var nowPlaying: NowPlaying?
    var time: Double

    enum CodingKeys: String, CodingKey {
        case online, host, os, uptime, cpu, cores, disks, network, battery, gpu, cursor, time
        case nowPlaying = "now_playing"
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
        case memoryPercent = "memory_percent"
    }
}

struct CursorPosition: Codable, Equatable {
    var x: Int
    var y: Int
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

struct GPUInfo: Codable, Equatable {
    var name: String
    var percent: Double
    var memoryUsed: Double
    var memoryTotal: Double

    var memoryPercent: Double {
        memoryTotal > 0 ? memoryUsed / memoryTotal * 100 : 0
    }

    enum CodingKeys: String, CodingKey {
        case name, percent
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
    }
}

struct NowPlaying: Codable, Equatable {
    var title: String
    var artist: String
}

struct DownloadsResponse: Codable, Equatable {
    var items: [DownloadItem]
    var time: Double
    var recent: [DownloadItem]?
    var todayBytes: Double?
    var todayFiles: Int?

    enum CodingKeys: String, CodingKey {
        case items, time, recent
        case todayBytes = "today_bytes"
        case todayFiles = "today_files"
    }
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
    var paused: Bool?
    var source: String
    var modified: Double?

    /// 0...1 when the source reports progress, otherwise nil (indeterminate).
    var fraction: Double? {
        if let progress { return min(1, max(0, progress)) }
        return nil
    }

    var doneBytes: Double { done ?? 0 }

    var isTorrent: Bool { source == "qbittorrent" }

    /// A file that finished downloading recently, listed for reference.
    var isRecent: Bool { source == "recent" }

    var isPaused: Bool {
        if let paused { return paused }
        guard let state = state?.lowercased() else { return false }
        return state.contains("paused") || state.contains("stopped")
    }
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

    var isText: Bool {
        let textExtensions: Set<String> = [
            "txt", "md", "markdown", "log", "json", "xml", "yaml", "yml", "csv", "tsv",
            "ini", "cfg", "conf", "toml", "js", "ts", "jsx", "tsx", "swift", "py", "sh",
            "bat", "cmd", "ps1", "html", "htm", "css", "sql", "rst",
        ]
        return textExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isPDF: Bool {
        (name as NSString).pathExtension.lowercased() == "pdf"
    }

    var isVideo: Bool {
        let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]
        return videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isAudio: Bool {
        let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "aif", "aiff", "flac", "caf"]
        return audioExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isMedia: Bool { isVideo || isAudio }

    enum CodingKeys: String, CodingKey {
        case name, path, size, modified
        case isDir = "is_dir"
    }
}

struct FileTextPreview: Codable, Equatable {
    var name: String
    var size: Double
    var truncated: Bool
    var text: String
}

struct FileListing: Codable, Equatable {
    var path: String
    var parent: String?
    var roots: [String]
    var entries: [FileEntry]
}

struct SearchResult: Codable, Equatable, Identifiable, Hashable {
    var name: String
    var path: String
    var folder: String
    var isDir: Bool
    var size: Double
    var modified: Double
    /// Set for content searches: the 1-based line and a short snippet around the hit.
    var line: Int?
    var snippet: String?

    var id: String { path }

    var isImage: Bool {
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "tiff", "tif"]
        return imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isText: Bool {
        let textExtensions: Set<String> = [
            "txt", "md", "markdown", "log", "json", "xml", "yaml", "yml", "csv", "tsv",
            "ini", "cfg", "conf", "toml", "js", "ts", "jsx", "tsx", "swift", "py", "sh",
            "bat", "cmd", "ps1", "html", "htm", "css", "sql", "rst",
        ]
        return textExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isPDF: Bool {
        (name as NSString).pathExtension.lowercased() == "pdf"
    }

    var isVideo: Bool {
        let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]
        return videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isAudio: Bool {
        let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "aif", "aiff", "flac", "caf"]
        return audioExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    var isMedia: Bool { isVideo || isAudio }

    enum CodingKeys: String, CodingKey {
        case name, path, folder, size, modified, line, snippet
        case isDir = "is_dir"
    }
}

struct SearchResponse: Codable, Equatable {
    var query: String
    var items: [SearchResult]
    var truncated: Bool
}

struct UsageEntry: Codable, Equatable, Identifiable {
    var name: String
    var path: String
    var isDir: Bool
    var size: Double

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name, path, size
        case isDir = "is_dir"
    }
}

struct UsageResponse: Codable, Equatable {
    var path: String
    var name: String
    var total: Double
    var entries: [UsageEntry]
    var truncated: Bool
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

struct AwakeStatus: Codable, Equatable {
    var active: Bool
    var since: Double?
}

struct AwakeResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var awake: AwakeStatus?
}

struct ClipboardResponse: Codable {
    var text: String
}

struct ClipboardHistoryItem: Codable, Equatable, Identifiable {
    var id: Int
    var text: String
    var time: Double
    var source: String
}

struct ClipboardHistoryResponse: Codable, Equatable {
    var items: [ClipboardHistoryItem]
}

struct VolumeStatus: Codable, Equatable {
    var volume: Int
}

struct VolumeResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var volume: Int?
}

struct AudioOutputDevice: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var active: Bool
}

struct AudioOutputsResponse: Codable, Equatable {
    var devices: [AudioOutputDevice]
    var active: String
}

struct AudioOutputSetResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var active: String?
}

struct BrightnessStatus: Codable, Equatable {
    var available: Bool
    var brightness: Int?
}

struct BrightnessResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var brightness: Int?
}

struct StartupItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var command: String
    var location: String
    var source: String
    var enabled: Bool
}

struct StartupResponse: Codable, Equatable {
    var items: [StartupItem]
}

struct StartupUpdateResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var enabled: Bool?
}

struct RecycleBinResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var count: Int?
    var size: Double?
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

struct ScreenSize: Codable, Equatable {
    var width: Int
    var height: Int
}

struct DisplayInfo: Codable, Equatable, Identifiable {
    var index: Int
    var name: String
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var primary: Bool

    var id: Int { index }
}

struct DisplaysResponse: Codable, Equatable {
    var displays: [DisplayInfo]
}

struct ServerInfo: Codable, Equatable {
    var apps: [String]
    var commands: [String]
    var host: String
    var macAddress: String?
    var screen: ScreenSize?
    /// Agent version and supported features from /api/config. Missing on old agents.
    var version: String?
    var features: [String]?

    enum CodingKeys: String, CodingKey {
        case apps, commands, host, screen, version, features
        case macAddress = "mac_address"
    }
}

struct ActionResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
}

/// The agent's version compared with the one published on GitHub.
struct AgentUpdateInfo: Codable, Equatable {
    var current: String
    var latest: String
    var available: Bool
    var url: String?
}

/// The agent's reply after downloading the latest version and restarting.
struct AgentUpdateResult: Codable, Equatable {
    var ok: Bool
    var current: String?
    var latest: String?
    var updated: Bool?
    var message: String?
    var error: String?
}

struct ActivityItem: Codable, Equatable, Identifiable {
    var id: Int
    var time: Double
    var action: String
    var ok: Bool
    var detail: String?
}

struct ActivityResponse: Codable, Equatable {
    var items: [ActivityItem]
    var time: Double
}

struct UploadResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var name: String?
    var path: String?
    var size: Double?
}

struct SaveTextResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var name: String?
    var size: Double?
    var backup: String?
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
