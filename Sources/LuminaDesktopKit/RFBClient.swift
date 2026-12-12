import Foundation

final class RFBClient: @unchecked Sendable {
    struct Frame: Sendable {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    struct Error: Swift.Error, CustomStringConvertible {
        let description: String
    }

    var onFrame: (@Sendable (Frame) -> Void)?
    var onClose: (@Sendable () -> Void)?
    private(set) var desktopName = ""

    private let fd: Int32
    private let writeLock = NSLock()
    private var width = 0
    private var height = 0
    private var pixels: [UInt8] = []
    private var stopped = false

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func connect(socketPath: String, timeout: TimeInterval = 15) throws -> RFBClient {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Error(description: "socket() failed") }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let capacity = MemoryLayout.size(ofValue: addr.sun_path)
            guard socketPath.utf8.count < capacity else { close(fd); throw Error(description: "socket path too long") }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: Array(socketPath.utf8) + [0])
            }
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if ok == 0 { return RFBClient(fd: fd) }
            close(fd)
            if Date() > deadline { throw Error(description: "display socket did not open") }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func start() {
        Thread.detachNewThread { [self] in
            do {
                try handshake()
                while !stopped { try readMessage() }
            } catch {}
            close(fd)
            onClose?()
        }
    }

    func stop() {
        stopped = true
        shutdown(fd, SHUT_RDWR)
    }

    func sendKey(_ keysym: UInt32, down: Bool) {
        send([4, down ? 1 : 0, 0, 0] + be32(keysym))
    }

    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        send([5, buttons] + be16(UInt16(clamping: max(0, x))) + be16(UInt16(clamping: max(0, y))))
    }

    private func handshake() throws {
        let version = try readBytes(12)
        guard version.starts(with: Array("RFB ".utf8)) else { throw Error(description: "not an RFB server") }
        send(Array("RFB 003.008\n".utf8))
        let count = Int(try readBytes(1)[0])
        guard count > 0 else { throw Error(description: "server refused the connection") }
        let types = try readBytes(count)
        guard types.contains(1) else { throw Error(description: "server requires authentication") }
        send([1])
        guard try readU32() == 0 else { throw Error(description: "security handshake failed") }
        send([1])
        width = Int(try readU16())
        height = Int(try readU16())
        _ = try readBytes(16)
        desktopName = String(decoding: try readBytes(Int(try readU32())), as: UTF8.self)
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        send([0, 0, 0, 0, 32, 24, 0, 1] + be16(255) + be16(255) + be16(255) + [16, 8, 0, 0, 0, 0])
        let encodings: [Int32] = [1, 0, -223]
        send([2, 0] + be16(UInt16(encodings.count)) + encodings.flatMap { be32(UInt32(bitPattern: $0)) })
        requestUpdate(incremental: false)
    }

    private func readMessage() throws {
        switch try readBytes(1)[0] {
        case 0:
            _ = try readBytes(1)
            let rects = Int(try readU16())
            for _ in 0..<rects { try readRect() }
            onFrame?(Frame(width: width, height: height, pixels: pixels))
            requestUpdate(incremental: true)
        case 1:
            _ = try readBytes(3)
            _ = try readBytes(Int(try readU16()) * 6)
        case 2:
            break
        case 3:
            _ = try readBytes(3)
            _ = try readBytes(Int(try readU32()))
        case let type:
            throw Error(description: "unexpected server message \(type)")
        }
    }

    private func readRect() throws {
        let x = Int(try readU16()), y = Int(try readU16())
        let w = Int(try readU16()), h = Int(try readU16())
        let encoding = Int32(bitPattern: try readU32())
        switch encoding {
        case 0:
            let data = try readBytes(w * h * 4)
            for row in 0..<h where y + row < height {
                let dst = ((y + row) * width + x) * 4
                let count = min(w, width - x) * 4
                guard count > 0 else { continue }
                pixels.replaceSubrange(dst..<dst + count, with: data[(row * w * 4)..<(row * w * 4 + count)])
            }
        case 1:
            let sx = Int(try readU16()), sy = Int(try readU16())
            var block = [UInt8](repeating: 0, count: w * h * 4)
            for row in 0..<h {
                let src = ((sy + row) * width + sx) * 4
                block.replaceSubrange(row * w * 4..<(row + 1) * w * 4, with: pixels[src..<src + w * 4])
            }
            for row in 0..<h {
                let dst = ((y + row) * width + x) * 4
                pixels.replaceSubrange(dst..<dst + w * 4, with: block[row * w * 4..<(row + 1) * w * 4])
            }
        case -223:
            width = w
            height = h
            pixels = [UInt8](repeating: 0, count: w * h * 4)
        default:
            throw Error(description: "unsupported encoding \(encoding)")
        }
    }

    private func requestUpdate(incremental: Bool) {
        send([3, incremental ? 1 : 0] + be16(0) + be16(0) + be16(UInt16(width)) + be16(UInt16(height)))
    }

    private func send(_ bytes: [UInt8]) {
        writeLock.lock()
        defer { writeLock.unlock() }
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if n <= 0 { return }
            offset += n
        }
    }

    private func readBytes(_ n: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
            if r <= 0 { throw Error(description: "display connection closed") }
            got += r
        }
        return buf
    }

    private func readU16() throws -> UInt16 {
        let b = try readBytes(2)
        return UInt16(b[0]) << 8 | UInt16(b[1])
    }

    private func readU32() throws -> UInt32 {
        let b = try readBytes(4)
        return b.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }
}

enum RFBKeys {
    static let special: [UInt16: UInt32] = [
        36: 0xff0d, 76: 0xff8d, 48: 0xff09, 51: 0xff08, 53: 0xff1b, 117: 0xffff,
        123: 0xff51, 124: 0xff53, 125: 0xff54, 126: 0xff52,
        115: 0xff50, 119: 0xff57, 116: 0xff55, 121: 0xff56, 114: 0xff63,
        122: 0xffbe, 120: 0xffbf, 99: 0xffc0, 118: 0xffc1, 96: 0xffc2, 97: 0xffc3,
        98: 0xffc4, 100: 0xffc5, 101: 0xffc6, 109: 0xffc7, 103: 0xffc8, 111: 0xffc9,
        49: 0x20,
    ]

    static func keysym(keyCode: UInt16, characters: String?) -> UInt32? {
        if let sym = special[keyCode] { return sym }
        guard let scalar = characters?.unicodeScalars.first else { return nil }
        return scalar.value < 0x100 ? scalar.value : 0x0100_0000 + scalar.value
    }
}
