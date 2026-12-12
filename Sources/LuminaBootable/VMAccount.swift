import Foundation
import Security

public struct VMAccount: Sendable, Equatable {
    public let user: String
    public let password: String

    public init(user: String, password: String) {
        self.user = user
        self.password = password
    }

    public static let keychainService = "lumina-vm-account"

    public static func username(from macUser: String = NSUserName()) -> String {
        let name = String(macUser.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.prefix(20))
        guard let first = name.first, first.isLetter || first == "_" else { return "lumina" }
        return name
    }

    public static var saved: VMAccount? {
        guard let password = readPassword(service: keychainService) ?? omarchyPassword() else { return nil }
        return VMAccount(user: username(), password: password)
    }

    public static func shared() throws -> VMAccount {
        if let password = readPassword(service: keychainService) {
            return VMAccount(user: username(), password: password)
        }
        let password = try omarchyPassword() ?? generatedPassword()
        try storePassword(password, account: username(), service: keychainService)
        return VMAccount(user: username(), password: password)
    }

    public func passwordHash() -> String {
        var saltBytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        return OmarchySeed.sha512Crypt(password, salt: String(saltBytes.map { OmarchySeed.cryptAlphabet[Int($0) % 64] }))
    }

    static func omarchyPassword(in library: URL = VMBundle.libraryRoot) -> String? {
        let roots = (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        return roots.lazy
            .compactMap { try? VMBundle.load(from: $0) }
            .filter { $0.manifest.osVariant.lowercased() == "omarchy" }
            .compactMap { readPassword(service: OmarchySeed.keychainService(for: $0)) }
            .first
    }

    static func generatedPassword() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 18)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw OmarchySeed.Error(description: "could not generate a password")
        }
        return Data(bytes).base64EncodedString()
    }

    static func readPassword(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func storePassword(_ password: String, account: String, service: String) throws {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(match as CFDictionary)
        var item = match
        item[kSecAttrAccount as String] = account
        item[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw OmarchySeed.Error(description: "could not save the VM password to the Keychain (OSStatus \(status))")
        }
    }
}
