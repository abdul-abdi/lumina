import Foundation

public enum HostMemory {
    static let headroomBytes: UInt64 = 2 << 30

    public static var availableBytes: UInt64 {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0, level > 0 else { return 0 }
        return ProcessInfo.processInfo.physicalMemory / 100 * UInt64(min(level, 100))
    }

    public static func warning(vmBytes: UInt64, availableBytes: UInt64 = availableBytes) -> String? {
        guard availableBytes > 0, vmBytes + headroomBytes > availableBytes else { return nil }
        let gb = { (bytes: UInt64) in "\(Int((Double(bytes) / Double(1 << 30)).rounded())) GB" }
        return "This VM uses \(gb(vmBytes)) but your Mac has about \(gb(availableBytes)) free. "
            + "If macOS has to compress the VM's memory, Linux guests can crash mid-install. "
            + "Quit other apps or give the VM less memory."
    }
}
