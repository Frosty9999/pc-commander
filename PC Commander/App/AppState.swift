//
//  AppState.swift
//  PC Commander
//

import Foundation
import Observation

/// Holds the connection, polls the PC, and keeps a short history for the charts.
@MainActor
@Observable
final class AppState {
    private let defaults = UserDefaults.standard
    private let addressKey = "pc.command.er.address"
    private let tokenKey = "pc.commander.token"

    var address: String {
        didSet { defaults.set(address, forKey: addressKey) }
    }
    var token: String {
        didSet { defaults.set(token, forKey: tokenKey) }
    }

    private(set) var snapshot: ServerSnapshot?
    private(set) var downloads: [DownloadItem] = []
    private(set) var serverInfo: ServerInfo?
    private(set) var history: [CPUPoint] = []

    var isReachable = false
    var isPolling = false
    var lastError: String?
    var lastActionMessage: String?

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

    init() {
        address = defaults.string(forKey: "pc.command.er.address") ?? ""
        token = defaults.string(forKey: "pc.commander.token") ?? ""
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
        serverInfo = nil
        history = []
        isReachable = false
        lastError = nil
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
            history.append(CPUPoint(cpu: snapshot.cpu, memory: snapshot.memoryPercent))
            if history.count > 60 { history.removeFirst(history.count - 60) }
            if let downloads = try? await client.downloads() {
                self.downloads = downloads.items
            }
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
            }
        }
    }

    func refreshDownloads() async {
        guard let client else { return }
        do {
            downloads = try await client.downloads().items
        } catch {
            lastError = error.localizedDescription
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
