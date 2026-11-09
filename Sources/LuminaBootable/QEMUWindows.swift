import Foundation

public enum QEMUWindows {
    public struct Error: Swift.Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(description: String) { self.description = description }
    }

    public struct Paths: Sendable, Equatable {
        public var binary: URL
        public var firmware: URL
        public var varsTemplate: URL

        public init(binary: URL, firmware: URL, varsTemplate: URL) {
            self.binary = binary
            self.firmware = firmware
            self.varsTemplate = varsTemplate
        }
    }

    static let prefixes = ["/opt/homebrew", "/usr/local"]

    public static func locate() throws -> Paths {
        for prefix in prefixes {
            let paths = Paths(
                binary: URL(fileURLWithPath: "\(prefix)/bin/qemu-system-aarch64"),
                firmware: URL(fileURLWithPath: "\(prefix)/share/qemu/edk2-aarch64-code.fd"),
                varsTemplate: URL(fileURLWithPath: "\(prefix)/share/qemu/edk2-arm-vars.fd")
            )
            if [paths.binary, paths.firmware, paths.varsTemplate].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
                return paths
            }
        }
        throw Error(description: "Windows guests run on QEMU, which isn't installed. Install it with: brew install qemu")
    }

    public static func varsURL(for bundle: VMBundle) -> URL {
        bundle.rootURL.appendingPathComponent("qemu-efi-vars.fd")
    }

    public static func arguments(bundle: VMBundle, paths: Paths, media: [URL], headless: Bool) -> [String] {
        let m = bundle.manifest
        var args = [
            "-name", m.name,
            "-machine", "virt",
            "-accel", "hvf",
            "-cpu", "host",
            "-smp", "\(m.cpuCount)",
            "-m", "\(m.memoryBytes / 1_048_576)",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(paths.firmware.path)",
            "-drive", "if=pflash,format=raw,file=\(varsURL(for: bundle).path)",
            "-device", "ramfb",
            "-device", "qemu-xhci",
            "-device", "usb-kbd",
            "-device", "usb-tablet",
            "-drive", "if=none,id=sys,format=raw,file=\(bundle.primaryDiskURL.path),discard=unmap,detect-zeroes=unmap",
            "-device", "nvme,drive=sys,serial=lumina0",
            "-nic", "user,model=virtio-net-pci\(m.macAddress.map { ",mac=\($0)" } ?? "")",
            "-rtc", "base=localtime",
            "-display", headless ? "none" : "cocoa,zoom-to-fit=on,zoom-interpolation=on",
            "-monitor", "stdio",
        ]
        for (index, url) in media.enumerated() {
            args += [
                "-drive", "if=none,id=media\(index),media=cdrom,readonly=on,file=\(url.path)",
                "-device", "usb-storage,drive=media\(index)",
            ]
        }
        return args
    }

    public static func launch(bundle: VMBundle, media: [URL], headless: Bool) throws -> Process {
        let paths = try locate()
        let vars = varsURL(for: bundle)
        if !FileManager.default.fileExists(atPath: vars.path) {
            try FileManager.default.copyItem(at: paths.varsTemplate, to: vars)
        }
        try FileManager.default.createDirectory(at: bundle.logsDirectory, withIntermediateDirectories: true)
        let logURL = bundle.logsDirectory.appendingPathComponent("qemu.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)

        let process = Process()
        process.executableURL = paths.binary
        process.arguments = arguments(bundle: bundle, paths: paths, media: media, headless: headless)
        process.standardInput = Pipe()
        process.standardOutput = log
        process.standardError = log
        try process.run()
        if !media.isEmpty {
            pressKeyForInstaller(process)
        }
        return process
    }

    public static func send(_ command: String, to process: Process) {
        guard process.isRunning, let pipe = process.standardInput as? Pipe else { return }
        try? pipe.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    static func pressKeyForInstaller(_ process: Process) {
        Thread.detachNewThread {
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 1.5)
                send("sendkey ret", to: process)
            }
        }
    }
}
