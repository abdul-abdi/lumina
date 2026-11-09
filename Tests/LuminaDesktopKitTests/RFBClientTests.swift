import Foundation
import Testing
@testable import LuminaDesktopKit

@Suite struct RFBClientTests {
    private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }

    private func readExactly(_ fd: Int32, _ n: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
            if r <= 0 { break }
            got += r
        }
        return buf
    }

    private func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
        bytes.withUnsafeBytes { _ = write(fd, $0.baseAddress!, bytes.count) }
    }

    @Test func handshakeThenRawRectProducesAFrame() async throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let server = fds[1]

        let serverThread = Thread {
            self.writeAll(server, Array("RFB 003.008\n".utf8))
            _ = self.readExactly(server, 12)
            self.writeAll(server, [1, 1])
            _ = self.readExactly(server, 1)
            self.writeAll(server, self.be32(0))
            _ = self.readExactly(server, 1)
            var initMsg = self.be16(2) + self.be16(1)
            initMsg += [32, 24, 0, 1] + self.be16(255) + self.be16(255) + self.be16(255) + [16, 8, 0, 0, 0, 0]
            initMsg += self.be32(4) + Array("test".utf8)
            self.writeAll(server, initMsg)
            _ = self.readExactly(server, 20)
            _ = self.readExactly(server, 4 + 3 * 4)
            _ = self.readExactly(server, 10)
            var update: [UInt8] = [0, 0] + self.be16(1)
            update += self.be16(1) + self.be16(0) + self.be16(1) + self.be16(1) + self.be32(0)
            update += [0x11, 0x22, 0x33, 0x00]
            self.writeAll(server, update)
            _ = self.readExactly(server, 10)
            close(server)
        }
        serverThread.start()

        let frames = AsyncStream<RFBClient.Frame>.makeStream()
        let client = RFBClient(fd: fds[0])
        client.onFrame = { frames.continuation.yield($0) }
        client.onClose = { frames.continuation.finish() }
        client.start()

        var iterator = frames.stream.makeAsyncIterator()
        let frame = try #require(await iterator.next())
        #expect(frame.width == 2)
        #expect(frame.height == 1)
        #expect(Array(frame.pixels[4..<8]) == [0x11, 0x22, 0x33, 0x00])
        #expect(client.desktopName == "test")
        client.stop()
    }

    @Test func keysymsForSpecialAndPrintableKeys() {
        #expect(RFBKeys.keysym(keyCode: 36, characters: "\r") == 0xff0d)
        #expect(RFBKeys.keysym(keyCode: 51, characters: "\u{7f}") == 0xff08)
        #expect(RFBKeys.keysym(keyCode: 123, characters: nil) == 0xff51)
        #expect(RFBKeys.keysym(keyCode: 0, characters: "a") == 0x61)
        #expect(RFBKeys.keysym(keyCode: 0, characters: "€") == 0x0100_20ac)
    }
}
