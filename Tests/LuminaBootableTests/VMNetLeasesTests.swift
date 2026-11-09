import Foundation
import Testing
@testable import LuminaBootable

@Suite struct VMNetLeasesTests {
    private func lease(_ ip: Int, expires: Date) -> String {
        """
        {
        \tname=vm\(ip)
        \tip_address=192.168.64.\(ip)
        \thw_address=1,aa:bb:cc:dd:ee:\(String(ip, radix: 16))
        \tidentifier=1,aa:bb:cc:dd:ee:\(String(ip, radix: 16))
        \tlease=0x\(String(Int(expires.timeIntervalSince1970), radix: 16))
        }

        """
    }

    @Test func countsOnlyUnexpiredLeases() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = (2...10).map { lease($0, expires: now.addingTimeInterval(3600)) }.joined()
            + (11...20).map { lease($0, expires: now.addingTimeInterval(-60)) }.joined()
        #expect(VMNetLeases.activeCount(in: text, now: now) == 9)
    }

    @Test func warnsWhenThePoolIsNearlyFull() throws {
        let message = try #require(VMNetLeases.warning(activeLeases: 240))
        #expect(message.contains("DHCPLeaseTimeSecs"))
        #expect(VMNetLeases.warning(activeLeases: 40) == nil)
    }
}
