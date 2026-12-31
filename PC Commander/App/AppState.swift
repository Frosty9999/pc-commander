//
//  AppState.swift
//  PC Commander
//

import Foundation
import Observation
import UIKit
import WidgetKit

/// Control Center control kinds, matching the widget extension.
enum WidgetControlKind {
    static let lock = "PCCommanderLockControl"
    static let keepAwake = "PCCommanderKeepAwakeControl"
}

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
    private(set) var recentDownloads: [DownloadItem] = []
    private(set) var todayDownloadBytes: Double = 0
    private(set) var todayDownloadFiles: Int = 0
    private(set) var downloadSpeedHistory: [Double] = []
    private(set) var processes: [ProcessItem] = []
    private(set) var serverInfo: ServerInfo?
    private(set) var shortcuts = ShortcutsResponse(apps: [], commands: [])
    let pinnedControls = PinnedControlsStore()
    private(set) var activity: [ActivityItem] = []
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
    var activityError: String?
    private(set) var awakeActive = false
    var awakeError: String?
    var clipboardFromPC: String?
    var clipboardMessage: String?
    var clipboardError: String?
    var isLoadingClipboard = false
    private(set) var clipboardHistory: [ClipboardHistoryItem] = []
    var clipboardHistoryError: String?
    /// Displays reported by the PC, primary first; the empty list means unknown.
    private(set) var displays: [DisplayInfo] = []
    /// Which display the screenshot and live screen capture.
    var selectedDisplay = 0
    var torrentMessage: String?
    private(set) var torrentBusyID: String?
    var volume = 0
    var volumeError: String?
    private var volumeSendAt = Date.distantPast
    private var volumeSendTask: Task<Void, Never>?
    private(set) var audioOutputs: [AudioOutputDevice] = []
    var audioOutputError: String?
    var isSwitchingOutput = false
    var brightness = 0
    private(set) var brightnessAvailable: Bool?
    var brightnessError: String?
    private var brightnessSendAt = Date.distantPast
    private var brightnessSendTask: Task<Void, Never>?
    private(set) var startupItems: [StartupItem] = []
    var startupError: String?
    private(set) var startupBusyID: String?
    var recycleMessage: String?
    var recycleError: String?
    var isEmptyingRecycleBin = false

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
    private var lastWidgetAwake: Bool?

    private func syncWidgetConnection() {
        widgetDefaults?.set(PCClient.makeBaseURL(from: address)?.absoluteString ?? "", forKey: "pc.widget.baseURL")
        widgetDefaults?.set(token, forKey: "pc.widget.token")
    }

    /// Mirrors keep-awake into the shared App Group so the Control Center
    /// toggle shows it, and reloads the control when the value changes.
    private func syncWidgetAwake(_ on: Bool) {
        widgetDefaults?.set(on, forKey: "pc.widget.awake")
        if lastWidgetAwake != on {
            lastWidgetAwake = on
            ControlCenter.shared.reloadControls(ofKind: WidgetControlKind.keepAwake)
        }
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
        recentDownloads = []
        todayDownloadBytes = 0
        todayDownloadFiles = 0
        downloadSpeedHistory = []
        processes = []
        activity = []
        activityError = nil
        awakeActive = false
        awakeError = nil
        clipboardFromPC = nil
        clipboardMessage = nil
        clipboardError = nil
        clipboardHistory = []
        clipboardHistoryError = nil
        displays = []
        selectedDisplay = 0
        torrentMessage = nil
        torrentBusyID = nil
        volume = 0
        volumeError = nil
        volumeSendTask?.cancel()
        volumeSendTask = nil
        audioOutputs = []
        audioOutputError = nil
        isSwitchingOutput = false
        brightness = 0
        brightnessAvailable = nil
        brightnessError = nil
        brightnessSendTask?.cancel()
        brightnessSendTask = nil
        startupItems = []
        startupError = nil
        startupBusyID = nil
        recycleMessage = nil
        recycleError = nil
        isEmptyingRecycleBin = false
        processMessage = nil
        screenshot = nil
        screenshotError = nil
        serverInfo = nil
        history = []
        isReachable = false
        lastError = nil
        agentUpdateInfo = nil
        agentUpdateMessage = nil
        agentUpdateError = nil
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
                applyDownloads(downloads)
            }
            if serverInfo == nil { refreshConfig() }
            syncWidgetSnapshot(snapshot, online: true)
            if let timer = try? await client.timerStatus() {
                timerStatus = timer
                timerFetchedAt = Date()
            }
            if let awake = try? await client.keepAwakeStatus() {
                awakeActive = awake.active
                syncWidgetAwake(awake.active)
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
                prunePinnedControls()
            }
            if let list = try? await client.displays(), !list.isEmpty {
                displays = list
                if !list.contains(where: { $0.index == selectedDisplay }) {
                    selectedDisplay = list.first?.index ?? 0
                }
            }
        }
    }

    var agentUpdateInfo: AgentUpdateInfo?
    var agentUpdateMessage: String?
    var agentUpdateError: String?
    var isCheckingAgentUpdate = false
    var isUpdatingAgent = false

    /// Asks the agent which version GitHub has, for the Settings update button.
    func checkAgentUpdate() async {
        guard let client, !isCheckingAgentUpdate else { return }
        isCheckingAgentUpdate = true
        agentUpdateMessage = nil
        defer { isCheckingAgentUpdate = false }
        do {
            agentUpdateInfo = try await client.checkAgentUpdate()
            agentUpdateError = nil
        } catch {
            agentUpdateInfo = nil
            agentUpdateError = error.localizedDescription
        }
    }

    /// Has the agent download the latest version and restart itself.
    @discardableResult
    func updateAgent() async -> Bool {
        guard let client, !isUpdatingAgent else { return false }
        isUpdatingAgent = true
        agentUpdateMessage = nil
        agentUpdateError = nil
        defer { isUpdatingAgent = false }
        do {
            let result = try await client.updateAgent()
            if result.updated == false {
                agentUpdateMessage = result.message ?? "The agent is already up to date."
            } else {
                let version = result.latest ?? "the latest version"
                let doneMessage = "Updated to version \(version). The agent restarted."
                // Give the new agent a moment to bind the port, then read its config.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                refreshConfig()
                await checkAgentUpdate()
                var retries = 0
                while agentUpdateError != nil && retries < 4 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await checkAgentUpdate()
                    retries += 1
                }
                agentUpdateMessage = doneMessage
            }
            return true
        } catch {
            agentUpdateError = error.localizedDescription
            return false
        }
    }

    /// The display chosen for capture, or nil before the PC has reported any.
    var selectedDisplayInfo: DisplayInfo? {
        displays.first { $0.index == selectedDisplay } ?? displays.first
    }

    // MARK: - Screenshot

    /// One capture of the PC's display, for the live screen view.
    func liveScreenFrame() async throws -> UIImage {
        guard let client else { throw PCError.notConfigured }
        let data = try await client.screenshot(display: selectedDisplay)
        guard let image = UIImage(data: data) else {
            throw PCError.server("The PC sent an image the app couldn't read.")
        }
        return image
    }

    func captureScreenshot() async {
        guard let client else { return }
        isLoadingScreenshot = true
        screenshotError = nil
        defer { isLoadingScreenshot = false }
        do {
            let data = try await client.screenshot(display: selectedDisplay)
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

    /// Moves the PC's cursor to an absolute screen pixel, optionally clicking.
    /// Used by the live screen, which maps taps onto the screen resolution.
    func moveCursor(x: Double, y: Double, click: Bool, button: String = "left") async throws {
        guard let client else { throw PCError.notConfigured }
        var payload: [String: Any] = ["command": "move_to", "x": x, "y": y, "click": click]
        if click { payload["button"] = button }
        try await client.mouse(payload)
    }

    /// Scrolls the PC's mouse wheel (wheel notches, positive = up).
    func scrollCursor(notches: Int) async throws {
        guard let client else { throw PCError.notConfigured }
        try await client.mouse(["command": "scroll", "dy": notches])
    }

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

    func downloadFile(path: String, timeout: TimeInterval = 6) async throws -> Data {
        guard let client else { throw PCError.notConfigured }
        return try await client.downloadFile(path: path, timeout: timeout)
    }

    /// Finds files and folders under the PC's configured file roots, by name or content.
    func searchFiles(query: String, mode: String = "name") async throws -> SearchResponse {
        guard let client else { throw PCError.notConfigured }
        return try await client.searchFiles(query: query, mode: mode)
    }

    /// Streams a file on the PC: the authenticated download URL and the token
    /// header a media player has to send with it.
    func fileDownloadURL(path: String) -> (url: URL, token: String)? {
        guard let base = PCClient.makeBaseURL(from: address), !token.isEmpty else { return nil }
        var components = URLComponents(url: base.appendingPathComponent("/api/files/download"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "path", value: path)]
        guard let url = components?.url else { return nil }
        return (url, token)
    }

    /// Renames a file or folder on the PC.
    @discardableResult
    func renameFile(path: String, newName: String) async throws -> String {
        guard let client else { throw PCError.notConfigured }
        return try await client.renameFile(path: path, newName: newName)
    }

    /// Sizes of the biggest entries inside a folder on the PC.
    func folderUsage(path: String?) async throws -> UsageResponse {
        guard let client else { throw PCError.notConfigured }
        return try await client.folderUsage(path: path)
    }

    /// Creates a new folder in a folder on the PC.
    @discardableResult
    func createFolder(name: String, in folder: String) async throws -> String {
        guard let client else { throw PCError.notConfigured }
        return try await client.createFolder(name: name, in: folder)
    }

    /// Moves a file or folder on the PC into another folder under the file roots.
    @discardableResult
    func moveFile(path: String, destination: String) async throws -> String {
        guard let client else { throw PCError.notConfigured }
        return try await client.moveFile(path: path, destination: destination)
    }

    /// Deletes a file or folder on the PC.
    @discardableResult
    func deleteFile(path: String) async throws -> String {
        guard let client else { throw PCError.notConfigured }
        return try await client.deleteFile(path: path)
    }

    /// Reads the start of a text file on the PC for the in-app preview.
    func previewTextFile(path: String) async throws -> FileTextPreview {
        guard let client else { throw PCError.notConfigured }
        return try await client.previewTextFile(path: path)
    }

    /// Writes edited text back to a file on the PC; the agent keeps a .bak copy.
    func saveTextFile(path: String, text: String) async throws -> SaveTextResponse {
        guard let client else { throw PCError.notConfigured }
        return try await client.saveTextFile(path: path, text: text)
    }

    /// Uploads a file into a folder on the PC and returns the saved file's name.
    func uploadFile(name: String, folder: String, data: Data, unique: Bool = false) async throws -> String {
        guard let client else { throw PCError.notConfigured }
        let result = try await client.uploadFile(name: name, folder: folder, data: data, unique: unique)
        return result.name ?? name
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

    // MARK: - Volume

    /// Reads the PC's current master volume so the slider starts at its level.
    func loadVolume() async {
        guard let client else { return }
        do {
            volume = try await client.volume()
            volumeError = nil
        } catch {
            volumeError = error.localizedDescription
        }
    }

    @discardableResult
    func setVolume(_ percent: Int) async -> Bool {
        guard let client else { return false }
        let clamped = min(100, max(0, percent))
        do {
            _ = try await client.setVolume(clamped)
            volumeError = nil
            return true
        } catch {
            volumeError = error.localizedDescription
            return false
        }
    }

    /// Slider dragging: updates the level at once and sends it at most every
    /// 150 ms, with a trailing send for the final position.
    func previewVolume(_ percent: Int) {
        let clamped = min(100, max(0, percent))
        volume = clamped
        let now = Date()
        if now.timeIntervalSince(volumeSendAt) >= 0.15 {
            volumeSendAt = now
            Task { await setVolume(clamped) }
        } else {
            volumeSendTask?.cancel()
            volumeSendTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                await self?.setVolume(clamped)
            }
        }
    }

    // MARK: - Audio output

    /// The PC's playback devices, marking which one is the active output.
    func loadAudioOutputs() async {
        guard let client else { return }
        do {
            audioOutputs = try await client.audioOutputs().devices
            audioOutputError = nil
        } catch {
            audioOutputError = error.localizedDescription
        }
    }

    @discardableResult
    func setAudioOutput(_ device: AudioOutputDevice) async -> Bool {
        guard let client else { return false }
        isSwitchingOutput = true
        defer { isSwitchingOutput = false }
        do {
            _ = try await client.setAudioOutput(id: device.id)
            await loadAudioOutputs()
            audioOutputError = nil
            return true
        } catch {
            audioOutputError = error.localizedDescription
            return false
        }
    }

    // MARK: - Brightness

    /// Reads the PC's current display brightness, or learns it has none.
    func loadBrightness() async {
        guard let client else { return }
        do {
            if let value = try await client.brightness() {
                brightness = value
                brightnessAvailable = true
            } else {
                brightnessAvailable = false
            }
            brightnessError = nil
        } catch {
            brightnessError = error.localizedDescription
        }
    }

    @discardableResult
    func setBrightness(_ percent: Int) async -> Bool {
        guard let client else { return false }
        let clamped = min(100, max(0, percent))
        do {
            _ = try await client.setBrightness(clamped)
            brightnessError = nil
            return true
        } catch {
            brightnessError = error.localizedDescription
            return false
        }
    }

    /// Slider dragging: updates the level at once and sends it at most every
    /// 150 ms, with a trailing send for the final position.
    func previewBrightness(_ percent: Int) {
        let clamped = min(100, max(0, percent))
        brightness = clamped
        let now = Date()
        if now.timeIntervalSince(brightnessSendAt) >= 0.15 {
            brightnessSendAt = now
            Task { await setBrightness(clamped) }
        } else {
            brightnessSendTask?.cancel()
            brightnessSendTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                await self?.setBrightness(clamped)
            }
        }
    }

    // MARK: - Recycle Bin

    /// Empties the PC's Recycle Bin and keeps the agent's report for the UI.
    @discardableResult
    func emptyRecycleBin() async -> Bool {
        guard let client else { return false }
        isEmptyingRecycleBin = true
        recycleError = nil
        defer { isEmptyingRecycleBin = false }
        do {
            recycleMessage = try await client.emptyRecycleBin()
            return true
        } catch {
            recycleError = error.localizedDescription
            recycleMessage = nil
            return false
        }
    }

    // MARK: - Startup apps

    func loadStartupItems() async {
        guard let client else { return }
        do {
            startupItems = try await client.startupItems()
            startupError = nil
        } catch {
            startupError = error.localizedDescription
        }
    }

    @discardableResult
    func setStartupItem(_ item: StartupItem, enabled: Bool) async -> Bool {
        guard let client else { return false }
        startupBusyID = item.id
        defer { startupBusyID = nil }
        do {
            _ = try await client.setStartupItem(id: item.id, enabled: enabled)
            startupError = nil
            await loadStartupItems()
            return true
        } catch {
            startupError = error.localizedDescription
            return false
        }
    }

    // MARK: - Torrents

    /// Pauses or resumes one torrent, then refreshes the list to show its new state.
    @discardableResult
    func controlTorrent(_ item: DownloadItem, action: String) async -> Bool {
        guard let client else { return false }
        torrentBusyID = item.id
        defer { torrentBusyID = nil }
        do {
            _ = try await client.controlTorrent(hash: item.id, action: action)
            torrentMessage = action == "pause" ? "Paused \(item.name)." : "Resumed \(item.name)."
            await refreshDownloads()
            return true
        } catch {
            torrentMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Clipboard

    @discardableResult
    func sendClipboard(_ text: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.setClipboard(text: text)
            clipboardError = nil
            clipboardMessage = "Copied to the PC's clipboard."
            await loadClipboardHistory()
            return true
        } catch {
            clipboardError = error.localizedDescription
            clipboardMessage = nil
            return false
        }
    }

    func fetchClipboard() async {
        guard let client else { return }
        isLoadingClipboard = true
        clipboardError = nil
        defer { isLoadingClipboard = false }
        do {
            clipboardFromPC = try await client.clipboard()
            clipboardMessage = nil
            await loadClipboardHistory()
        } catch {
            clipboardError = error.localizedDescription
        }
    }

    /// Recent clipboard texts the agent remembers, newest first.
    func loadClipboardHistory() async {
        guard let client else { return }
        do {
            clipboardHistory = try await client.clipboardHistory()
            clipboardHistoryError = nil
        } catch {
            clipboardHistoryError = error.localizedDescription
        }
    }

    // MARK: - Keep awake

    @discardableResult
    func setKeepAwake(_ on: Bool) async -> Bool {
        guard let client else { return false }
        do {
            awakeActive = try await client.setKeepAwake(on: on).active
            syncWidgetAwake(awakeActive)
            awakeError = nil
            return true
        } catch {
            awakeError = error.localizedDescription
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
            macAddress: serverInfo?.macAddress,
            screen: serverInfo?.screen,
            version: serverInfo?.version,
            features: serverInfo?.features
        )
        prunePinnedControls()
    }

    /// Every Control action that exists for this PC right now: built-ins, launch apps, commands.
    var controlItems: [ControlItem] {
        ControlItem.available(apps: serverInfo?.apps ?? [], commands: serverInfo?.commands ?? [])
    }

    /// Removes pinned shortcuts whose app or command was removed from the PC.
    private func prunePinnedControls() {
        guard serverInfo != nil else { return }
        pinnedControls.prune(keeping: Set(controlItems.map(\.id)))
    }

    // MARK: - Activity log

    func refreshActivity() async {
        guard let client else { return }
        do {
            activity = try await client.activity().items
            activityError = nil
        } catch {
            activityError = error.localizedDescription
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

    /// Stores a downloads reply, keeps today's summary and records this poll's speed.
    private func applyDownloads(_ response: DownloadsResponse) {
        // Older agents send finished files inside items tagged "recent"; keep them
        // out of the active transfers either way.
        let active = response.items.filter { !$0.isRecent }
        downloads = active
        recentDownloads = response.items.filter(\.isRecent) + (response.recent ?? [])
        if let bytes = response.todayBytes { todayDownloadBytes = bytes }
        if let files = response.todayFiles { todayDownloadFiles = files }
        let speed = active.reduce(0) { $0 + $1.rate }
        downloadSpeedHistory.append(speed)
        if downloadSpeedHistory.count > 60 {
            downloadSpeedHistory.removeFirst(downloadSpeedHistory.count - 60)
        }
        DownloadLiveActivity.sync(downloads: active, host: snapshot?.host ?? serverInfo?.host ?? "")
    }

    func refreshDownloads() async {
        guard let client else { return }
        do {
            applyDownloads(try await client.downloads())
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
