import Foundation
import Security

public enum UbuntuAutoinstall {
    public static func write(into seed: URL, account: VMAccount) throws {
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        let user = account.user
        let hash = account.passwordHash()
        let userData = """
        #cloud-config
        autoinstall:
          version: 1
          locale: en_US.UTF-8
          keyboard:
            layout: us
          identity:
            hostname: lumina-vm
            username: \(user)
            password: "\(hash)"
          ssh:
            install-server: true
            allow-pw: true
          storage:
            layout:
              name: direct
          packages:
            - ubuntu-desktop-minimal
          late-commands:
            - curtin in-target -- sh -c 'printf "[daemon]\\nAutomaticLoginEnable=true\\nAutomaticLogin=\(user)\\n" > /etc/gdm3/custom.conf'
          shutdown: poweroff

        """
        try Data(userData.utf8).write(to: seed.appendingPathComponent("user-data"))
        try Data("instance-id: lumina-ubuntu\n".utf8).write(to: seed.appendingPathComponent("meta-data"))
    }
}
