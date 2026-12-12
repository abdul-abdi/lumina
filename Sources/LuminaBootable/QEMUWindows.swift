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

    public struct DisplaySockets: Sendable, Equatable {
        public var boot: URL
        public var gpu: URL

        public init(boot: URL, gpu: URL) {
            self.boot = boot
            self.gpu = gpu
        }
    }

    static let gpuResolution = (width: 1920, height: 1200)

    public static func displaySockets(for bundle: VMBundle) -> DisplaySockets {
        let run = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lumina/run")
        let id = bundle.manifest.id.uuidString.prefix(8)
        return DisplaySockets(boot: run.appendingPathComponent("\(id).vnc"), gpu: run.appendingPathComponent("\(id)-gpu.vnc"))
    }

    public static func arguments(bundle: VMBundle, paths: Paths, media: [URL], headless: Bool, display: DisplaySockets? = nil) -> [String] {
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
            "-device", "ramfb,id=fb0",
            "-device", "virtio-gpu-pci,id=gpu0,xres=\(gpuResolution.width),yres=\(gpuResolution.height)",
            "-device", "qemu-xhci",
            "-device", "usb-kbd",
            "-device", "usb-tablet",
            "-drive", "if=none,id=sys,format=raw,file=\(bundle.primaryDiskURL.path),discard=unmap,detect-zeroes=unmap",
            "-device", "nvme,drive=sys,serial=lumina0",
            "-nic", "user,model=virtio-net-pci\(m.macAddress.map { ",mac=\($0)" } ?? "")",
            "-rtc", "base=localtime",
            "-display", headless || display != nil ? "none" : "cocoa,zoom-to-fit=on,zoom-interpolation=on",
            "-monitor", "stdio",
        ]
        if let display {
            args += [
                "-vnc", "unix:\(display.boot.path),id=vboot,display=fb0",
                "-vnc", "unix:\(display.gpu.path),id=vgpu,display=gpu0",
            ]
        }
        for (index, url) in media.enumerated() {
            args += [
                "-drive", "if=none,id=media\(index),media=cdrom,readonly=on,file=\(url.path)",
                "-device", "usb-storage,drive=media\(index)",
            ]
        }
        return args
    }

    public static func launch(bundle: VMBundle, media: [URL], headless: Bool, display: DisplaySockets? = nil) throws -> Process {
        let paths = try locate()
        if let display {
            try FileManager.default.createDirectory(at: display.boot.deletingLastPathComponent(), withIntermediateDirectories: true)
            for socket in [display.boot, display.gpu] { try? FileManager.default.removeItem(at: socket) }
        }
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
        process.arguments = arguments(bundle: bundle, paths: paths, media: media, headless: headless, display: display)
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

    static let bootPromptKey = "down"

    static func pressKeyForInstaller(_ process: Process) {
        Thread.detachNewThread {
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 1.5)
                send("sendkey \(bootPromptKey)", to: process)
            }
        }
    }
}
