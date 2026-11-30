import Darwin
import Foundation

enum IPCIDRFamily: Equatable {
    case ipv4
    case ipv6

    var bitCount: Int {
        switch self {
        case .ipv4:
            return 32
        case .ipv6:
            return 128
        }
    }
}

struct IPCIDR: Equatable {
    let family: IPCIDRFamily
    let bytes: [UInt8]
    let prefixLength: Int

    init(_ rawValue: String, family expectedFamily: IPCIDRFamily) throws {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(
            separator: "/",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        guard parts.count == 2,
              !parts[0].isEmpty,
              let prefixLength = Int(parts[1]),
              (0...expectedFamily.bitCount).contains(prefixLength) else {
            throw DNSOverrideError.invalidFakeIPRange(
                "「\(rawValue)」不是合法的 \(expectedFamily.displayName) CIDR。"
            )
        }

        let address = String(parts[0])
        let bytes: [UInt8]
        switch expectedFamily {
        case .ipv4:
            var parsed = in_addr()
            guard address.withCString({
                inet_pton(AF_INET, $0, &parsed)
            }) == 1 else {
                throw DNSOverrideError.invalidFakeIPRange(
                    "「\(rawValue)」不是合法的 IPv4 CIDR。"
                )
            }
            bytes = withUnsafeBytes(of: parsed) { Array($0) }
        case .ipv6:
            var parsed = in6_addr()
            guard address.withCString({
                inet_pton(AF_INET6, $0, &parsed)
            }) == 1 else {
                throw DNSOverrideError.invalidFakeIPRange(
                    "「\(rawValue)」不是合法的 IPv6 CIDR。"
                )
            }
            bytes = withUnsafeBytes(of: parsed) { Array($0) }
        }

        self.family = expectedFamily
        self.bytes = bytes
        self.prefixLength = prefixLength
    }

    var isDefaultRoute: Bool {
        prefixLength == 0
    }

    func overlaps(_ other: IPCIDR) -> Bool {
        guard family == other.family else {
            return false
        }

        let sharedBits = min(prefixLength, other.prefixLength)
        let wholeBytes = sharedBits / 8
        let remainingBits = sharedBits % 8

        if wholeBytes > 0,
           bytes.prefix(wholeBytes) != other.bytes.prefix(wholeBytes) {
            return false
        }
        guard remainingBits > 0 else {
            return true
        }

        let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - remainingBits))
        return (bytes[wholeBytes] & mask) == (other.bytes[wholeBytes] & mask)
    }
}

struct FakeIPRangeValidation {
    let ipv4Range: String
    let ipv6Range: String?
    let warnings: [String]
}

enum IPCIDRValidator {
    private static let privateRanges: [IPCIDR] = [
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16"
    ].compactMap {
        try? IPCIDR($0, family: .ipv4)
    } + [
        "fc00::/7",
        "fe80::/10"
    ].compactMap {
        try? IPCIDR($0, family: .ipv6)
    }

    static func validateFakeIPRanges(
        ipv4 rawIPv4: String,
        ipv6 rawIPv6: String?
    ) throws -> FakeIPRangeValidation {
        let ipv4Text = rawIPv4.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ipv4Text.isEmpty else {
            throw DNSOverrideError.invalidFakeIPRange(
                "FakeIP IPv4 范围不能为空。"
            )
        }

        let ipv4 = try IPCIDR(ipv4Text, family: .ipv4)
        try validate(ipv4, label: "IPv4", original: ipv4Text)

        let ipv6Text = rawIPv6?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ipv6: IPCIDR?
        if ipv6Text.isEmpty {
            ipv6 = nil
        } else {
            let parsed = try IPCIDR(ipv6Text, family: .ipv6)
            try validate(parsed, label: "IPv6", original: ipv6Text)
            ipv6 = parsed
        }

        var warnings: [String] = []
        if ipv4.prefixLength > 24 {
            warnings.append(
                "FakeIP IPv4 范围小于 /24，可用地址较少；建议使用 /24 或更大的范围。"
            )
        }

        return FakeIPRangeValidation(
            ipv4Range: ipv4Text,
            ipv6Range: ipv6 == nil ? nil : ipv6Text,
            warnings: warnings
        )
    }

    private static func validate(
        _ range: IPCIDR,
        label: String,
        original: String
    ) throws {
        guard !range.isDefaultRoute else {
            throw DNSOverrideError.invalidFakeIPRange(
                "FakeIP \(label) 范围不能使用默认路由「\(original)」。"
            )
        }

        if privateRanges.contains(where: range.overlaps) {
            throw DNSOverrideError.privateFakeIPRange(
                "FakeIP \(label) 范围「\(original)」与私有网段重叠，不能用于 FakeIP。"
            )
        }
    }
}

private extension IPCIDRFamily {
    var displayName: String {
        switch self {
        case .ipv4:
            return "IPv4"
        case .ipv6:
            return "IPv6"
        }
    }
}
