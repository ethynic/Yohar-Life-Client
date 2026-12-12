import Foundation
import Security

struct TaskModelKeychain: TaskModelKeyStore {
    private let service = "life.yohar.app.model-api-key"

    func configuredProviders() throws -> Set<CloudTaskModelProvider> {
        var providers: Set<CloudTaskModelProvider> = []
        for provider in CloudTaskModelProvider.allCases {
            do {
                _ = try key(for: provider)
                providers.insert(provider)
            } catch CloudTaskModelError.keyMissing {
                continue
            }
        }
        return providers
    }

    func key(for provider: CloudTaskModelProvider) throws -> String {
        var request = query(for: provider)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { throw CloudTaskModelError.keyMissing }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw CloudTaskModelError.keyStorage
        }
        return key
    }

    func save(_ entered: String, for provider: CloudTaskModelProvider) throws {
        let key = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else {
            throw CloudTaskModelError.invalidKey
        }
        let request = query(for: provider)
        let value = [kSecValueData as String: Data(key.utf8)]
        var item = request.merging(value) { _, new in new }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        }
        guard status == errSecSuccess else { throw CloudTaskModelError.keyStorage }
    }

    func removeKey(for provider: CloudTaskModelProvider) throws {
        let status = SecItemDelete(query(for: provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CloudTaskModelError.keyStorage
        }
    }

    private func query(for provider: CloudTaskModelProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
    }
}
