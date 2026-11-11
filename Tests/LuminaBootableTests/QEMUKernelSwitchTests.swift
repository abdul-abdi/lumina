import Foundation
import Testing
@testable import LuminaBootable

@Suite struct QEMUKernelSwitchTests {
    @Test func bootsTheVMDiskAndSeedHeadlessAndExitsOnPowerOff() {
        let root = URL(fileURLWithPath: "/tmp/vm")
        let manifest = VMBundleManifest(
            id: UUID(), name: "u", osFamily: .linux, osVariant: "ubuntu-26.04",
            memoryBytes: 6 << 30, cpuCount: 4, diskBytes: 32 << 30,
            createdAt: Date(timeIntervalSince1970: 0), lastBootedAt: nil
        )
        let bundle = VMBundle(rootURL: root, manifest: manifest)
        let paths = QEMUWindows.Paths(
            binary: URL(fileURLWithPath: "/q/bin/qemu-system-aarch64"),
            firmware: URL(fileURLWithPath: "/q/code.fd"),
            varsTemplate: URL(fileURLWithPath: "/q/vars.fd")
        )
        let args = QEMUKernelSwitch.arguments(
            for: bundle, seed: root.appendingPathComponent("cidata.iso"), paths: paths,
            vars: root.appendingPathComponent("v.fd"), serialLog: root.appendingPathComponent("s.log")
        )
        let joined = args.joined(separator: " ")
        #expect(joined.contains("-accel hvf"))
        #expect(joined.contains("-smp 4 -m 6144"))
        #expect(joined.contains("file=/tmp/vm/disk.img"))
        #expect(joined.contains("readonly=on,file=/tmp/vm/cidata.iso"))
        #expect(joined.contains("-display none"))
        #expect(args.last == "-no-reboot")
    }
}
