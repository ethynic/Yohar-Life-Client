import Darwin
import Foundation

struct WorkspaceTaskOrder: Codable, Equatable {
    let datasetID: UUID
    let revision: UUID
    let taskIDs: [UUID]

    init(datasetID: UUID, taskIDs: [UUID]) {
        self.datasetID = datasetID
        self.taskIDs = taskIDs
        revision = UUID()
    }

    private static func file(in store: TaskFileStore) -> URL {
        store.directory.appending(path: "ios-task-order.json")
    }

    static func load(for datasetID: UUID, in store: TaskFileStore) throws -> Self? {
        let data: Data
        do {
            data = try Data(contentsOf: file(in: store))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard let order = try? JSONDecoder().decode(Self.self, from: data),
              order.datasetID == datasetID, Set(order.taskIDs).count == order.taskIDs.count else { return nil }
        return order
    }

    func save(in store: TaskFileStore, snapshot: TaskSnapshot, replacing expected: Self?) throws {
        // Share the manifest lock so the task library cannot change while committing its local order.
        let lock = store.directory.appending(path: "manifest.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { _ = close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileWriteUnknown) }
        }
        let loaded = try store.load()
        var storedSnapshot = snapshot
        storedSnapshot.tasks = snapshot.tasks.map(\.withStoredDatePrecision)
        guard !loaded.recovered, !loaded.isNew, loaded.snapshot == storedSnapshot, loaded.snapshot.datasetId == datasetID,
              try Self.load(for: datasetID, in: store) == expected else { throw TaskFileStore.StoreError.staleSnapshot }
        try JSONEncoder().encode(self).write(to: Self.file(in: store), options: .atomic)
    }
}

extension WorkspaceTask {
    init(record: TaskRecord, timeZone: TimeZone) {
        self.init(id: record.id, title: record.title, deadline: record.dueOn?.date(in: timeZone),
                  plannedDay: record.plannedOn?.date(in: timeZone), completedAt: record.completedAt,
                  notes: record.notes, suggestions: record.executionSuggestions ?? [],
                  tagIDs: Set(record.tagIds ?? []), reminderAt: record.reminderAt,
                  attachmentIDs: record.attachmentIds ?? [], version: record.revision ?? 0)
    }

    func record(previous: TaskRecord?, timeZone: TimeZone, now: Date) -> TaskRecord {
        var record = previous ?? TaskRecord(id: id, title: title, createdAt: now, updatedAt: now)
        record.title = title
        record.notes = notes
        if previous?.notes != notes {
            record.assistantSuggestedNotes = record.assistantSuggestedNotes?.filter { notes.contains($0) }
        }
        record.dueOn = deadline.map { TaskDay($0, timeZone: timeZone) }
        record.plannedOn = plannedDay.map { TaskDay($0, timeZone: timeZone) }
        record.reminderAt = reminderAt
        record.completedAt = completedAt
        if previous?.completedAt != completedAt {
            record.completedOn = completedAt.map { TaskDay($0, timeZone: timeZone) }
        }
        record.tagIds = tagIDs.sorted()
        record.attachmentIds = attachmentIDs
        record.executionSuggestions = suggestions.isEmpty ? nil : suggestions
        if version != 0 || previous?.revision != nil { record.revision = version }
        if let previous, record != previous { record.updatedAt = now }
        return record
    }
}

extension TaskRecord {
    var withStoredDatePrecision: Self {
        func storedDate(_ date: Date) -> Date {
            Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        }
        var record = self
        record.createdAt = storedDate(createdAt)
        record.updatedAt = storedDate(updatedAt)
        record.completedAt = completedAt.map(storedDate)
        record.reminderAt = reminderAt.map(storedDate)
        return record
    }
}

struct WorkspaceAttachmentRow: Identifiable {
    let id: UUID
    let name: String
    let byteCount: Int64
}

struct WorkspaceAttachmentDraft {
    let selection: AttachmentSelection
    private let directory: URL

    var row: WorkspaceAttachmentRow {
        WorkspaceAttachmentRow(id: selection.id, name: selection.fileName, byteCount: selection.byteCount)
    }

    init(source: URL) throws {
        let granted = source.startAccessingSecurityScopedResource()
        defer { if granted { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw TaskFileStore.StoreError.invalidAttachment
        }
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let copy = directory.appending(path: source.lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: source, to: copy)
            selection = try AttachmentSelection(url: copy)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    init(preview: URL) throws {
        directory = preview.deletingLastPathComponent()
        do {
            selection = try AttachmentSelection(url: preview)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func removeStagedCopy() {
        try? FileManager.default.removeItem(at: directory)
    }
}
