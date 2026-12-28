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
    static func makeBaseURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        guard var components = URLComponents(string: text) else { return nil }
        if components.scheme != "http" && components.scheme != "https" { return nil }
        guard let host = components.host, !host.isEmpty else { return nil }
        if components.port == nil && components.scheme == "http" {
            components.port = 8765
        }
        return components.url
    }

    // MARK: - Requests

    private func request(_ path: String, method: String = "GET", body: Data? = nil, query: [URLQueryItem]? = nil) async throws -> Data {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if let query {
            components?.queryItems = query
        }
        guard let url = components?.url else {
            throw PCError.badAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 6
        request.setValue(token, forHTTPHeaderField: "X-PC-Token")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw PCError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw PCError.transport("No response from the PC.")
        }
        if http.statusCode == 401 { throw PCError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            if let action = try? JSONDecoder().decode(ActionResponse.self, from: data),
               let message = action.error {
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

    /// JPEG capture of the PC's primary display, over the same authenticated connection.
    func screenshot() async throws -> Data {
        try await request("/api/screenshot")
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
    func downloadFile(path: String) async throws -> Data {
        try await request("/api/files/download", query: [URLQueryItem(name: "path", value: path)])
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

    /// Full list of whitelisted apps and commands with their targets.
    func shortcuts() async throws -> ShortcutsResponse {
        let data = try await request("/api/shortcuts")
        return try decode(ShortcutsResponse.self, from: data)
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
