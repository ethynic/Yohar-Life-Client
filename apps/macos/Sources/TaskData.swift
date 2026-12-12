import Foundation
import CryptoKit
import Darwin
import UniformTypeIdentifiers

struct TaskDay: Codable, Hashable, Comparable {
    private let value: String

    init(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) {
        let calendar = Self.calendar(timeZone)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        value = String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let day = Self(iso8601: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid task date")
        }
        self = day
    }

    init?(iso8601 value: String) {
        guard value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil else { return nil }
        self.value = value
        guard let date = date(in: .gmt), Self(date, timeZone: .gmt) == self else { return nil }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    var iso8601: String { value }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    func addingDays(_ count: Int) -> Self? {
        let timeZone = TimeZone.gmt
        guard let date = date(in: timeZone),
              let next = Self.calendar(timeZone).date(byAdding: .day, value: count, to: date)
        else { return nil }
        return Self(next, timeZone: timeZone)
    }

    func date(in timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
        return Self.calendar(timeZone).date(from: components)
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

struct TaskRecord: Codable, Equatable, Identifiable {
    static let suggestedChecksHeading = "建议准备："
    static let suggestedChecksEnglishHeading = "Suggested checks:"
    static let priorDraftReferenceHeading = "先前草稿（待核对）"

    var id = UUID()
    var title: String
    var notes = ""
    var dueOn: TaskDay?
    var plannedOn: TaskDay?
    var reminderAt: Date?
    var completedAt: Date?
    var completedOn: TaskDay?
    var tagIds: [String]? = []
    var attachmentIds: [UUID]? = []
    var executionSuggestions: [String]?
    var createdAt = Date()
    var updatedAt = Date()
    var revision: Int?
    var assistantSuggestedNotes: [String]?

    var notesForContext: String {
        let facts = Self.notesAndDraftReference(Self.notesBeforeSuggestions(notes)).facts
        return (assistantSuggestedNotes ?? []).reduce(facts) { result, suggestion in
            guard !suggestion.isEmpty else { return result }
            return result.replacingOccurrences(of: suggestion, with: "")
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func notesBeforeSuggestions(_ notes: String) -> String {
        splitNotes(notes, at: [suggestedChecksHeading, suggestedChecksEnglishHeading]).facts
    }

    static func notesAndDraftReference(_ notes: String) -> (facts: String, reference: String?) {
        splitNotes(notes, at: [priorDraftReferenceHeading])
    }

    private static func splitNotes(_ notes: String, at headings: [String]) -> (facts: String, reference: String?) {
        let heading = notes.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first { line in
            headings.contains(line.trimmingCharacters(in: .whitespaces))
        }
        guard let heading else { return (notes, nil) }
        return (notes[..<heading.startIndex].trimmingCharacters(in: .whitespacesAndNewlines),
                notes[heading.endIndex...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func isInToday(_ today: TaskDay) -> Bool {
        completedAt == nil && (dueOn == today || plannedOn == today)
    }

    var todayPriority: Int {
        let ids = tagIds ?? []
        return (ids.contains(TaskTag.importantId) ? 2 : 0) + (ids.contains(TaskTag.urgentId) ? 1 : 0)
    }
}

enum TaskTagColor: String, Codable, CaseIterable {
    case orange, red, blue, green, purple, pink
}

struct TaskTag: Codable, Equatable, Identifiable {
    static let importantId = "builtin:important"
    static let urgentId = "builtin:urgent"
    static var builtIn: [Self] {
        [
            Self(id: importantId, name: String(localized: "重要"), color: .orange),
            Self(id: urgentId, name: String(localized: "紧急"), color: .red),
        ]
    }

    var id = UUID().uuidString
    let name: String
    let color: TaskTagColor
}

struct TaskAttachment: Codable, Equatable, Identifiable {
    let id: UUID
    let originalFileName: String
    let contentType: String
    let byteCount: Int64
    let sha256: String
}

struct AttachmentSelection: Identifiable {
    let id = UUID()
    let url: URL
    let fileName: String
    let byteCount: Int64
    let contentType: String

    init(url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize else {
            throw TaskFileStore.StoreError.invalidAttachment
        }
        self.url = url
        fileName = url.lastPathComponent
        byteCount = Int64(fileSize)
        contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.identifier
            ?? UTType(filenameExtension: url.pathExtension)?.identifier
            ?? UTType.data.identifier
    }
}

struct TaskSnapshot: Codable, Equatable {
    var format = "yohar-life.tasks"
    var schemaVersion = 1
    var datasetId = UUID()
    var snapshotId = UUID()
    var tasks: [TaskRecord] = []
    var tags: [TaskTag]? = []
    var attachments: [TaskAttachment]? = []
    var scopedAssistantReceipts: [ScopedTaskAssistantReceipt]?

    func weeklyReview(through today: TaskDay) -> String? {
        guard let start = today.addingDays(-6) else { return nil }
        let done = tasks.filter { task in
            guard let day = task.completedOn, task.completedAt != nil else { return false }
            return (start...today).contains(day)
        }.sorted { $0.completedOn! > $1.completedOn! }
        guard !done.isEmpty else { return nil }
        let rows = done.map { "- \($0.completedOn!.iso8601)  \($0.title.replacingOccurrences(of: "\n", with: " "))" }
        return (["# 近七天完成了 \(rows.count) 项"] + rows).joined(separator: "\n")
    }
}

struct TaskFileStore {
    enum StoreError: Error {
        case unsupportedFormat
        case invalidReference
        case invalidAttachment
        case staleSnapshot
    }

    enum WriteBase {
        case empty
        case persisted(TaskSnapshot)
    }

    struct Loaded {
        var snapshot: TaskSnapshot
        var recovered: Bool
        var isNew = false
    }

    private struct Header: Decodable {
        let format: String
        let schemaVersion: Int
    }

    let directory: URL

    static func applicationSupport() -> Self {
        let support = URL.applicationSupportDirectory
        return Self(directory: support.appending(path: "Yohar Life", directoryHint: .isDirectory))
    }

    func load() throws -> Loaded {
        if let data = try readIfPresent(manifest) {
            do {
                return Loaded(snapshot: try decode(data), recovered: false)
            } catch let error as DecodingError {
                guard let recovery = try readIfPresent(backup) else { throw error }
                return Loaded(snapshot: try decode(recovery), recovered: true)
            }
        }
        if let recovery = try readIfPresent(backup) {
            return Loaded(snapshot: try decode(recovery), recovered: true)
        }
        return Loaded(snapshot: TaskSnapshot(), recovered: false, isNew: true)
    }

    @discardableResult
    func save(_ snapshot: TaskSnapshot, adding selections: [AttachmentSelection] = [],
              replacing expected: WriteBase? = nil) throws -> TaskSnapshot {
        try withManifestLock {
            if let expected {
                let current = try load()
                switch expected {
                case .empty:
                    guard current.isNew else { throw StoreError.staleSnapshot }
                case .persisted(let previous):
                    guard !current.isNew, !current.recovered, current.snapshot == previous else {
                        throw StoreError.staleSnapshot
                    }
                }
            }
            return try saveWhileLocked(snapshot, adding: selections)
        }
    }

    func withManifestLock<Result>(_ action: () throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = directory.appending(path: "manifest.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { _ = close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileWriteUnknown) }
        }
        return try action()
    }

    private func saveWhileLocked(_ snapshot: TaskSnapshot, adding selections: [AttachmentSelection]) throws -> TaskSnapshot {
        var next = snapshot
        let references = Set(next.tasks.flatMap { $0.attachmentIds ?? [] })
        var attachments = (next.attachments ?? []).filter { references.contains($0.id) }
        var copied: [URL] = []

        do {
            if !selections.isEmpty {
                try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
            }
            for selection in selections {
                let destination = attachmentFile(selection.id)
                let access = selection.url.startAccessingSecurityScopedResource()
                defer { if access { selection.url.stopAccessingSecurityScopedResource() } }
                guard !FileManager.default.fileExists(atPath: destination.path) else {
                    throw StoreError.invalidAttachment
                }
                copied.append(destination)
                try FileManager.default.copyItem(at: selection.url, to: destination)
                let contents = try inspectFile(at: destination)
                attachments.append(TaskAttachment(
                    id: selection.id,
                    originalFileName: selection.fileName,
                    contentType: selection.contentType,
                    byteCount: contents.size,
                    sha256: contents.sha256
                ))
            }
            next.attachments = attachments
            try saveManifest(next)
            return next
        } catch {
            for file in copied { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    func restorePrevious(matching expected: TaskSnapshot) throws {
        try withManifestLock {
            let current = try load()
            guard current.recovered, current.snapshot == expected else { throw StoreError.staleSnapshot }
            try validateFiles(in: current.snapshot)
            if let damaged = try readIfPresent(manifest) {
                try damaged.write(to: directory.appending(path: "manifest.damaged-\(UUID()).json"), options: .atomic)
            }
            try saveManifest(current.snapshot)
            let check = try load()
            guard !check.recovered, check.snapshot == expected else { throw StoreError.invalidReference }
        }
    }

    // The export contains only portable task data. Never copy an entire application directory.
    func exportFolder(to parent: URL) throws -> URL {
        let current = try load()
        guard !current.isNew && !current.recovered else { throw StoreError.invalidReference }
        var snapshot = current.snapshot
        snapshot.scopedAssistantReceipts = nil
        let name = "Yohar-Life-" + UUID().uuidString
        let final = parent.appending(path: name, directoryHint: .isDirectory)
        let staging = TaskFileStore(directory: parent.appending(path: "." + name, directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: false)
        do {
            try staging.copySnapshot(snapshot, from: self)
            guard try staging.loadPortableSnapshot() == snapshot else { throw StoreError.invalidReference }
            try FileManager.default.moveItem(at: staging.directory, to: final)
            return final
        } catch {
            try? FileManager.default.removeItem(at: staging.directory)
            throw error
        }
    }

    func restoreFolder(from source: TaskFileStore, preview: TaskSnapshot) throws {
        try withManifestLock {
            guard try load().isNew, try source.loadPortableSnapshot() == preview else {
                throw StoreError.staleSnapshot
            }
            try copySnapshot(preview, from: source)
        }
    }

    private func copySnapshot(_ snapshot: TaskSnapshot, from source: TaskFileStore) throws {
        let files = snapshot.attachments ?? []
        var copied = [URL]()
        do {
            if !files.isEmpty {
                try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
            }
            for item in files {
                let destination = attachmentFile(item.id)
                try FileManager.default.copyItem(at: source.attachmentFile(item.id), to: destination)
                copied.append(destination)
            }
            try validateFiles(in: snapshot)
            try saveManifest(snapshot)
        } catch {
            for url in copied { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    // Use the same folder structure for a standalone JSON or an unpacked ZIP.
    func loadPortableSnapshot() throws -> TaskSnapshot {
        let properties = try manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, size <= 32 * 1024 * 1024 else { throw StoreError.invalidReference }
        var snapshot = try decode(Data(contentsOf: manifest))
        if !(snapshot.attachments ?? []).isEmpty {
            let folder = try attachmentsDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard folder.isDirectory == true, folder.isSymbolicLink != true else { throw StoreError.invalidAttachment }
        }
        try validateFiles(in: snapshot)
        snapshot.scopedAssistantReceipts = nil
        return snapshot
    }

    private func validateFiles(in snapshot: TaskSnapshot) throws {
        let attachments = snapshot.attachments ?? []
        let tags = (snapshot.tags ?? []).map(\.id) + TaskTag.builtIn.map(\.id)
        let attachmentIds = Set(attachments.map(\.id))
        let tagIds = Set(tags)
        guard attachmentIds.count == attachments.count, tagIds.count == tags.count,
              Set(snapshot.tasks.map(\.id)).count == snapshot.tasks.count,
              snapshot.tasks.allSatisfy({
                  Set($0.tagIds ?? []).isSubset(of: tagIds)
                      && Set($0.attachmentIds ?? []).isSubset(of: attachmentIds)
              })
        else { throw StoreError.invalidReference }

        for attachment in attachments {
            let contents = try inspectFile(at: attachmentFile(attachment.id))
            guard contents.size == attachment.byteCount, contents.sha256 == attachment.sha256 else {
                throw StoreError.invalidAttachment
            }
        }
    }

    func prepareAttachmentPreview(_ attachment: TaskAttachment) throws -> URL {
        try preparePreview(from: attachmentFile(attachment.id), name: attachment.originalFileName) { preview in
            let contents = try inspectFile(at: preview)
            guard contents.size == attachment.byteCount, contents.sha256 == attachment.sha256 else {
                throw StoreError.invalidAttachment
            }
        }
    }

    func prepareAttachmentPreview(_ selection: AttachmentSelection) throws -> URL {
        let access = selection.url.startAccessingSecurityScopedResource()
        defer { if access { selection.url.stopAccessingSecurityScopedResource() } }
        return try preparePreview(from: selection.url, name: selection.fileName) { preview in
            let values = try preview.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw StoreError.invalidAttachment
            }
        }
    }

    private func preparePreview(from source: URL, name: String, validate: (URL) throws -> Void) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", (name as NSString).lastPathComponent == name else {
            throw StoreError.invalidAttachment
        }
        let previewDirectory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let preview = previewDirectory.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: preview)
            try validate(preview)
            return preview
        } catch {
            try? FileManager.default.removeItem(at: previewDirectory)
            throw error
        }
    }

    private func saveManifest(_ snapshot: TaskSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let contents = try encoder.encode(snapshot)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Only collect files referenced by the retiring backup. Never sweep unrelated files.
        var retired = Set<UUID>()
        if let previous = try readIfPresent(manifest) {
            do {
                let old = try decode(previous)
                if let data = try? Data(contentsOf: backup), let expired = try? decode(data) {
                    retired = Set((expired.attachments ?? []).map(\.id))
                    for keep in [old, snapshot] {
                        retired.subtract((keep.attachments ?? []).map(\.id))
                        retired.subtract(keep.tasks.flatMap { $0.attachmentIds ?? [] })
                    }
                }
                try previous.write(to: backup, options: .atomic)
            } catch is DecodingError {
                // Keep the valid recovery copy when replacing a damaged main file.
                _ = try load()
            }
        }
        try contents.write(to: manifest, options: .atomic)
        for id in retired {
            let url = attachmentFile(id)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private var manifest: URL { directory.appending(path: "manifest.json") }
    private var backup: URL { directory.appending(path: "manifest.previous.json") }
    private var attachmentsDirectory: URL { directory.appending(path: "attachments", directoryHint: .isDirectory) }

    private func attachmentFile(_ id: UUID) -> URL {
        attachmentsDirectory.appending(path: id.uuidString)
    }

    private func inspectFile(at url: URL) throws -> (size: Int64, sha256: String) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw StoreError.invalidAttachment
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            size += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private func readIfPresent(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return nil
        }
    }

    private func decode(_ data: Data) throws -> TaskSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let header = try decoder.decode(Header.self, from: data)
        guard header.format == "yohar-life.tasks", header.schemaVersion == 1 else {
            throw StoreError.unsupportedFormat
        }
        return try decoder.decode(TaskSnapshot.self, from: data)
    }
}
