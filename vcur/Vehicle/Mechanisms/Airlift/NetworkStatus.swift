import Foundation
import Darwin

enum NetworkStatus {
    struct Interface {
        let name: String
        let ipv4: String
    }
    struct TunnelPair {
        let local: String
        let peer: String?
        let iface: String
    }

    static func interfaces() -> [Interface] {
        var result: [Interface] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            guard let addr = cur.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            guard let ipv4 = numericHost(addr) else { continue }
            result.append(Interface(name: name, ipv4: ipv4))
        }
        return result
    }

    private static func numericHost(_ addr: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func tunnelPairs() -> [TunnelPair] {
        var result: [TunnelPair] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            let name = String(cString: cur.pointee.ifa_name)
            guard isTunnelInterface(name) else { continue }
            guard let addr = cur.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            guard let local = numericHost(addr), isLoopbackRange(local) else { continue }
            var peer: String? = nil
            if let dst = cur.pointee.ifa_dstaddr,
               dst.pointee.sa_family == sa_family_t(AF_INET) {
                if let p = numericHost(dst), isLoopbackRange(p), p != local { peer = p }
            }
            result.append(TunnelPair(local: local, peer: peer, iface: name))
        }
        return result
    }

    /// Fast readiness probe used by view gates.
    /// Keep this path C-only: it is safe to call while SwiftUI is reconciling
    /// List/navigation state and does not bridge interface names into Strings.
    static func loopbackVPNUp() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let next = entry.pointee.ifa_next

            guard let interfaceName = entry.pointee.ifa_name,
                  isTunnelInterface(interfaceName),
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else {
                current = next
                continue
            }

            let networkAddress = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            let hostAddress = UInt32(bigEndian: networkAddress)
            if (hostAddress & 0xFFFF0000) == 0x0A070000 {
                return true
            }

            current = next
        }
        return false
    }

    private static func isTunnelInterface(_ name: UnsafePointer<CChar>) -> Bool {
        strncmp(name, "utun", 4) == 0
            || strncmp(name, "ipsec", 5) == 0
            || strncmp(name, "tap", 3) == 0
            || strncmp(name, "ppp", 3) == 0
    }

    static func tunnelIP() -> String? {
        for p in tunnelPairs() {
            if let peer = p.peer { return peer }
        }
        return nil
    }

    static func deviceIP() -> String? {
        for p in tunnelPairs() { return p.local }
        return nil
    }

    static func isLoopbackRange(_ ip: String) -> Bool {
        return ip.hasPrefix("10.7.")
    }

    static func isTunnelInterface(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec")
            || name.hasPrefix("tap") || name.hasPrefix("ppp")
    }

            }
