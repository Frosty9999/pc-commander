//
//  AppState.swift
//  PC Commander
//

import Foundation
import Observation
import UIKit

/// Holds the connection, polls the PC, and keeps a short history for the charts.
@MainActor
@Observable
final class AppState {
    private let defaults = UserDefaults.standard
    private let addressKey = "pc.command.er.address"
    private let tokenKey = "pc.commander.token"
    private let macKey = "pc.commander.mac"

    var address: String {
        didSet { defaults.set(address, forKey: addressKey) }
    }
    var token: String {
        didSet { defaults.set(token, forKey: tokenKey) }
    }
    /// The PC's MAC address, learned from the agent config and kept so the phone
    /// can send a Wake-on-LAN packet while the PC is offline.
    var wakeMac: String {
        didSet { defaults.set(wakeMac, forKey: macKey) }
    }

    private(set) var snapshot: ServerSnapshot?
    private(set) var downloads: [DownloadItem] = []
    private(set) var processes: [ProcessItem] = []
    private(set) var serverInfo: ServerInfo?
    private(set) var history: [CPUPoint] = []

    var isReachable = false
    var isPolling = false
    var lastError: String?
    var lastActionMessage: String?
    var wakeMessage: String?
    var processMessage: String?
    var screenshot: UIImage?
    var screenshotError: String?
    var isLoadingScreenshot = false

    private var pollTask: Task<Void, Never>?
    private var client: PCClient? {
        guard !address.isEmpty, !token.isEmpty,
              let url = PCClient.makeBaseURL(from: address) else { return nil }
        return PCClient(baseURL: url, token: token)
    }

    struct CPUPoint: Identifiable {
        let id = UUID()
        let cpu: Double
        let memory: Double
    }

    var isConfigured: Bool { !address.isEmpty && !token.isEmpty }
    var canWake: Bool { !wakeMac.isEmpty && !address.isEmpty }

    init() {
        address = defaults.string(forKey: "pc.command.er.address") ?? ""
        token = defaults.string(forKey: "pc.commander.token") ?? ""
        wakeMac = defaults.string(forKey: "pc.commander.mac") ?? ""
    }

    // MARK: - Lifecycle

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let interval: UInt64 = self?.isReachable == true ? 1_500_000_000 : 4_000_000_000
                try? await Task.sleep(nanoseconds: interval)
            }
        }
        refreshConfig()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Test the address and token, then connect.
    func connect() async -> Bool {
        guard !address.isEmpty, !token.isEmpty else {
            lastError = PCError.notConfigured.localizedDescription
            return false
        }
        guard client != nil else {
            lastError = PCError.badAddress.localizedDescription
            return false
        }
        await refresh()
        if isReachable {
            start()
        }
        return isReachable
    }

    func disconnect() {
        stop()
        snapshot = nil
        downloads = []
        processes = []
        processMessage = nil
        screenshot = nil
        screenshotError = nil
        serverInfo = nil
        history = []
        isReachable = false
        lastError = nil
        DownloadLiveActivity.endAll()
        endBackgroundWork()
    }

    // MARK: - Background execution

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// Keep polling for the extra time iOS grants after the app is backgrounded,
    /// so the Live Activity keeps updating while connected.
    func enteredBackground() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.endBackgroundWork()
        }
    }

    func enteredForeground() {
        endBackgroundWork()
    }

    func endBackgroundWork() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - Fetching

    func refresh() async {
        guard let client else {
            isReachable = false
            return
        }
        do {
            let snapshot = try await client.status()
            self.snapshot = snapshot
            isReachable = true
            lastError = nil
            wakeMessage = nil
            history.append(CPUPoint(cpu: snapshot.cpu, memory: snapshot.memoryPercent))
            if history.count > 60 { history.removeFirst(history.count - 60) }
            if let downloads = try? await client.downloads() {
                self.downloads = downloads.items
                DownloadLiveActivity.sync(downloads: downloads.items, host: snapshot.host)
            }
            if serverInfo == nil { refreshConfig() }
        } catch {
            isReachable = false
            lastError = error.localizedDescription
        }
    }

    func refreshConfig() {
        guard let client else { return }
        Task {
            if let info = try? await client.config() {
                serverInfo = info
                if let mac = info.macAddress, !mac.isEmpty {
                    wakeMac = mac
                }
            }
        }
    }

    // MARK: - Screenshot

    func captureScreenshot() async {
        guard let client else { return }
        isLoadingScreenshot = true
        screenshotError = nil
        defer { isLoadingScreenshot = false }
        do {
            let data = try await client.screenshot()
            if let image = UIImage(data: data) {
                screenshot = image
            } else {
                screenshotError = "The PC sent an image the app couldn't read."
            }
        } catch {
            screenshotError = error.localizedDescription
        }
    }

    // MARK: - Wake-on-LAN

    @discardableResult
    func wakePC() -> Bool {
        guard canWake else {
            wakeMessage = "Add the PC's MAC address as mac_address in the agent's config.json, then connect once so the app picks it up."
            return false
        }
        let targets = WakeOnLAN.broadcastTargets(for: address)
        if WakeOnLAN.send(mac: wakeMac, targets: targets) {
            wakeMessage = "Wake packet sent. The PC usually starts within a minute."
            return true
        }
        wakeMessage = "Couldn't send the wake packet. Wake-on-LAN works when the phone is on the same Wi-Fi network as the PC."
        return false
    }

    func refreshDownloads() async {
        guard let client else { return }
        do {
            let items = try await client.downloads().items
            downloads = items
            DownloadLiveActivity.sync(downloads: items, host: snapshot?.host ?? serverInfo?.host ?? "")
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Processes

    func refreshProcesses() async {
        guard let client else { return }
        do {
            processes = try await client.processes().processes
        } catch {
            processMessage = error.localizedDescription
        }
    }

    @discardableResult
    func killProcess(_ item: ProcessItem) async -> Bool {
        guard let client else { return false }
        do {
            let message = try await client.killProcess(pid: item.pid, name: item.name)
            processes.removeAll { $0.pid == item.pid }
            processMessage = message
            return true
        } catch {
            processMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func perform(_ action: String) async -> Bool {
        guard let client else { return false }
        do {
            let message = try await client.action(action)
            lastActionMessage = message
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }
}
