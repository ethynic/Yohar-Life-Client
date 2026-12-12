import Foundation

struct TodayRecommendation: Identifiable {
    enum Reason: Equatable {
        case legalReview(tomorrow: Bool)
        case handoff(tomorrow: Bool)
        case dueTomorrow
        case important
        case urgent
        case previouslyPlanned
        case memory(keyword: String)
    }

    let task: TaskRecord
    let reason: Reason
    var id: UUID { task.id }

    static func items(for tasks: [TaskRecord], today: TaskDay, memory: [MemoryEntry] = []) -> [Self] {
        let tomorrow = today.addingDays(1)
        let realTasks = tasks.filter { !isUntouchedLegacySample($0) }
        let openToday = realTasks.count { $0.isInToday(today) }
        let limit = openToday < 4 ? 3 : openToday < 7 ? 2 : 1

        let ranked: [(item: Self, score: Int)] = realTasks.compactMap { task in
            guard task.completedAt == nil, !task.isInToday(today) else { return nil }
            let dueTomorrow = tomorrow.map { task.dueOn == $0 } ?? false
            let carriedOver = task.plannedOn.map { $0 < today } ?? false
            let ids = task.tagIds ?? []
            let important = ids.contains(TaskTag.importantId)
            let urgent = ids.contains(TaskTag.urgentId)

            let remembered = memory.lazy.compactMap { $0.keyword(for: task) }.first
            let base = (dueTomorrow ? 4 : 0) + (important ? 3 : 0) + (urgent ? 2 : 0) + (carriedOver ? 1 : 0)
            guard base > 0 || remembered != nil else { return nil }

            let text = task.title + "\n" + task.notesForContext
            let uncertain = ["取消", "不需要", "无需", "不用", "不必", "不发", "不交", "不给", "不请"]
                .contains { text.contains($0) }
            let clauses = text.split { $0.isNewline || "，。；;,.！!".contains($0) }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let legalAction = task.title.firstMatch(of: #/^(?:(?:发|提交|交|把|将)[^，。；]*给法务|交法务审核|请法务审核)(?!的)/#)
                != nil
            let legal = !uncertain && (legalAction || clauses.contains { clause in
                ["需要交给法务", "需要发给法务", "需提交给法务", "请法务审核"]
                    .contains(where: clause.hasPrefix)
            })
            let handoff = !uncertain && clauses.contains { clause in
                ["请对方审核", "请对方签字", "需要对方确认", "需要对方回复"]
                    .contains(where: clause.hasPrefix)
            }

            let reason: Reason
            if let remembered {
                reason = .memory(keyword: remembered)
            } else if legal {
                reason = .legalReview(tomorrow: dueTomorrow)
            } else if handoff {
                reason = .handoff(tomorrow: dueTomorrow)
            } else if dueTomorrow {
                reason = .dueTomorrow
            } else if important {
                reason = .important
            } else if urgent {
                reason = .urgent
            } else {
                reason = .previouslyPlanned
            }

            let score = base + (legal || handoff ? 2 : 0) + (remembered == nil ? 0 : 3)
            return (Self(task: task, reason: reason), score)
        }
        return ranked.sorted { $0.score > $1.score }.prefix(limit).map(\.item)
    }
    // Early iOS demo records were written without an explicit sample flag.
    private static func isUntouchedLegacySample(_ record: TaskRecord) -> Bool {
        guard record.createdAt == record.updatedAt, record.revision == nil,
              record.completedAt == nil, record.completedOn == nil,
              record.notes.isEmpty, record.reminderAt == nil,
              record.attachmentIds == [], record.executionSuggestions == nil,
              record.assistantSuggestedNotes == nil else { return false }

        let day: TaskDay?
        let dayOffset: Int
        let tags: [String]
        switch record.title {
        case "核对项目预算":
            guard record.plannedOn == nil else { return false }
            (day, dayOffset, tags) = (record.dueOn, 0, [TaskTag.importantId, "demo:work"])
        case "回复设计评审意见":
            guard record.plannedOn == nil else { return false }
            (day, dayOffset, tags) = (record.dueOn, 0, [TaskTag.urgentId, "demo:work"])
        case "买咖啡豆":
            guard record.dueOn == nil else { return false }
            (day, dayOffset, tags) = (record.plannedOn, 0, ["demo:life"])
        case "合同发给法务审核":
            guard record.plannedOn == nil else { return false }
            (day, dayOffset, tags) = (record.dueOn, 1, ["demo:work"])
        default:
            return false
        }
        let earliest = TaskDay(record.createdAt.addingTimeInterval(-12 * 3600), timeZone: .gmt).addingDays(dayOffset)
        let latest = TaskDay(record.createdAt.addingTimeInterval(14 * 3600), timeZone: .gmt).addingDays(dayOffset)
        guard let day, let earliest, let latest else { return false }
        return record.tagIds == tags.sorted() && (earliest...latest).contains(day)
    }

}
