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

    private func frame(_ width: Int, _ height: Int, paint: (Int, Int) -> [UInt8]?) -> RFBClient.Frame {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                guard let bgr = paint(x, y) else { continue }
                let i = (y * width + x) * 4
                pixels[i] = bgr[0]; pixels[i + 1] = bgr[1]; pixels[i + 2] = bgr[2]
            }
        }
        return RFBClient.Frame(width: width, height: height, pixels: pixels)
    }

    @Test func blackFrameIsBlank() {
        #expect(ScreenContent.isBlank(frame(640, 480) { _, _ in nil }))
    }

    @Test func inactiveOutputPlaceholderIsBlank() {
        let text = frame(640, 480) { x, y in
            (204..<436).contains(x) && (232..<248).contains(y) && (x + y) % 2 == 0 ? [0xaa, 0xaa, 0xaa] : nil
        }
        #expect(ScreenContent.isBlank(text))
    }

    @Test func desktopIsNotBlank() {
        let desktop = frame(1920, 1200) { x, y in
            y > 1150 ? [0x20, 0x20, 0x20] : [UInt8(x % 200), UInt8(y % 200), 0x40]
        }
        #expect(!ScreenContent.isBlank(desktop))
    }

    @Test func darkDesktopWithTaskbarIsNotBlank() {
        let dark = frame(1920, 1200) { _, y in y > 1150 ? [0x20, 0x20, 0x20] : nil }
        #expect(!ScreenContent.isBlank(dark))
    }

    @Test func keysymsForSpecialAndPrintableKeys() {
        #expect(RFBKeys.keysym(keyCode: 36, characters: "\r") == 0xff0d)
        #expect(RFBKeys.keysym(keyCode: 51, characters: "\u{7f}") == 0xff08)
        #expect(RFBKeys.keysym(keyCode: 123, characters: nil) == 0xff51)
        #expect(RFBKeys.keysym(keyCode: 0, characters: "a") == 0x61)
        #expect(RFBKeys.keysym(keyCode: 0, characters: "€") == 0x0100_20ac)
    }
}
