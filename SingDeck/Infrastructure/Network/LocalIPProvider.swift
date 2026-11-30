import Darwin
import Foundation

/// 当前设备在局域网中的原生 IPv4 地址。
struct LocalNetworkInfo: Equatable, Sendable {
    let ipv4Address: String?
    let interfaceName: String?
    let refreshedAt: Date
    let errorMessage: String?

    static let unavailable = LocalNetworkInfo(
        ipv4Address: nil,
        interfaceName: nil,
        refreshedAt: .distantPast,
        errorMessage: nil
    )

    var displayAddress: String {
        ipv4Address ?? "未获取"
    }
}

/// 使用 macOS 原生 `getifaddrs` 读取设备局域网地址，不依赖代理监听地址。
struct LocalIPProvider: Sendable {
    private struct Candidate {
        let interfaceName: String
        let address: String
        let priority: Int
    }

    func currentInfo() -> LocalNetworkInfo {
        var interfacePointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfacePointer) == 0, let firstInterface = interfacePointer else {
            return LocalNetworkInfo(
                ipv4Address: nil,
                interfaceName: nil,
                refreshedAt: Date(),
                errorMessage: "无法读取系统网络接口。"
            )
        }
        defer { freeifaddrs(firstInterface) }

        var candidates: [Candidate] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstInterface

        while let interface = cursor {
            defer { cursor = interface.pointee.ifa_next }

            guard let address = interface.pointee.ifa_addr else { continue }
            let family = address.pointee.sa_family
            guard family == UInt8(AF_INET) else { continue }

            let flags = Int32(interface.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else {
                continue
            }

            let interfaceName = String(cString: interface.pointee.ifa_name)
            guard isEligibleInterface(interfaceName) else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }

            let ipAddress = String(cString: host)
            guard !ipAddress.isEmpty,
                  !ipAddress.hasPrefix("169.254."),
                  ipAddress != "0.0.0.0" else {
                continue
            }

            candidates.append(
                Candidate(
                    interfaceName: interfaceName,
                    address: ipAddress,
                    priority: interfacePriority(interfaceName)
                )
            )
        }

        guard let best = candidates.min(by: { lhs, rhs in
            if lhs.priority == rhs.priority {
                return lhs.interfaceName.localizedStandardCompare(rhs.interfaceName) == .orderedAscending
            }
            return lhs.priority < rhs.priority
        }) else {
            return LocalNetworkInfo(
                ipv4Address: nil,
                interfaceName: nil,
                refreshedAt: Date(),
                errorMessage: "未找到可用的局域网 IPv4 地址。"
            )
        }

        return LocalNetworkInfo(
            ipv4Address: best.address,
            interfaceName: best.interfaceName,
            refreshedAt: Date(),
            errorMessage: nil
        )
    }

    private func isEligibleInterface(_ name: String) -> Bool {
        let excludedPrefixes = ["lo", "utun", "awdl", "llw", "bridge", "gif", "stf", "anpi"]
        return !excludedPrefixes.contains { name.hasPrefix($0) }
    }

    private func interfacePriority(_ name: String) -> Int {
        switch name {
        case "en0":
            return 0
        case "en1":
            return 1
        default:
            return 10
        }
    }
}
