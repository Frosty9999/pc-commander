//
//  PCClient.swift
//  PC Commander
//

import Foundation

/// Talks to the Python agent running on the PC.
struct PCClient {
    let baseURL: URL
    let token: String

    // MARK: - Address handling

    /// Accepts "100.64.0.5:8765", "http://100.64.0.5:8765", a bare host, or a
    /// tunnel URL such as "https://pc.example.ts.net".
    /// Without a port, http uses the agent's 8765 and https keeps its standard 443.
    /// The agent itself only speaks plain http, so an https URL on a raw IP
    /// address (which can't be a Funnel hostname) is treated as http on 8765.
    static func makeBaseURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        guard var components = URLComponents(string: text) else { return nil }
        if components.scheme != "http" && components.scheme != "https" { return nil }
        guard let host = components.host, !host.isEmpty else { return nil }
        if components.scheme == "https", isIPLiteral(host) {
            // The agent speaks plain http on every port, and a raw IP can't be
            // a Funnel hostname, so drop https for IP addresses.
            components.scheme = "http"
            if components.port == nil || components.port == 443 {
                components.port = 8765
            }
        } else if components.port == nil && components.scheme == "http" {
            components.port = 8765
        }
        return components.url
    }

    /// True for IPv4 literals and anything with a colon (IPv6).
    private static func isIPLiteral(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3
                && part.allSatisfy(\.isNumber)
                && (Int(part) ?? 256) <= 255
        }
    }

    /// Turns URLSession errors into messages that name the usual cause.
    private static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return "TLS failed: the agent speaks plain http. Use http://<PC address>:8765, or run Tailscale Funnel for an https address."
            case .timedOut:
                return "The PC didn't answer in time. Make sure it is awake and the agent is running."
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                return "Can't reach that address. Check the PC is on and the agent is running."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    /// The bare error message the agent sent with a status code, if any.
    static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["error"] as? String
    }

    /// Names the feature that lives behind each endpoint, so a 404 can say what
    /// needs a newer agent instead of a bare "not found".
    static func featureName(for path: String) -> String? {
        let cleaned = path.split(separator: "/").joined(separator: "/")
        if cleaned.hasPrefix("api/files") {
            if cleaned.contains("download") { return "file downloads and zip downloads" }
            if cleaned.contains("search") { return "file and content search" }
            if cleaned.contains("preview") { return "file preview" }
            if cleaned.contains("save") { return "editing text files" }
            if cleaned.contains("usage") { return "disk usage" }
            if cleaned.contains("upload") { return "file upload" }
            if cleaned.contains("rename") { return "file rename" }
            if cleaned.contains("delete") { return "file delete" }
            if cleaned.contains("move") { return "file move" }
            if cleaned.contains("mkdir") { return "folder creation" }
            return "the Files browser"
        }
        switch cleaned {
        case "api/status": return "live stats"
        case "api/downloads": return "downloads monitoring"
        case "api/config": return "PC configuration and compatibility info"
        case "api/processes": return "the process list"
        case "api/processes/kill": return "ending processes"
        case "api/screenshot": return "screenshots and the live screen"
        case "api/displays": return "display selection"
        case "api/mouse": return "pointer and touchpad control"
        case "api/keyboard": return "keyboard control"
        case "api/timer": return "the sleep timer"
        case "api/timer/cancel": return "the sleep timer"
        case "api/awake": return "keep awake"
        case "api/clipboard": return "clipboard sync"
        case "api/clipboard/history": return "clipboard history"
        case "api/volume": return "the volume slider"
        case "api/audio/outputs": return "audio output switching"
        case "api/brightness": return "the brightness slider"
        case "api/startup": return "startup app management"
        case "api/recycle-bin/empty": return "emptying the Recycle Bin"
        case "api/torrents/control": return "torrent pause and resume"
        case "api/shortcuts": return "launch button management"
        case "api/agent/update": return "updating the agent from the app"
        case "api/activity": return "the activity log"
        case "api/action": return "remote actions"
        default: return nil
        }
    }

    // MARK: - Requests

    private func request(_ path: String, method: String = "GET", body: Data? = nil, query: [URLQueryItem]? = nil, contentType: String? = nil, timeout: TimeInterval = 6) async throws -> Data {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if let query {
            components?.queryItems = query
        }
        guard let url = components?.url else {
            throw PCError.badAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(token, forHTTPHeaderField: "X-PC-Token")
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw PCError.transport(Self.describe(error))
        }

        guard let http = response as? HTTPURLResponse else {
            throw PCError.transport("No response from the PC.")
        }
        if http.statusCode == 401 { throw PCError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.errorMessage(in: data)
            if http.statusCode == 404 {
                let feature = Self.featureName(for: path)
                let what = feature.map { "\"\($0)\"" } ?? "this feature"
                let detail = message.map { " (agent said: \($0))" } ?? ""
                throw PCError.server("The PC's agent is an older version and doesn't support \(what) yet. Run the setup command on the PC to update the agent.\(detail)")
            }
            if let message {
                throw PCError.server(message)
            }
            throw PCError.server("PC returned status \(http.statusCode).")
        }
        return data
    }

    func ping() async throws {
        let _ = try await request("/api/ping")
    }

    func status() async throws -> ServerSnapshot {
        let data = try await request("/api/status")
        return try decode(ServerSnapshot.self, from: data)
    }

    func downloads() async throws -> DownloadsResponse {
        let data = try await request("/api/downloads")
        return try decode(DownloadsResponse.self, from: data)
    }

    func config() async throws -> ServerInfo {
        let data = try await request("/api/config")
        return try decode(ServerInfo.self, from: data)
    }

    func processes() async throws -> ProcessesResponse {
        let data = try await request("/api/processes")
        return try decode(ProcessesResponse.self, from: data)
    }

    func killProcess(pid: Int, name: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["pid": pid, "name": name])
        let data = try await request("/api/processes/kill", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not end the process.") }
        return decoded.message ?? "Ended"
    }

    /// The PC's displays (one entry on a single-monitor PC), primary first.
    func displays() async throws -> [DisplayInfo] {
        let data = try await request("/api/displays")
        return try decode(DisplaysResponse.self, from: data).displays
    }

    /// The latest capture of one display of the PC's screen.
    func screenshot() async throws -> Data {
        try await request("/api/screenshot")
    }

    /// JPEG capture of one display (0 is the primary/first).
    func screenshot(display: Int) async throws -> Data {
        try await request(
            "/api/screenshot",
            query: [URLQueryItem(name: "display", value: String(display))]
        )
    }

    /// Sends a mouse command: move, click or scroll.
    func mouse(_ payload: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await request("/api/mouse", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Mouse command failed.") }
    }

    /// Sends a keyboard command: type text or press a key / shortcut.
    func keyboard(_ payload: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await request("/api/keyboard", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Keyboard command failed.") }
    }

    /// Lists a folder inside the agent's configured file roots. nil = default root.
    func listFiles(path: String?) async throws -> FileListing {
        let query = path.map { [URLQueryItem(name: "path", value: $0)] }
        let data = try await request("/api/files", query: query)
        return try decode(FileListing.self, from: data)
    }

    /// Downloads a file from inside the agent's configured file roots.
    func downloadFile(path: String, timeout: TimeInterval = 6) async throws -> Data {
        try await request(
            "/api/files/download",
            query: [URLQueryItem(name: "path", value: path)],
            timeout: timeout
        )
    }

    /// Finds files and folders under the PC's file roots: by name, or (mode "content")
    /// text files whose contents contain the query.
    func searchFiles(query: String, limit: Int = 50, mode: String = "name") async throws -> SearchResponse {
        let data = try await request(
            "/api/files/search",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "mode", value: mode),
            ],
            timeout: 25
        )
        return try decode(SearchResponse.self, from: data)
    }

    /// Reads the start of a text file inside the agent's file roots, capped in size.
    func previewTextFile(path: String, maxBytes: Int = 262_144) async throws -> FileTextPreview {
        let data = try await request(
            "/api/files/preview",
            query: [
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "max_bytes", value: String(maxBytes)),
            ]
        )
        return try decode(FileTextPreview.self, from: data)
    }

    /// Writes new contents to a text file inside the agent's roots; the agent keeps a .bak copy.
    func saveTextFile(path: String, text: String) async throws -> SaveTextResponse {
        let body = try JSONSerialization.data(withJSONObject: ["path": path, "text": text])
        let data = try await request("/api/files/save", method: "POST", body: body, timeout: 30)
        let decoded = try decode(SaveTextResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not save the file.") }
        return decoded
    }

    /// Pauses or resumes one qBittorrent torrent, by its hash.
    func controlTorrent(hash: String, action: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["hash": hash, "action": action])
        let data = try await request("/api/torrents/control", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not control the torrent.") }
        return decoded.message ?? "Done"
    }

    /// Renames a file or folder inside the agent's file roots.
    func renameFile(path: String, newName: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["path": path, "name": newName])
        let data = try await request("/api/files/rename", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not rename that item.") }
        return decoded.message ?? "Renamed"
    }

    /// Sizes of the biggest entries inside a folder under the agent's file roots.
    func folderUsage(path: String?) async throws -> UsageResponse {
        let query = path.map { [URLQueryItem(name: "path", value: $0)] }
        let data = try await request("/api/files/usage", query: query, timeout: 20)
        return try decode(UsageResponse.self, from: data)
    }

    /// Creates a new folder inside a folder under the agent's file roots.
    func createFolder(name: String, in folder: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["path": folder, "name": name])
        let data = try await request("/api/files/mkdir", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not create that folder.") }
        return decoded.message ?? "Folder created"
    }

    /// Moves a file or folder into another folder inside the agent's file roots.
    func moveFile(path: String, destination: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["path": path, "destination": destination])
        let data = try await request("/api/files/move", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not move that item.") }
        return decoded.message ?? "Moved"
    }

    /// Deletes a file or folder inside the agent's file roots.
    func deleteFile(path: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["path": path])
        let data = try await request("/api/files/delete", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not delete that item.") }
        return decoded.message ?? "Deleted"
    }

    /// Sends a file from the phone into a folder inside the agent's file roots.
    /// With unique, an existing file of the same name is never overwritten.
    func uploadFile(name: String, folder: String, data: Data, unique: Bool = false) async throws -> UploadResponse {
        var query = [
            URLQueryItem(name: "path", value: folder),
            URLQueryItem(name: "name", value: name),
        ]
        if unique {
            query.append(URLQueryItem(name: "unique", value: "1"))
        }
        let response = try await request(
            "/api/files/upload",
            method: "POST",
            body: data,
            query: query,
            contentType: "application/octet-stream",
            timeout: 60
        )
        let decoded = try decode(UploadResponse.self, from: response)
        if !decoded.ok { throw PCError.server(decoded.error ?? "The upload failed.") }
        return decoded
    }

    /// Current sleep timer state on the PC.
    func timerStatus() async throws -> TimerStatus {
        let data = try await request("/api/timer")
        return try decode(TimerStatus.self, from: data)
    }

    /// Schedules sleep or shutdown after a delay, in seconds.
    func setTimer(action: String, delaySeconds: Int) async throws -> TimerStatus {
        let body = try JSONSerialization.data(withJSONObject: [
            "action": action,
            "delay_seconds": delaySeconds,
        ])
        let data = try await request("/api/timer", method: "POST", body: body)
        let decoded = try decode(TimerResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not set the timer.") }
        return decoded.timer ?? TimerStatus(active: false, action: nil, remaining: 0, total: 0, endsAt: nil)
    }

    /// Cancels the active sleep timer, if any.
    func cancelTimer() async throws -> TimerStatus {
        let data = try await request("/api/timer/cancel", method: "POST", body: Data("{}".utf8))
        let decoded = try decode(TimerResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not cancel the timer.") }
        return decoded.timer ?? TimerStatus(active: false, action: nil, remaining: 0, total: 0, endsAt: nil)
    }

    /// Recent actions taken from the phone, as recorded by the agent.
    func activity(limit: Int = 50) async throws -> ActivityResponse {
        let data = try await request("/api/activity", query: [URLQueryItem(name: "limit", value: String(limit))])
        return try decode(ActivityResponse.self, from: data)
    }

    /// Whether the PC is being held out of sleep right now.
    func keepAwakeStatus() async throws -> AwakeStatus {
        let data = try await request("/api/awake")
        return try decode(AwakeStatus.self, from: data)
    }

    /// Turns keep-awake on or off.
    func setKeepAwake(on: Bool) async throws -> AwakeStatus {
        let body = try JSONSerialization.data(withJSONObject: ["on": on])
        let data = try await request("/api/awake", method: "POST", body: body)
        let decoded = try decode(AwakeResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not change keep-awake.") }
        return decoded.awake ?? AwakeStatus(active: on, since: nil)
    }

    /// The PC's master output volume, 0–100.
    func volume() async throws -> Int {
        let data = try await request("/api/volume")
        return try decode(VolumeStatus.self, from: data).volume
    }

    /// The PC's active playback devices and which one is the default.
    func audioOutputs() async throws -> AudioOutputsResponse {
        let data = try await request("/api/audio/outputs")
        return try decode(AudioOutputsResponse.self, from: data)
    }

    /// Switches the PC's default playback device.
    @discardableResult
    func setAudioOutput(id: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["id": id])
        let data = try await request("/api/audio/outputs", method: "POST", body: body)
        let decoded = try decode(AudioOutputSetResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not switch the output device.") }
        return decoded.message ?? "Switched output"
    }

    /// Sets the PC's master output volume, 0–100.
    func setVolume(_ percent: Int) async throws -> Int {
        let body = try JSONSerialization.data(withJSONObject: ["volume": percent])
        let data = try await request("/api/volume", method: "POST", body: body)
        let decoded = try decode(VolumeResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not set the volume.") }
        return decoded.volume ?? percent
    }

    /// The PC's display brightness, or nil when it has no adjustable display.
    func brightness() async throws -> Int? {
        let data = try await request("/api/brightness")
        let status = try decode(BrightnessStatus.self, from: data)
        return status.available ? status.brightness : nil
    }

    /// Empties the PC's Recycle Bin and returns what the agent reported.
    func emptyRecycleBin() async throws -> String {
        let data = try await request("/api/recycle-bin/empty", method: "POST", body: Data("{}".utf8))
        let decoded = try decode(RecycleBinResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not empty the Recycle Bin.") }
        return decoded.message ?? "Recycle Bin emptied"
    }

    /// Programs Windows starts at login, with their enabled state.
    func startupItems() async throws -> [StartupItem] {
        let data = try await request("/api/startup")
        return try decode(StartupResponse.self, from: data).items
    }

    /// Enables or disables one startup entry.
    func setStartupItem(id: String, enabled: Bool) async throws -> Bool {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "enabled": enabled])
        let data = try await request("/api/startup", method: "POST", body: body)
        let decoded = try decode(StartupUpdateResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not change that startup item.") }
        return decoded.enabled ?? enabled
    }

    /// Sets the PC's display brightness, 0–100.
    func setBrightness(_ percent: Int) async throws -> Int {
        let body = try JSONSerialization.data(withJSONObject: ["brightness": percent])
        let data = try await request("/api/brightness", method: "POST", body: body)
        let decoded = try decode(BrightnessResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not set the brightness.") }
        return decoded.brightness ?? percent
    }

    /// The text currently on the PC's clipboard.
    func clipboard() async throws -> String {
        let data = try await request("/api/clipboard")
        return try decode(ClipboardResponse.self, from: data).text
    }

    /// Recent clipboard texts remembered by the agent, newest first.
    func clipboardHistory(limit: Int = 20) async throws -> [ClipboardHistoryItem] {
        let data = try await request(
            "/api/clipboard/history",
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return try decode(ClipboardHistoryResponse.self, from: data).items
    }

    /// Copies text to the PC's clipboard.
    func setClipboard(text: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["text": text])
        let data = try await request("/api/clipboard", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not copy to the PC's clipboard.") }
    }

    /// Full list of whitelisted apps and commands with their targets.
    func shortcuts() async throws -> ShortcutsResponse {
        let data = try await request("/api/shortcuts")
        return try decode(ShortcutsResponse.self, from: data)
    }

    /// Compares the agent's version with the latest one published on GitHub.
    func checkAgentUpdate() async throws -> AgentUpdateInfo {
        let data = try await request("/api/agent/update", timeout: 25)
        return try decode(AgentUpdateInfo.self, from: data)
    }

    /// Asks the PC's agent to download the latest version and restart itself.
    func updateAgent() async throws -> AgentUpdateResult {
        let data = try await request(
            "/api/agent/update",
            method: "POST",
            body: Data("{}".utf8),
            timeout: 40
        )
        let decoded = try decode(AgentUpdateResult.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "The agent could not update itself.") }
        return decoded
    }

    /// Adds, renames or removes a whitelisted app/command on the PC.
    func updateShortcut(_ payload: [String: Any]) async throws -> ShortcutsResponse {
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await request("/api/shortcuts", method: "POST", body: body)
        let decoded = try decode(ShortcutUpdateResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Could not update the shortcut.") }
        return ShortcutsResponse(apps: decoded.apps ?? [], commands: decoded.commands ?? [])
    }

    func action(_ name: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["action": name])
        let data = try await request("/api/action", method: "POST", body: body)
        let decoded = try decode(ActionResponse.self, from: data)
        if !decoded.ok { throw PCError.server(decoded.error ?? "Action failed.") }
        return decoded.message ?? "Done"
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PCError.transport("Unexpected reply from the PC.")
        }
    }
}
