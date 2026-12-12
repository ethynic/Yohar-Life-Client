import Foundation
import Observation

protocol TaskModelKeyStore {
    func configuredProviders() throws -> Set<CloudTaskModelProvider>
    func key(for provider: CloudTaskModelProvider) throws -> String
    func save(_ entered: String, for provider: CloudTaskModelProvider) throws
    func removeKey(for provider: CloudTaskModelProvider) throws
}

@MainActor
@Observable
final class TaskModelSettings {
    private static let selectionKey = "taskIntakeProvider"
    private static let editConsentKey = "taskEditConsentProvider.v1"

    private let keyStore: any TaskModelKeyStore
    private let defaults: UserDefaults
    private let client: CloudTaskModelClient
    private(set) var defaultProvider: CloudTaskModelProvider?
    private(set) var savedKeys: Set<CloudTaskModelProvider> = []
    private(set) var keyStorageUnavailable = false
    private(set) var connectionRevision = UUID()
    private var discussionGrant: UUID?
    private var notesGrant: UUID?

    var allowsDiscussion: Bool {
        get { discussionGrant == connectionRevision }
        set {
            connectionRevision = UUID()
            discussionGrant = newValue ? connectionRevision : nil
            notesGrant = nil
        }
    }
    var includesNotes: Bool {
        get { allowsDiscussion && notesGrant == connectionRevision }
        set {
            guard allowsDiscussion else { return }
            connectionRevision = UUID()
            discussionGrant = connectionRevision
            notesGrant = newValue ? connectionRevision : nil
        }
    }

    // Permission is scoped to the current session and connection. Check again on retry.
    func discussionModel() throws -> TaskIntake.Model {
        let revision = connectionRevision
        let call = try activeModel()
        return { [weak self] instructions, message in
            guard let self, self.connectionRevision == revision, self.allowsDiscussion else {
                throw DiscussionPermissionRequired()
            }
            let body = try Self.discussionBody(message, includeNotes: self.includesNotes)
            let result = try await call(instructions, body)
            guard self.connectionRevision == revision else { throw CloudTaskModelError.invalidResponse }
            return result
        }
    }

    static func discussionBody(_ json: String, includeNotes: Bool) throws -> String {
        guard var context = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw CloudTaskModelError.invalidResponse
        }
        if !includeNotes { context.removeValue(forKey: "notes") }
        return String(decoding: try JSONSerialization.data(withJSONObject: context), as: UTF8.self)
    }

    private var selectedModels: [CloudTaskModelProvider: CloudTaskModel] = [:]

    #if os(macOS)
    convenience init(keyFile: any TaskModelKeyStore = MacModelKeychain(), defaults: UserDefaults = .standard,
                     client: CloudTaskModelClient = CloudTaskModelClient()) {
        self.init(keyStore: keyFile, defaults: defaults, client: client)
    }
    #endif

    init(keyStore: any TaskModelKeyStore, defaults: UserDefaults = .standard,
         client: CloudTaskModelClient = CloudTaskModelClient()) {
        self.keyStore = keyStore
        self.defaults = defaults
        self.client = client
        defaultProvider = defaults.string(forKey: Self.selectionKey).flatMap(CloudTaskModelProvider.init(rawValue:))
        for provider in CloudTaskModelProvider.allCases {
            if let raw = defaults.string(forKey: Self.modelKey(provider)),
               let model = CloudTaskModel(rawValue: raw), provider.models.contains(model) {
                selectedModels[provider] = model
            }
        }
        refreshKeyStatus()
    }

    var hasActiveConfiguration: Bool {
        defaultProvider.map(savedKeys.contains) ?? false
    }

    var assistantProvider: CloudTaskModelProvider? {
        hasActiveConfiguration ? defaultProvider : nil
    }

    func selectedModel(for provider: CloudTaskModelProvider) -> CloudTaskModel {
        selectedModels[provider] ?? provider.defaultModel
    }

    func selectModel(_ model: CloudTaskModel, for provider: CloudTaskModelProvider) {
        guard provider.models.contains(model), model != selectedModel(for: provider) else { return }
        if provider == assistantProvider { connectionRevision = UUID() }
        selectedModels[provider] = model
        defaults.set(model.rawValue, forKey: Self.modelKey(provider))
    }

    private static func modelKey(_ provider: CloudTaskModelProvider) -> String {
        "taskIntakeModel.\(provider.rawValue)"
    }

    func refreshKeyStatus() {
        let previousProvider = assistantProvider
        do {
            savedKeys = try keyStore.configuredProviders()
            keyStorageUnavailable = false
        } catch {
            savedKeys = []
            keyStorageUnavailable = true
        }
        if assistantProvider != previousProvider { connectionRevision = UUID() }
    }

    func saveKey(_ key: String, for provider: CloudTaskModelProvider) throws {
        try keyStore.save(key, for: provider)
        recordSavedKey(for: provider)
        if provider == defaultProvider { connectionRevision = UUID() }
    }

    func saveKeyAndUse(_ key: String, for provider: CloudTaskModelProvider) throws {
        // Saving is the fallible step. Commit the default preference only after it succeeds.
        try keyStore.save(key, for: provider)
        recordSavedKey(for: provider)
        recordDefault(provider)
        connectionRevision = UUID()
    }

    func useDefault(_ provider: CloudTaskModelProvider?) throws {
        let previousProvider = assistantProvider
        if let provider {
            _ = try keyStore.key(for: provider)
            recordSavedKey(for: provider)
        }
        recordDefault(provider)
        if assistantProvider != previousProvider { connectionRevision = UUID() }
    }

    private func recordSavedKey(for provider: CloudTaskModelProvider) {
        savedKeys.insert(provider)
        keyStorageUnavailable = false
    }

    private func recordDefault(_ provider: CloudTaskModelProvider?) {
        defaults.set(provider?.rawValue, forKey: Self.selectionKey)
        defaults.set(provider?.rawValue, forKey: Self.editConsentKey)
        if provider != defaultProvider { connectionRevision = UUID() }
        defaultProvider = provider
    }

    func permitsEdits(for provider: CloudTaskModelProvider) -> Bool {
        defaultProvider == provider && defaults.string(forKey: Self.editConsentKey) == provider.rawValue
    }

    func allowEdits(for provider: CloudTaskModelProvider) {
        guard provider == defaultProvider else { return }
        defaults.set(provider.rawValue, forKey: Self.editConsentKey)
    }

    func removeKey(for provider: CloudTaskModelProvider) throws {
        try keyStore.removeKey(for: provider)
        if defaultProvider == provider {
            recordDefault(nil)
            connectionRevision = UUID()
        }
        savedKeys.remove(provider)
        keyStorageUnavailable = false
    }

    func activeModel() throws -> TaskIntake.Model {
        guard let provider = defaultProvider else { throw CloudTaskModelError.keyMissing }
        return try modelConnection(for: provider)
    }

    private func modelConnection(for provider: CloudTaskModelProvider) throws -> TaskIntake.Model {
        let key = try keyStore.key(for: provider)
        let model = selectedModel(for: provider)
        return { [client] instructions, message in
            try Task.checkCancellation()
            return try await client.request(provider: provider, model: model, key: key,
                                            instructions: instructions, message: message)
        }
    }

    func testConnection(for provider: CloudTaskModelProvider) async throws {
        let sample = "整理连接测试示例文件"
        let intake = TaskIntake(now: Date(timeIntervalSince1970: 1_767_225_600), timeZone: .gmt)
        let turn = try await intake.conversation([.init(role: .user, text: sample)], using: modelConnection(for: provider))
        guard case .draft = turn else { throw CloudTaskModelError.invalidResponse }
    }
}

struct DiscussionPermissionRequired: Error {}
