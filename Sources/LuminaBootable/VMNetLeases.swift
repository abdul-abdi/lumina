import Foundation

public enum VMNetLeases {
    static let leaseFile = URL(fileURLWithPath: "/var/db/dhcpd_leases")
    static let poolSize = 253
    static let warnAt = 220

    public static func activeCount(in text: String, now: Date = Date()) -> Int {
        text.components(separatedBy: "lease=0x").dropFirst().reduce(0) { count, rest in
            let hex = rest.prefix { $0.isHexDigit }
            guard let expiry = TimeInterval(String(hex), radix: 16).map(Date.init(timeIntervalSince1970:)) else { return count }
            return expiry > now ? count + 1 : count
        }
    }

    public static var activeCount: Int {
        (try? String(contentsOf: leaseFile, encoding: .utf8)).map { activeCount(in: $0) } ?? 0
    }

    public static func warning(activeLeases: Int = activeCount) -> String? {
        guard activeLeases >= warnAt else { return nil }
        return "macOS's VM network has \(activeLeases) of \(poolSize) addresses in use, so new VMs may get no network. "
            + "Shorten the leases and clear the old ones: sudo defaults write /Library/Preferences/SystemConfiguration/com.apple.InternetSharing.default.plist bootpd -dict DHCPLeaseTimeSecs -int 600 && sudo rm /var/db/dhcpd_leases"
    }
}

private extension TimeInterval {
    init?(_ text: String, radix: Int) {
        guard let value = UInt64(text, radix: radix) else { return nil }
        self = TimeInterval(value)
    }
}
