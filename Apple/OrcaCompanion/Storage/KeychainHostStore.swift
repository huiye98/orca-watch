import Foundation
import OrcaCore
import Security

/// Persists paired Orca host credentials in iOS Keychain using
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, ensuring Watch-initiated background
/// wakeups can always read host credentials even while the iPhone screen is locked.
final class KeychainHostStore: Sendable {
    private let service = "com.orcawatch.companion.hosts.v1"
    private let hostsAccount = "paired-hosts"
    private let activeHostKey = "orca.watch.activeHostId"

    func loadHosts() -> [PairedHostProfile] {
        guard let data = readKeychainData(account: hostsAccount) else {
            return []
        }
        return (try? JSONDecoder().decode([PairedHostProfile].self, from: data)) ?? []
    }

    func saveHosts(_ hosts: [PairedHostProfile]) throws {
        let data = try JSONEncoder().encode(hosts)
        try writeKeychainData(data, account: hostsAccount)
    }

    func loadActiveHostId() -> String? {
        UserDefaults.standard.string(forKey: activeHostKey)
    }

    func saveActiveHostId(_ id: String?) {
        if let id {
            UserDefaults.standard.set(id, forKey: activeHostKey)
        } else {
            UserDefaults.standard.removeObject(forKey: activeHostKey)
        }
    }

    private func readKeychainData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func writeKeychainData(_ data: Data, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain 写入失败（OSStatus \(status)）"]
            )
        }
    }
}
