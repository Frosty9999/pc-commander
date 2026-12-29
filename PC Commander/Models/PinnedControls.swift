//
//  PinnedControls.swift
//  PC Commander
//
//  The Controls actions that can be pinned to Home, and the store that keeps
//  the chosen arrangement on the phone.
//

import Foundation
import Observation
import SwiftUI

/// The built-in Controls actions.
enum ControlCommand: String, CaseIterable, Codable, Identifiable {
    case lock, sleep, restart, shutdown
    case playPause = "play_pause"
    case previous, next
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case mute
    case emptyRecycleBin = "empty_recycle_bin"
    case liveScreen = "live_screen"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lock: return "Lock"
        case .sleep: return "Sleep"
        case .restart: return "Restart"
        case .shutdown: return "Shut down"
        case .playPause: return "Play / Pause"
        case .previous: return "Previous"
        case .next: return "Next"
        case .volumeUp: return "Volume +"
        case .volumeDown: return "Volume −"
        case .mute: return "Mute"
        case .emptyRecycleBin: return "Empty Recycle Bin"
        case .liveScreen: return "Live screen"
        }
    }

    var icon: String {
        switch self {
        case .lock: return "lock.fill"
        case .sleep: return "moon.zzz.fill"
        case .restart: return "arrow.clockwise"
        case .shutdown: return "power"
        case .playPause: return "play.fill"
        case .previous: return "backward.fill"
        case .next: return "forward.fill"
        case .volumeUp: return "speaker.plus.fill"
        case .volumeDown: return "speaker.minus.fill"
        case .mute: return "speaker.slash.fill"
        case .emptyRecycleBin: return "trash.fill"
        case .liveScreen: return "play.rectangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .lock, .sleep, .liveScreen: return Theme.blue
        case .restart: return Theme.amber
        case .shutdown, .emptyRecycleBin: return Theme.red
        case .playPause, .previous, .next, .volumeUp, .volumeDown, .mute: return Theme.cyan
        }
    }

    /// Title and message for actions that ask before running.
    var confirmation: (title: String, message: String)? {
        switch self {
        case .restart:
            return ("Restart the PC?", "Restarting closes everything that is open.")
        case .shutdown:
            return ("Shut down the PC?", "All running programs will be closed.")
        case .emptyRecycleBin:
            return ("Empty the Recycle Bin?", "Everything in the PC's Recycle Bin will be permanently deleted. This cannot be undone.")
        default:
            return nil
        }
    }

    /// The string sent to the agent's action endpoint; nil for special actions.
    var agentAction: String? {
        switch self {
        case .emptyRecycleBin, .liveScreen: return nil
        default: return rawValue
        }
    }
}

/// One pinnable action: a built-in Controls action, a launch app, or a whitelisted command.
struct ControlItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let color: Color
    let agentAction: String?
    let confirmationTitle: String?
    let confirmationMessage: String?

    var needsConfirmation: Bool { confirmationTitle != nil }
    var isLiveScreen: Bool { id == ControlCommand.liveScreen.rawValue }
    var isSpecialRecycleBin: Bool { agentAction == nil && !isLiveScreen }

    static func builtin(_ command: ControlCommand) -> ControlItem {
        ControlItem(
            id: command.rawValue,
            title: command.title,
            icon: command.icon,
            color: command.color,
            agentAction: command.agentAction,
            confirmationTitle: command.confirmation?.title,
            confirmationMessage: command.confirmation?.message
        )
    }

    static func launchApp(_ name: String) -> ControlItem {
        ControlItem(
            id: "launch:" + name,
            title: name,
            icon: "app.badge",
            color: Theme.cyan,
            agentAction: "launch:" + name,
            confirmationTitle: nil,
            confirmationMessage: nil
        )
    }

    static func command(_ name: String) -> ControlItem {
        ControlItem(
            id: "command:" + name,
            title: name,
            icon: "terminal.fill",
            color: Theme.green,
            agentAction: "command:" + name,
            confirmationTitle: nil,
            confirmationMessage: nil
        )
    }

    /// Everything that currently exists in Controls for this PC.
    static func available(apps: [String], commands: [String]) -> [ControlItem] {
        ControlCommand.allCases.map(builtin)
            + apps.map(launchApp)
            + commands.map(command)
    }
}

/// Keeps up to four pinned Control items, in order, in UserDefaults.
@MainActor
@Observable
final class PinnedControlsStore {
    static let maximum = 4
    private static let key = "pc.commander.pinnedControls"

    private(set) var ids: [String] = []

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.key) {
            var seen = Set<String>()
            ids = Array(saved.filter { seen.insert($0).inserted }.prefix(Self.maximum))
        }
    }

    var isFull: Bool { ids.count >= Self.maximum }

    func isPinned(_ id: String) -> Bool {
        ids.contains(id)
    }

    @discardableResult
    func pin(_ id: String) -> Bool {
        guard !ids.contains(id), ids.count < Self.maximum else { return false }
        ids.append(id)
        save()
        return true
    }

    func unpin(_ id: String) {
        ids.removeAll { $0 == id }
        save()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        var list = ids
        let moving = offsets.sorted().map { ids[$0] }
        for index in offsets.sorted(by: >) {
            list.remove(at: index)
        }
        var target = destination - offsets.filter { $0 < destination }.count
        target = max(0, min(target, list.count))
        list.insert(contentsOf: moving, at: target)
        ids = Array(list.prefix(Self.maximum))
        save()
    }

    /// Drops pins whose Control action no longer exists on the PC.
    func prune(keeping availableIDs: Set<String>) {
        let kept = ids.filter { availableIDs.contains($0) }
        if kept.count != ids.count {
            ids = kept
            save()
        }
    }

    private func save() {
        UserDefaults.standard.set(ids, forKey: Self.key)
    }
}
