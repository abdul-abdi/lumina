import Foundation
import Testing
@testable import LuminaBootable

@Suite struct QEMUWindowsTests {
    private let paths = QEMUWindows.Paths(
        binary: URL(fileURLWithPath: "/opt/homebrew/bin/qemu-system-aarch64"),
        firmware: URL(fileURLWithPath: "/q/edk2-aarch64-code.fd"),
        varsTemplate: URL(fileURLWithPath: "/q/edk2-arm-vars.fd")
    )

    private func bundle() -> VMBundle {
        VMBundle(rootURL: URL(fileURLWithPath: "/vms/win"), manifest: VMBundleManifest(
            id: UUID(), name: "Windows 11", osFamily: .windows, osVariant: "windows-11-arm",
            memoryBytes: 8 * 1024 * 1024 * 1024, cpuCount: 4, diskBytes: 64 * 1024 * 1024 * 1024,
            createdAt: Date(timeIntervalSince1970: 0), lastBootedAt: nil
        ))
    }

    private func value(after flag: String, in args: [String]) -> [String] {
        args.indices.filter { args[$0] == flag && $0 + 1 < args.count }.map { args[$0 + 1] }
    }

    @Test func firstBootAttachesInstallerAndSeedsAsUSBMedia() {
        let args = QEMUWindows.arguments(
            bundle: bundle(), paths: paths,
            media: [URL(fileURLWithPath: "/isos/win.iso"), URL(fileURLWithPath: "/vms/win/autounattend.iso")],
            headless: false
        )
        #expect(value(after: "-accel", in: args) == ["hvf"])
        #expect(value(after: "-smp", in: args) == ["4"])
        #expect(value(after: "-m", in: args) == ["8192"])
        let drives = value(after: "-drive", in: args)
        #expect(drives.contains("if=pflash,format=raw,readonly=on,file=/q/edk2-aarch64-code.fd"))
        #expect(drives.contains("if=pflash,format=raw,file=/vms/win/qemu-efi-vars.fd"))
        #expect(drives.contains { $0.hasPrefix("if=none,id=sys,format=raw,file=/vms/win/disk.img") })
        #expect(drives.contains("if=none,id=media0,media=cdrom,readonly=on,file=/isos/win.iso"))
        #expect(drives.contains("if=none,id=media1,media=cdrom,readonly=on,file=/vms/win/autounattend.iso"))
        let devices = value(after: "-device", in: args)
        #expect(devices.contains("nvme,drive=sys,serial=lumina0"))
        #expect(devices.contains("usb-storage,drive=media0"))
        #expect(devices.contains("usb-storage,drive=media1"))
        #expect(devices.contains("ramfb"))
        #expect(value(after: "-display", in: args) == ["cocoa,zoom-to-fit=on,zoom-interpolation=on"])
        #expect(value(after: "-monitor", in: args) == ["stdio"])
    }

    @Test func laterBootsHaveNoMediaAndHeadlessHasNoWindow() {
        let args = QEMUWindows.arguments(bundle: bundle(), paths: paths, media: [], headless: true)
        #expect(!args.joined(separator: " ").contains("usb-storage"))
        #expect(value(after: "-display", in: args) == ["none"])
    }

    @Test func embeddedDisplayServesVNCOnAPrivateSocketWithoutAWindow() {
        let socket = URL(fileURLWithPath: "/Users/x/.lumina/run/ABCD1234.vnc")
        let args = QEMUWindows.arguments(bundle: bundle(), paths: paths, media: [], headless: false, vncSocket: socket)
        #expect(value(after: "-display", in: args) == ["none"])
        #expect(value(after: "-vnc", in: args) == ["unix:/Users/x/.lumina/run/ABCD1234.vnc"])
    }

    @Test func displaySocketPathFitsInSunPath() {
        let path = QEMUWindows.displaySocket(for: bundle()).path
        #expect(path.utf8.count < 104)
        #expect(path.hasSuffix(".vnc"))
    }

    @Test func networkUsesVirtioWithNetKVM() {
        let args = QEMUWindows.arguments(bundle: bundle(), paths: paths, media: [], headless: false)
        #expect(value(after: "-nic", in: args).first?.contains("model=virtio-net-pci") == true)
    }
}
