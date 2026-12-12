import Foundation

// This contract is independent of the view, model provider, and task store.
struct TaskConversationChoice: Identifiable, Equatable {
    let id: String
    let title: String
}

enum TaskConversationTurn<Proposal> {
    case reply(String)
    case question(text: String, choices: [TaskConversationChoice], draft: Proposal? = nil)
    case advice(nextStep: String, checks: [String], draft: Proposal)
    case draft(String?, Proposal)
}

struct TaskConversationDraft: Identifiable {
    enum Intent: Equatable {
        case add
        case reschedule(taskID: UUID, taskVersion: Int, previousDeadline: Date?)
    }

    struct Suggestion: Identifiable {
        let id = UUID()
        let text: String
        var isSelected = true
    }

    let id = UUID()
    let intent: Intent
    var title: String
    var deadline: Date?
    var notes = ""
    var suggestions: [Suggestion] = []
    var plannedDay: Date?
    var reminderAt: Date?
    var tagIDs: Set<String> = []
    fileprivate(set) var version = 0

    var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var selectedSuggestions: [String] { suggestions.filter(\.isSelected).map(\.text) }
}

struct TaskConversationDrafts {
    enum ConfirmationError: Error, Equatable {
        case staleDraft
        case emptyTitle
        case staleTask
    }

    private(set) var proposals: [UUID: TaskConversationDraft] = [:]

    mutating func insert(_ draft: TaskConversationDraft) {
        proposals[draft.id] = draft
    }

    mutating func update(_ id: UUID, _ edit: (inout TaskConversationDraft) -> Void) {
        guard var draft = proposals[id] else { return }
        edit(&draft)
        draft.version += 1
        proposals[id] = draft
    }

    mutating func confirm(
        _ id: UUID,
        version: Int,
        taskVersion: (UUID) -> Int?,
        save: (TaskConversationDraft) throws -> Void
    ) throws {
        guard let draft = proposals[id], draft.version == version else {
            throw ConfirmationError.staleDraft
        }
        guard !draft.cleanTitle.isEmpty else { throw ConfirmationError.emptyTitle }
        if case let .reschedule(taskID, expectedVersion, _) = draft.intent,
           taskVersion(taskID) != expectedVersion {
            throw ConfirmationError.staleTask
        }
        try save(draft)
        proposals.removeValue(forKey: id)
    }
}
