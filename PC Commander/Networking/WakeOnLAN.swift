//
//  WakeOnLAN.swift
//  PC Commander
//

import Darwin
import Foundation

/// Builds and sends a Wake-on-LAN magic packet over UDP broadcast.
enum WakeOnLAN {
    /// Parses "AA:BB:CC:DD:EE:FF", "AA-BB-CC-DD-EE-FF" or "AABBCCDDEEFF".
    static func macBytes(from text: String) -> [UInt8]? {
        let hex = text.uppercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    /// 6 × 0xFF followed by 16 copies of the MAC address (102 bytes).
    static func magicPacket(mac: String) -> Data? {
        guard let bytes = macBytes(from: mac) else { return nil }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 {
            packet.append(contentsOf: bytes)
        }
        return packet
    }

    /// Broadcast addresses to try for a stored PC address:
    /// limited broadcast, plus the /24 broadcast when the PC sits on a private LAN.
    static func broadcastTargets(for address: String) -> [String] {
        var targets = ["255.255.255.255"]
        let host = PCClient.makeBaseURL(from: address)?.host ?? address
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) {
            let isPrivate = parts[0] == 10
                || (parts[0] == 192 && parts[1] == 168)
                || (parts[0] == 172 && (16...31).contains(parts[1]))
            if isPrivate {
                targets.append("\(parts[0]).\(parts[1]).\(parts[2]).255")
            }
        }
        return targets
    }

    /// Sends the magic packet on UDP ports 9 and 7. Returns true if any send succeeded.
    @discardableResult
    static func send(mac: String, targets: [String]) -> Bool {
        guard let packet = magicPacket(mac: mac) else { return false }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var yes: Int32 = 1
        let optionSize = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, optionSize)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, optionSize)

        var sent = false
        for target in targets {
            for port in [UInt16(9), UInt16(7)] {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard inet_pton(AF_INET, target, &addr.sin_addr) == 1 else { continue }

                let result: Int = packet.withUnsafeBytes { buffer in
                    withUnsafePointer(to: &addr) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                            sendto(
                                fd,
                                buffer.baseAddress,
                                buffer.count,
                                0,
                                sockaddrPointer,
                                socklen_t(MemoryLayout<sockaddr_in>.size)
                            )
                        }
                    }
                }
                if result > 0 { sent = true }
            }
        }
        return sent
    }
}
