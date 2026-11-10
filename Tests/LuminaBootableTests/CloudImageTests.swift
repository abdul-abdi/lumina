import Foundation
import Testing
@testable import LuminaBootable

@Suite struct CloudImageTests {
    private func makeBundle(variant: String, diskBytes: UInt64) throws -> VMBundle {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lumina-cloud-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = VMBundleManifest(
            id: UUID(), name: "test", osFamily: .linux, osVariant: variant,
            memoryBytes: 2 << 30, cpuCount: 2, diskBytes: diskBytes,
            createdAt: Date(timeIntervalSince1970: 0), lastBootedAt: nil
        )
        let bundle = VMBundle(rootURL: root, manifest: manifest)
        try DiskImageAllocator.allocate(at: bundle.primaryDiskURL, logicalSize: diskBytes)
        return bundle
    }

    private func makeArchive(rawBytes: Int, in dir: URL) throws -> URL {
        let staging = dir.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var raw = Data(count: rawBytes)
        raw.replaceSubrange(0..<4, with: Data("LUMI".utf8))
        try raw.write(to: staging.appendingPathComponent("disk.raw"))
        let archive = dir.appendingPathComponent("image.tar.xz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        tar.arguments = ["-cJf", archive.path, "-C", staging.path, "disk.raw"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)
        return archive
    }

    @Test func debianAndKaliHavePinnedImages() throws {
        let debian = try #require(CloudImage.forVariant("debian-13"))
        #expect(debian.url.host == "cloud.debian.org")
        #expect(debian.sha512?.count == 128)
        #expect(debian.packages == ["task-gnome-desktop"])
        let kali = try #require(CloudImage.forVariant("kali-rolling"))
        #expect(kali.url.host == "kali.download")
        #expect(kali.sha256?.count == 64)
        #expect(kali.packages == ["kali-desktop-xfce"])
        #expect(CloudImage.forVariant("fedora-42") == nil)
        #expect(CloudImage.forVariant("ubuntu-24.04") == nil)
    }

    @Test func installReplacesTheBlankDiskAndKeepsTheBundleSize() throws {
        var bundle = try makeBundle(variant: "debian-13", diskBytes: 64 << 20)
        let archive = try makeArchive(rawBytes: 4 << 20, in: bundle.rootURL)
        try bundle.installCloudImage(archive: archive)
        let attrs = try FileManager.default.attributesOfItem(atPath: bundle.primaryDiskURL.path)
        #expect((attrs[.size] as? UInt64) == 64 << 20)
        let head = try FileHandle(forReadingFrom: bundle.primaryDiskURL).read(upToCount: 4)
        #expect(head == Data("LUMI".utf8))
        #expect(bundle.usesCloudImage)
        #expect(!FileManager.default.fileExists(atPath: bundle.rootURL.appendingPathComponent(".cloud-image").path))
    }

    @Test func installGrowsTheBundleWhenTheImageIsLarger() throws {
        var bundle = try makeBundle(variant: "kali-rolling", diskBytes: 2 << 20)
        let archive = try makeArchive(rawBytes: 4 << 20, in: bundle.rootURL)
        try bundle.installCloudImage(archive: archive)
        #expect(bundle.manifest.diskBytes == 4 << 20)
        let reloaded = try VMBundle.load(from: bundle.rootURL)
        #expect(reloaded.manifest.diskBytes == 4 << 20)
    }

    @Test func userDataSwitchesTo16KThenInstallsTheDesktop() throws {
        let debian = try #require(CloudImage.forVariant("debian-13"))
        let data = CloudInitSeed.userData(image: debian, mirror: "ftp.acc.umu.se", passwordHash: "$6$salt$hash")
        #expect(data.hasPrefix("#cloud-config\n"))
        #expect(data.contains("name: lumina"))
        #expect(data.contains("passwd: \"$6$salt$hash\""))
        let install = try #require(data.range(of: "apt-get purge -y linux-image-arm64-16k+ "))
        let installed = try #require(data.range(of: "touch /var/lib/lumina/16k-installed"))
        #expect(install.upperBound < installed.lowerBound)
        #expect(data.contains("/^linux-(image|binary|modules)-/"))
        #expect(data.contains("[ \"$tries\" -lt 3 ]"))
        #expect(data.contains("StandardOutput=journal+console"))
        #expect(data.contains("Type=exec"))
        #expect(data.contains("retry dpkg --configure -a\n"))
        let desktop = try #require(data.range(of: "apt-get install -y task-gnome-desktop"))
        let handover = try #require(data.range(of: "rm -f /etc/systemd/network/90-lumina.network /etc/netplan/50-cloud-init.yaml"))
        #expect(desktop.upperBound < handover.lowerBound)
        #expect(data.contains("http://ftp.acc.umu.se/debian"))
        #expect(data.contains("touch /etc/cloud/cloud-init.disabled"))
        #expect(!data.contains("\t"))
    }

    @Test func seedTurnsOnDHCPForTheVMNic() throws {
        let seed = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lumina-seed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: seed) }
        try CloudInitSeed.write(into: seed, image: try #require(CloudImage.forVariant("kali-rolling")), mirror: DebianMirror.fallback, account: VMAccount(user: "ada", password: "pw"))
        let names = try FileManager.default.contentsOfDirectory(atPath: seed.path).sorted()
        #expect(names == ["meta-data", "network-config", "user-data"])
        let network = try String(contentsOf: seed.appendingPathComponent("network-config"), encoding: .utf8)
        #expect(network.contains("name: \"e*\""))
        #expect(network.contains("dhcp4: true"))
        let userData = try String(contentsOf: seed.appendingPathComponent("user-data"), encoding: .utf8)
        #expect(userData.contains("path: /etc/systemd/network/90-lumina.network"))
        #expect(userData.contains("DHCP=ipv4"))
        #expect(userData.contains("- name: ada"))
        #expect(!userData.contains("passwd: \"pw\""))
    }

    @Test func desktopSignsInAutomatically() throws {
        let debian = try #require(CloudImage.forVariant("debian-13"))
        let data = CloudInitSeed.userData(image: debian, mirror: DebianMirror.fallback, user: "ada", passwordHash: "$6$s$h")
        #expect(data.contains("AutomaticLoginEnable=true\\nAutomaticLogin=ada"))
        #expect(data.contains("autologin-user=ada"))
        let install = try #require(data.range(of: "apt-get install -y task-gnome-desktop"))
        let autologin = try #require(data.range(of: "/etc/gdm3/daemon.conf"))
        #expect(install.upperBound < autologin.lowerBound)
    }

    @Test func kaliUserDataKeepsItsOwnMirror() throws {
        let kali = try #require(CloudImage.forVariant("kali-rolling"))
        let data = CloudInitSeed.userData(image: kali, mirror: "ftp.acc.umu.se", passwordHash: "$6$s$h")
        #expect(data.contains("apt-get install -y kali-desktop-xfce"))
        #expect(!data.contains("ftp.acc.umu.se"))
    }
}
