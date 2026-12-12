import Security
import Darwin
import Foundation

struct TaskModelKeyFile: TaskModelKeyStore {
    private static let permissions: mode_t = 0o600

    let fileURL: URL

    static func applicationSupport() -> Self {
        let directory = URL.applicationSupportDirectory.appending(path: "Yohar Life Credentials", directoryHint: .isDirectory)
        return Self(fileURL: directory.appending(path: "model-api-keys.json"))
    }

    func configuredProviders() throws -> Set<CloudTaskModelProvider> {
        Set(try keys().keys.compactMap(CloudTaskModelProvider.init(rawValue:)))
    }

    func key(for provider: CloudTaskModelProvider) throws -> String {
        guard let key = try keys()[provider.rawValue] else { throw CloudTaskModelError.keyMissing }
        return key
    }

    func save(_ entered: String, for provider: CloudTaskModelProvider) throws {
        let key = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValid(key) else { throw CloudTaskModelError.invalidKey }
        var entries = try keys()
        entries[provider.rawValue] = key
        try replace(with: entries)
    }

    func removeKey(for provider: CloudTaskModelProvider) throws {
        var entries = try keys()
        guard entries.removeValue(forKey: provider.rawValue) != nil else { return }
        if entries.isEmpty {
            guard unlink(fileURL.path) == 0 else { throw CloudTaskModelError.keyStorage }
        } else {
            try replace(with: entries)
        }
    }

    private static func isValid(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (33...126).contains($0.value) }
    }

    private func keys() throws -> [String: String] {
        let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return [:] }
            throw CloudTaskModelError.keyStorage
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, (info.st_mode & 0o7777) == Self.permissions,
              info.st_uid == geteuid(),
              let data = try? handle.readToEnd(),
              let entries = try? JSONDecoder().decode([String: String].self, from: data),
              entries.values.allSatisfy(Self.isValid)
        else { throw CloudTaskModelError.keyStorage }
        return entries
    }

    private func replace(with entries: [String: String]) throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            let data = try JSONEncoder().encode(entries)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let temporary = directory.appending(path: ".model-api-keys.\(UUID().uuidString)")
            let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, Self.permissions)
            guard descriptor >= 0 else { throw CloudTaskModelError.keyStorage }
            defer { _ = unlink(temporary.path) }

            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            guard fchmod(descriptor, Self.permissions) == 0 else { throw CloudTaskModelError.keyStorage }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, fileURL.path) == 0 else { throw CloudTaskModelError.keyStorage }
        } catch {
            throw CloudTaskModelError.keyStorage
        }
    }
}

// Never replace a newer Keychain value with an old file after interrupted migration.
func migrateModelKeys(from legacy: any TaskModelKeyStore, to destination: any TaskModelKeyStore) throws {
    for provider in try legacy.configuredProviders() {
        let original = try legacy.key(for: provider)
        do {
            guard try destination.key(for: provider) == original else { throw CloudTaskModelError.keyStorage }
        } catch CloudTaskModelError.keyMissing {
            try destination.save(original, for: provider)
            guard try destination.key(for: provider) == original else { throw CloudTaskModelError.keyStorage }
        }
        try legacy.removeKey(for: provider)
    }
}

struct MacModelKeychain: TaskModelKeyStore {
    private let service = "life.yohar.mac.model-api-key"

    func configuredProviders() throws -> Set<CloudTaskModelProvider> {
        try migrateModelKeys(from: TaskModelKeyFile.applicationSupport(), to: self)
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
