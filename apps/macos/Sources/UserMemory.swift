import Foundation

enum MemorySection: String, Codable, CaseIterable {
    case profile = "用户概况"
    case background = "个人背景与经历"
    case values = "世界观与价值观"
    case preferences = "喜恶与偏好"
    case recentFocus = "近期关注"
    case assistantRequirements = "对智能体的要求"
}

struct MemoryEntry: Equatable {
    let section: MemorySection
    let summary: String
    let metadata: Metadata

    struct Metadata: Codable, Equatable {
        enum Basis: String, Codable { case userStatement, modelSummary }

        let sourceIDs: [String]
        let keywords: [String]
        let updatedAt: Date
        let basis: Basis
    }

    func keyword(for task: TaskRecord) -> String? {
        guard section == .recentFocus else { return nil }
        let text = task.title + "\n" + task.notesForContext
        return metadata.keywords.first { text.localizedCaseInsensitiveContains($0) }
    }
}

struct MemoryInteraction: Codable, Equatable {
    enum Kind: String, Codable { case focusUpdate, taskInput }

    let id: UUID
    let kind: Kind
    let text: String
    let taskID: UUID?
    let recordedAt: Date

    init(kind: Kind, text: String, taskID: UUID? = nil, recordedAt: Date = .now) {
        id = UUID()
        self.kind = kind
        self.text = text
        self.taskID = taskID
        self.recordedAt = recordedAt
    }

    var sourceID: String { "interaction.\(id.uuidString)" }
}

struct MemoryEvidence: Equatable {
    let id: String
    let text: String
    let date: Date
    let isExplicitStatement: Bool
}

struct MemoryProposal {
    let section: MemorySection
    let summary: String
    let keywords: [String]
    let sourceIDs: [String]
}

struct UserMemoryStore {
    let directory: URL

    private var memoryDirectory: URL { directory.appending(path: "memory", directoryHint: .isDirectory) }
    private var document: URL { memoryDirectory.appending(path: "user-memory.md") }
    private var records: URL { memoryDirectory.appending(path: "records.json") }
    private static let metadataPrefix = "<!-- yohar-memory "

    func entries() throws -> [MemoryEntry] {
        guard let data = try readIfPresent(document) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var result: [MemoryEntry] = []
        var section: MemorySection?
        var summary: String?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                section = MemorySection(rawValue: String(line.dropFirst(3)))
                summary = nil
            } else if line.hasPrefix("- ") {
                summary = String(line.dropFirst(2))
            } else if line.hasPrefix(Self.metadataPrefix), line.hasSuffix(" -->"),
                      let section, let summary, !summary.isEmpty {
                let json = line.dropFirst(Self.metadataPrefix.count).dropLast(4)
                let metadata = try decoder().decode(MemoryEntry.Metadata.self, from: Data(json.utf8))
                result.append(MemoryEntry(section: section, summary: summary, metadata: metadata))
            }
        }
        return result
    }

    func save(entries: [MemoryEntry]) throws {
        var text = "# 用户长期记忆\n"
        let encoder = encoder()
        for section in MemorySection.allCases {
            text += "\n## \(section.rawValue)\n"
            for entry in entries where entry.section == section {
                let metadata = try encoder.encode(entry.metadata)
                text += "\n- \(entry.summary)\n\(Self.metadataPrefix)\(String(decoding: metadata, as: UTF8.self)) -->\n"
            }
        }
        try write(Data(text.utf8), to: document)
    }

    func interactions() throws -> [MemoryInteraction] {
        guard let data = try readIfPresent(records) else { return [] }
        return try decoder().decode([MemoryInteraction].self, from: data)
    }

    func save(interactions: [MemoryInteraction]) throws {
        try write(encoder().encode(interactions), to: records)
    }

    private func readIfPresent(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return nil
        }
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: memoryDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
