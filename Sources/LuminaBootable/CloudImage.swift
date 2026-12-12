import CryptoKit
import Foundation
import Lumina
import Security

public struct CloudImage: Sendable, Equatable {
    public enum DiskFormat: Sendable, Equatable {
        case archive(member: String)
        case qcow2
    }

    public enum Kernel16K: Sendable, Equatable {
        case distro
        case debianChannel
    }

    public let url: URL
    public let sha256: String?
    public let sha512: String?
    public let packages: [String]
    public let usesDebianMirror: Bool
    public var disk = DiskFormat.archive(member: "disk.raw")
    public var kernel16k = Kernel16K.distro

    public static func forVariant(_ variant: String) -> CloudImage? {
        switch variant {
        case "debian-13":
            return CloudImage(
                url: URL(string: "https://cloud.debian.org/images/cloud/trixie/20261103-2651/debian-13-generic-arm64-20261103-2651.tar.xz")!,
                sha256: nil,
                sha512: "5b713fb491e326ddb8eb10e67114011e7c1ffcbe24248dfc141507f5c81004c8e5cd342931f1803489970262e7f25fb337f49bd2b17278f7526391dc2d469c8d",
                packages: ["task-gnome-desktop"],
                usesDebianMirror: true
            )
        case "kali-rolling":
            return CloudImage(
                url: URL(string: "https://kali.download/cloud-images/kali-2026.3/kali-linux-2026.3-cloud-genericcloud-arm64.tar.xz")!,
                sha256: "99710b573bf64fb6d995fac564923c1d24881cad6a2002ea9c88f4fb48cf78af",
                sha512: nil,
                packages: ["kali-desktop-xfce"],
                usesDebianMirror: false
            )
        case "ubuntu-26.04":
            return CloudImage(
                url: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release-20261016/ubuntu-26.04-server-cloudimg-arm64.img")!,
                sha256: "8eb876c2ccc4b6ff89e4a65d511815923b285e04503ba465809bf587f763da24",
                sha512: nil,
                packages: ["ubuntu-desktop-minimal"],
                usesDebianMirror: false,
                disk: .qcow2,
                kernel16k: .debianChannel
            )
        default:
            return nil
        }
    }

    func matches(fileAt url: URL) throws -> Bool {
        if let sha256 { return try ISOVerifier.sha256Hex(ofFileAt: url).lowercased() == sha256 }
        guard let sha512 else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA512()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == sha512
    }

    public func fetch(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let destination = InstallerSource.cacheRoot.appendingPathComponent("cloud").appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = destination.appendingPathExtension("download")
        try await MacOSRestore.download(url, to: staged, progress: progress)
        guard try matches(fileAt: staged) else {
            try? FileManager.default.removeItem(at: staged)
            throw MacOSRestore.Error(description: "\(url.lastPathComponent) failed its checksum; the download was discarded")
        }
        try FileManager.default.moveItem(at: staged, to: destination)
        return destination
    }
}

public enum CloudInitSeed {
    public static func write(into seed: URL, image: CloudImage, mirror: String, account: VMAccount) throws {
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try Data(userData(image: image, mirror: mirror, user: account.user, passwordHash: account.passwordHash()).utf8)
            .write(to: seed.appendingPathComponent("user-data"))
        try Data("instance-id: lumina-\(UUID().uuidString.lowercased())\nlocal-hostname: lumina-vm\n".utf8)
            .write(to: seed.appendingPathComponent("meta-data"))
        try Data(networkConfig.utf8).write(to: seed.appendingPathComponent("network-config"))
    }

    static let networkConfig = """
    version: 2
    ethernets:
      lumina:
        match:
          name: "e*"
        dhcp4: true

    """

    static func userData(image: CloudImage, mirror: String, user: String = "lumina", passwordHash: String) -> String {
        let useMirror = image.usesDebianMirror && mirror != DebianMirror.fallback
        let mirrorStep = useMirror
            ? """
                  for f in /etc/apt/mirrors/debian.list /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list; do
                    if [ -f "$f" ]; then sed -i -E 's#https?://deb\\.debian\\.org/debian/?$#http://\(mirror)/debian#' "$f"; fi
                  done

            """
            : ""
        let debianChannel = image.kernel16k == .debianChannel
            ? """
                    retry apt-get update
                    retry apt-get install -y debian-archive-keyring
                    printf 'Types: deb\\nURIs: http://deb.debian.org/debian\\nSuites: trixie trixie-updates\\nComponents: main\\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\\n\\nTypes: deb\\nURIs: http://deb.debian.org/debian-security\\nSuites: trixie-security\\nComponents: main\\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\\n' > /etc/apt/sources.list.d/lumina-16k-kernel.sources
                    printf 'Package: *\\nPin: origin deb.debian.org\\nPin-Priority: 1\\n\\nPackage: linux-image-arm64-16k linux-image-*-arm64-16k\\nPin: origin deb.debian.org\\nPin-Priority: 990\\n' > /etc/apt/preferences.d/lumina-16k-kernel

            """
            : ""
        let switchStep = """
                  tries=$(cat /var/lib/lumina/16k-tries 2>/dev/null || echo 0)
                  if [ "$(getconf PAGESIZE)" != 16384 ] && [ ! -e /var/lib/lumina/16k-installed ] && [ "$tries" -lt 3 ]; then
                    echo $((tries + 1)) > /var/lib/lumina/16k-tries
                    echo "Lumina: moving to the 16 KiB-page kernel, then powering off once."
            \(debianChannel)        retry apt-get update
                    retry apt-get purge -y linux-image-arm64-16k+ $(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\\n' | awk '$1 == "ii" && $2 ~ /^linux-(image|binary|modules)-/ && $2 !~ /16k/ {print $2}')
                    touch /var/lib/lumina/16k-installed
                    systemctl poweroff
                    exit 0
                  fi
                  if [ "$(getconf PAGESIZE)" != 16384 ]; then echo "Lumina: the 16 KiB-page kernel switch did not finish; staying on this kernel."; fi

            """
        return """
        #cloud-config
        hostname: lumina-vm
        users:
          - name: \(user)
            gecos: Lumina User
            groups: [sudo]
            shell: /bin/bash
            lock_passwd: false
            passwd: "\(passwordHash)"
        ssh_pwauth: true
        write_files:
          - path: /etc/systemd/network/90-lumina.network
            content: |
              [Match]
              Name=e*
              [Network]
              DHCP=ipv4
          - path: /usr/local/sbin/lumina-desktop-setup
            permissions: '0755'
            content: |
              #!/bin/sh
              set -eu
              export DEBIAN_FRONTEND=noninteractive
              retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 5 ] && return 1; sync; echo 3 > /proc/sys/vm/drop_caches; sleep 15; done; }
              mkdir -p /var/lib/lumina
              retry dpkg --configure -a
        \(mirrorStep)\(switchStep)      echo "Lumina: installing the desktop. This takes 10 to 20 minutes."
              retry apt-get update
              retry apt-get install -y \(image.packages.joined(separator: " "))
              if command -v NetworkManager >/dev/null; then
                rm -f /etc/systemd/network/90-lumina.network /etc/netplan/50-cloud-init.yaml
                if [ -d /etc/netplan ]; then printf 'network:\\n  version: 2\\n  renderer: NetworkManager\\n' > /etc/netplan/01-network-manager-all.yaml; chmod 600 /etc/netplan/01-network-manager-all.yaml; fi
              fi
              gdm=/etc/gdm3/daemon.conf
              if [ -f /etc/gdm3/custom.conf ]; then gdm=/etc/gdm3/custom.conf; fi
              if [ -d /etc/gdm3 ]; then printf '[daemon]\\nAutomaticLoginEnable=true\\nAutomaticLogin=\(user)\\n' > "$gdm"; fi
              if [ -d /etc/lightdm ]; then mkdir -p /etc/lightdm/lightdm.conf.d && printf '[Seat:*]\\nautologin-user=\(user)\\nautologin-user-timeout=0\\n' > /etc/lightdm/lightdm.conf.d/50-lumina-autologin.conf; fi
              if command -v dconf >/dev/null; then
                mkdir -p /etc/dconf/profile /etc/dconf/db/local.d
                if [ ! -f /etc/dconf/profile/user ]; then printf 'user-db:user\\nsystem-db:local\\n' > /etc/dconf/profile/user; fi
                printf '[org/gnome/desktop/interface]\\nenable-animations=false\\n' > /etc/dconf/db/local.d/00-lumina
                dconf update
              fi
              if [ -f /etc/default/apport ]; then sed -i 's/^enabled=1/enabled=0/' /etc/default/apport; fi
              if [ -d /home/\(user) ]; then install -d -o \(user) -g \(user) /home/\(user)/.config && echo yes > /home/\(user)/.config/gnome-initial-setup-done && chown \(user):\(user) /home/\(user)/.config/gnome-initial-setup-done; fi
              systemctl disable lumina-desktop-setup.service
              systemctl set-default graphical.target
              systemctl --no-block start graphical.target
          - path: /etc/systemd/system/lumina-desktop-setup.service
            content: |
              [Unit]
              Description=Lumina desktop setup
              Wants=network-online.target
              After=network-online.target
              [Service]
              Type=exec
              ExecStart=/usr/local/sbin/lumina-desktop-setup
              StandardOutput=journal+console
              StandardError=journal+console
              [Install]
              WantedBy=multi-user.target
        runcmd:
          - touch /etc/cloud/cloud-init.disabled
          - systemctl enable lumina-desktop-setup.service
          - systemctl start --no-block lumina-desktop-setup.service

        """
    }
}

extension VMBundle {
    public var cloudImageMarker: URL { rootURL.appendingPathComponent("cloud-image") }

    public var usesCloudImage: Bool { FileManager.default.fileExists(atPath: cloudImageMarker.path) }

    public mutating func installCloudImage(archive: URL, format: CloudImage.DiskFormat = .archive(member: "disk.raw")) throws {
        let staging = rootURL.appendingPathComponent(".cloud-image")
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let raw: URL
        switch format {
        case .archive(let member):
            raw = staging.appendingPathComponent(member)
            try Self.runTool("/usr/bin/bsdtar", ["-xf", archive.path, "-C", staging.path, member], action: "unpacking \(archive.lastPathComponent)")
        case .qcow2:
            raw = staging.appendingPathComponent("disk.raw")
            guard let qemuImg = QEMUWindows.prefixes.map({ "\($0)/bin/qemu-img" }).first(where: { fm.fileExists(atPath: $0) }) else {
                throw MacOSRestore.Error(description: "converting \(archive.lastPathComponent) needs qemu-img. Install it with: brew install qemu")
            }
            try Self.runTool(qemuImg, ["convert", "-f", "qcow2", "-O", "raw", archive.path, raw.path], action: "converting \(archive.lastPathComponent)")
        }
        let rawBytes = (try fm.attributesOfItem(atPath: raw.path)[.size] as? UInt64) ?? 0
        let size = max(rawBytes, manifest.diskBytes)
        let handle = try FileHandle(forWritingTo: raw)
        try handle.truncate(atOffset: size)
        try handle.close()
        try? fm.removeItem(at: primaryDiskURL)
        try fm.moveItem(at: raw, to: primaryDiskURL)
        if size != manifest.diskBytes {
            manifest.diskBytes = size
            try save()
        }
        try Data(archive.lastPathComponent.utf8).write(to: cloudImageMarker, options: .atomic)
    }

    private static func runTool(_ path: String, _ arguments: [String], action: String) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: path)
        tool.arguments = arguments
        let stderr = Pipe()
        tool.standardError = stderr
        try tool.run()
        let message = stderr.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else {
            throw MacOSRestore.Error(description: "\(action): \(String(decoding: message, as: UTF8.self))")
        }
    }

    public mutating func prepareCloudImage(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Bool {
        guard manifest.lastBootedAt == nil, pendingISO == nil,
              let image = CloudImage.forVariant(manifest.osVariant) else { return false }
        if usesCloudImage { return true }
        try installCloudImage(archive: try await image.fetch(progress: progress), format: image.disk)
        return true
    }
}
