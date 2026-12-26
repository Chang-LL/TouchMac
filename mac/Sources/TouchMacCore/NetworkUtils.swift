import Foundation
import Darwin

public enum NetworkUtils {
    public struct NetworkInterfaceInfo: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let ipAddress: String
    }

    /// Returns candidate local IPv4 addresses sorted by likelihood of being the primary LAN Wi-Fi/Ethernet interface.
    public static func localIPv4Addresses() -> [NetworkInterfaceInfo] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return []
        }
        defer { freeifaddrs(ifaddr) }

        var results: [NetworkInterfaceInfo] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = current.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ip = String(cString: hostname)
            let name = String(cString: current.pointee.ifa_name)
            // Skip link-local 169.254.x.x
            if ip.hasPrefix("169.254.") { continue }

            results.append(NetworkInterfaceInfo(id: "\(name)-\(ip)", name: name, ipAddress: ip))
        }

        return results.sorted { lhs, rhs in
            priority(for: lhs) > priority(for: rhs)
        }
    }

    public static func primaryLANIP() -> String {
        localIPv4Addresses().first?.ipAddress ?? "127.0.0.1"
    }

    private static func priority(for info: NetworkInterfaceInfo) -> Int {
        var score = 0
        if info.name == "en0" { score += 100 }
        else if info.name == "en1" { score += 90 }
        else if info.name.hasPrefix("en") { score += 70 }
        else if info.name.hasPrefix("bridge") { score += 10 }

        if info.ipAddress.hasPrefix("192.168.") { score += 40 }
        else if info.ipAddress.hasPrefix("10.") { score += 35 }
        else if info.ipAddress.hasPrefix("172.") { score += 30 }
        return score
    }
}
