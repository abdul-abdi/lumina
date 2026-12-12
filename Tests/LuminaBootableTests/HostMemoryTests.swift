import Foundation
import Testing
@testable import LuminaBootable

@Suite struct HostMemoryTests {
    private let gib: UInt64 = 1 << 30

    @Test func warnsWhenTheVMWouldNotFitInFreeMemory() throws {
        let message = try #require(HostMemory.warning(vmBytes: 6 * gib, availableBytes: 7 * gib))
        #expect(message.contains("6 GB"))
        #expect(message.contains("7 GB"))
    }

    @Test func staysQuietWithHeadroom() {
        #expect(HostMemory.warning(vmBytes: 4 * gib, availableBytes: 10 * gib) == nil)
    }

    @Test func readsAPlausibleFreeFigure() {
        let available = HostMemory.availableBytes
        #expect(available > 0)
        #expect(available <= ProcessInfo.processInfo.physicalMemory)
    }
}
