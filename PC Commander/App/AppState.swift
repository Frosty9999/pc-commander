//
//  AppState.swift
//  PC Commander
//

import Foundation
import Observation
import UIKit
import WidgetKit

/// Holds the connection, polls the PC, and keeps a short history for the charts.
@MainActor
@Observable
final class AppState {
    private let defaults = UserDefaults.standard
    private let addressKey = "pc.command.er.address"
    private let tokenKey = "pc.commander.token"
    private let macKey = "pc.commander.mac"

    var address: String {
        didSet {
            defaults.set(address, forKey: addressKey)
            syncWidgetConnection()
        }
    }
    var token: String {
        didSet {
            defaults.set(token, forKey: tokenKey)
            syncWidgetConnection()
        }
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
    private(set) var shortcuts = ShortcutsResponse(apps: [], commands: [])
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
    var mouseError: String?
    var keyboardError: String?
    var timerStatus: TimerStatus?
    var timerFetchedAt = Date()
    var timerMessage: String?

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
        syncWidgetConnection()
    }

    // MARK: - Widget sharing

    private let widgetDefaults = UserDefaults(suiteName: "group.com.organizationName.PC-Commander.shared")
    private var lastWidgetOnline: Bool?

    private func syncWidgetConnection() {
        widgetDefaults?.set(PCClient.makeBaseURL(from: address)?.absoluteString ?? "", forKey: "pc.widget.baseURL")
        widgetDefaults?.set(token, forKey: "pc.widget.token")
    }

    private func syncWidgetSnapshot(_ snapshot: ServerSnapshot?, online: Bool) {
        if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
            widgetDefaults?.set(data, forKey: "pc.widget.snapshot")
            widgetDefaults?.set(snapshot.host, forKey: "pc.widget.host")
        }
        widgetDefaults?.set(online, forKey: "pc.widget.online")
        widgetDefaults?.set(Date(), forKey: "pc.widget.updated")
        if lastWidgetOnline != online {
            lastWidgetOnline = online
            WidgetCenter.shared.reloadAllTimelines()
        }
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
        widgetDefaults?.removeObject(forKey: "pc.widget.snapshot")
        widgetDefaults?.removeObject(forKey: "pc.widget.host")
        syncWidgetSnapshot(nil, online: false)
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
            syncWidgetSnapshot(snapshot, online: true)
            if let timer = try? await client.timerStatus() {
                timerStatus = timer
                timerFetchedAt = Date()
            }
        } catch {
            isReachable = false
            lastError = error.localizedDescription
            syncWidgetSnapshot(nil, online: false)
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

    // MARK: - Mouse (touchpad)

    private var pendingMoveX: Double = 0
    private var pendingMoveY: Double = 0
    private var moveFlushScheduled = false
    private var moveSending = false
    private var scrollRemainder: Double = 0

    /// Touchpad dragging: points on the phone, scaled to PC cursor pixels and
    /// flushed about every 16 ms so the network isn't hit on every touch event.
    func queueMouseMove(dx: Double, dy: Double) {
        pendingMoveX += dx
        pendingMoveY += dy
        scheduleMoveFlush()
    }

    private func scheduleMoveFlush() {
        guard !moveFlushScheduled, !moveSending else { return }
        moveFlushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)
            await self?.flushMouseMove()
        }
    }

    private func flushMouseMove() async {
        moveFlushScheduled = false
        let dx = pendingMoveX * 2.5
        let dy = pendingMoveY * 2.5
        pendingMoveX = 0
        pendingMoveY = 0
        guard abs(dx) >= 1 || abs(dy) >= 1 else { return }
        moveSending = true
        await sendMouse(["command": "move", "dx": dx, "dy": dy])
        moveSending = false
        if pendingMoveX != 0 || pendingMoveY != 0 {
            scheduleMoveFlush()
        }
    }

    /// Two-finger drag: every 24 points of vertical travel becomes one wheel notch.
    func queueScroll(dy: Double) {
        scrollRemainder += dy
        let notches = Int(scrollRemainder / 24)
        guard notches != 0 else { return }
        scrollRemainder -= Double(notches) * 24
        Task { await sendMouse(["command": "scroll", "dy": notches]) }
    }

    func mouseClick(_ button: String) {
        Task { await sendMouse(["command": "click", "button": button]) }
    }

    private func sendMouse(_ payload: [String: Any]) async {
        guard let client else { return }
        do {
            try await client.mouse(payload)
            mouseError = nil
        } catch {
            mouseError = error.localizedDescription
        }
    }

    // MARK: - Keyboard

    @discardableResult
    func typeText(_ text: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.keyboard(["command": "text", "text": text])
            keyboardError = nil
            return true
        } catch {
            keyboardError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func pressKey(_ key: String, modifiers: [String] = []) async -> Bool {
        guard let client else { return false }
        var payload: [String: Any] = ["command": "key", "key": key]
        if !modifiers.isEmpty { payload["modifiers"] = modifiers }
        do {
            try await client.keyboard(payload)
            keyboardError = nil
            return true
        } catch {
            keyboardError = error.localizedDescription
            return false
        }
    }

    // MARK: - Files

    func fileListing(path: String?) async throws -> FileListing {
        guard let client else { throw PCError.notConfigured }
        return try await client.listFiles(path: path)
    }

    func downloadFile(path: String) async throws -> Data {
        guard let client else { throw PCError.notConfigured }
        return try await client.downloadFile(path: path)
    }

    // MARK: - Sleep timer

    @discardableResult
    func setSleepTimer(action: String, minutes: Int) async -> Bool {
        guard let client else { return false }
        do {
            timerStatus = try await client.setTimer(action: action, delaySeconds: minutes * 60)
            timerFetchedAt = Date()
            timerMessage = nil
            return true
        } catch {
            timerMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func cancelSleepTimer() async -> Bool {
        guard let client else { return false }
        do {
            timerStatus = try await client.cancelTimer()
            timerFetchedAt = Date()
            timerMessage = "Sleep timer cancelled."
            return true
        } catch {
            timerMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Launch shortcuts

    func fetchShortcuts() async throws {
        guard let client else { throw PCError.notConfigured }
        let result = try await client.shortcuts()
        applyShortcuts(result)
    }

    func updateShortcut(_ payload: [String: Any]) async throws {
        guard let client else { throw PCError.notConfigured }
        let result = try await client.updateShortcut(payload)
        applyShortcuts(result)
    }

    private func applyShortcuts(_ result: ShortcutsResponse) {
        shortcuts = result
        let host = serverInfo?.host ?? snapshot?.host ?? ""
        serverInfo = ServerInfo(
            apps: result.apps.map(\.name),
            commands: result.commands.map(\.name),
            host: host,
            macAddress: serverInfo?.macAddress
        )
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
