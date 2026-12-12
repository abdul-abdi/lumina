import Foundation
import Testing
@testable import LuminaBootable

@Suite struct VMAccountTests {
    @Test func usernameFollowsTheMacUserAndStaysPortable() {
        #expect(VMAccount.username(from: "AbdullahiAbdi") == "abdullahiabdi")
        #expect(VMAccount.username(from: "jo.hn smith") == "johnsmith")
        #expect(VMAccount.username(from: "1password") == "lumina")
        #expect(VMAccount.username(from: "") == "lumina")
        #expect(VMAccount.username(from: String(repeating: "a", count: 40)).count == 20)
    }

    @Test func passwordHashIsSHA512Crypt() {
        let hash = VMAccount(user: "ada", password: "pw").passwordHash()
        #expect(hash.hasPrefix("$6$"))
        #expect(!hash.contains("pw$"))
    }

    @Test func ubuntuSeedUsesTheAccountAndSignsInAutomatically() throws {
        let seed = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lumina-ubuntu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: seed) }
        try UbuntuAutoinstall.write(into: seed, account: VMAccount(user: "ada", password: "pw"))
        let data = try String(contentsOf: seed.appendingPathComponent("user-data"), encoding: .utf8)
        #expect(data.contains("username: ada"))
        #expect(data.contains("AutomaticLogin=ada"))
        #expect(!data.contains("\"pw\""))
    }
}
