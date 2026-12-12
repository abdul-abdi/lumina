import Foundation

public enum QEMUKernelSwitch {
    public struct Error: Swift.Error, CustomStringConvertible {
        public let description: String
    }

    public static var isAvailable: Bool { (try? QEMUWindows.locate()) != nil }

    public static func arguments(for bundle: VMBundle, seed: URL, paths: QEMUWindows.Paths, vars: URL, serialLog: URL) -> [String] {
        let m = bundle.manifest
        return [
            "-name", "\(m.name) (16 KiB kernel switch)",
            "-machine", "virt,highmem=on",
            "-accel", "hvf",
            "-cpu", "host",
            "-smp", "\(m.cpuCount)",
            "-m", "\(m.memoryBytes / 1_048_576)",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(paths.firmware.path)",
            "-drive", "if=pflash,format=raw,file=\(vars.path)",
            "-drive", "if=virtio,format=raw,file=\(bundle.primaryDiskURL.path),discard=unmap",
            "-drive", "if=virtio,format=raw,readonly=on,file=\(seed.path)",
            "-nic", "user,model=virtio-net-pci",
            "-display", "none",
            "-serial", "file:\(serialLog.path)",
            "-monitor", "none",
            "-no-reboot",
        ]
    }

    public static func run(bundle: VMBundle, seed: URL, timeout: Duration = .seconds(1800)) async throws {
        let paths = try QEMUWindows.locate()
        let fm = FileManager.default
        let vars = bundle.rootURL.appendingPathComponent("qemu-kernel-switch-vars.fd")
        try? fm.removeItem(at: vars)
        try fm.copyItem(at: paths.varsTemplate, to: vars)
        defer { try? fm.removeItem(at: vars) }
        try fm.createDirectory(at: bundle.logsDirectory, withIntermediateDirectories: true)
        let serialLog = bundle.logsDirectory.appendingPathComponent("kernel-switch-serial.log")

        let qemu = Process()
        qemu.executableURL = paths.binary
        qemu.arguments = arguments(for: bundle, seed: seed, paths: paths, vars: vars, serialLog: serialLog)
        qemu.standardOutput = FileHandle.nullDevice
        let stderr = Pipe()
        qemu.standardError = stderr
        let exited = AsyncStream<Int32>.makeStream()
        qemu.terminationHandler = { exited.continuation.yield($0.terminationStatus); exited.continuation.finish() }
        try qemu.run()

        let status = await withTaskGroup(of: Int32?.self) { group -> Int32? in
            group.addTask { for await code in exited.stream { return code }; return nil }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        guard let status else {
            qemu.terminate()
            throw Error(description: "the 16 KiB kernel switch did not finish within \(timeout); see \(serialLog.lastPathComponent)")
        }
        guard status == 0 else {
            let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw Error(description: "QEMU stopped during the 16 KiB kernel switch (status \(status)): \(message)")
        }
    }
}
