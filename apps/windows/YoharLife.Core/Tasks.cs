using System.Text.Json.Serialization;

namespace YoharLife.Core;

public sealed record TaskItem
{
    [JsonExtensionData]
    public Dictionary<string, System.Text.Json.JsonElement>? Extensions { get; init; }

    [JsonRequired]
    public Guid Id { get; init; } = Guid.NewGuid();
    public required string Title { get; init; }
    public string Notes { get; init; } = "";
    public DateOnly? DueOn { get; init; }
    public DateOnly? PlannedOn { get; init; }
    public DateTimeOffset? ReminderAt { get; init; }
    public DateTimeOffset? CompletedAt { get; init; }
    public DateOnly? CompletedOn { get; init; }
    public string[]? TagIds { get; init; } = [];
    public Guid[]? AttachmentIds { get; init; } = [];
    [JsonRequired]
    public DateTimeOffset CreatedAt { get; init; } = DateTimeOffset.UtcNow;
    [JsonRequired]
    public DateTimeOffset UpdatedAt { get; init; } = DateTimeOffset.UtcNow;

    public bool IsToday(DateOnly today) => CompletedAt is null && (DueOn == today || PlannedOn == today);
    public bool HasTag(string id) => (TagIds ?? []).Contains(id, StringComparer.OrdinalIgnoreCase);
    public string FactualNotes() => Notes.Split(["建议准备：", "Suggested checks:", "先前草稿（待核对）"], 2,
        StringSplitOptions.None)[0];
    [JsonIgnore]
    public int Priority => (HasTag(TaskTag.Important) ? 2 : 0) + (HasTag(TaskTag.Urgent) ? 1 : 0);
}

public sealed record TaskTag(string Id, string Name, string Color)
{
    public const string Important = "builtin:important";
    public const string Urgent = "builtin:urgent";
    public static IReadOnlyList<TaskTag> BuiltIn { get; } =
        [new(Important, "重要", "orange"), new(Urgent, "紧急", "red")];
    public static IReadOnlyList<string> Colors { get; } =
        ["orange", "red", "blue", "green", "purple", "pink"];
}

public sealed record Attachment(Guid Id, string OriginalFileName, string ContentType, long ByteCount, string Sha256);
public sealed record AttachmentSource(Guid Id, string Path, string Name, string ContentType, long? ByteCount = null);

public sealed record Snapshot
{
    [JsonExtensionData]
    public Dictionary<string, System.Text.Json.JsonElement>? Extensions { get; init; }

    public string Format { get; init; } = "yohar-life.tasks";
    public int SchemaVersion { get; init; } = 1;
    public Guid DatasetId { get; init; } = Guid.NewGuid();
    public Guid SnapshotId { get; init; } = Guid.NewGuid();
    public TaskItem[] Tasks { get; init; } = [];
    public TaskTag[]? Tags { get; init; } = [];
    public Attachment[]? Attachments { get; init; } = [];
}

public sealed record Recommendation(TaskItem Task, string Reason);

public sealed record FocusCandidate(TaskTag Tag, TaskItem[] Evidence);
public sealed record FocusProposal(string Topic, int[] Sources);

public static class RecentFocus
{
    public static IEnumerable<FocusCandidate> Suggest(Snapshot snapshot, DateOnly today)
    {
        var earliest = today.AddDays(-30);
        var recent = snapshot.Tasks.Where(task => task.CompletedAt is not null &&
            task.CompletedOn >= earliest && task.CompletedOn <= today).ToArray();
        return (snapshot.Tags ?? [])
            .Select(tag => new FocusCandidate(tag, recent.Where(task => task.HasTag(tag.Id)).ToArray()))
            .Where(candidate => candidate.Evidence.Length >= 2)
            .OrderByDescending(candidate => candidate.Evidence.Length)
            .Take(3);
    }

    public static TaskItem[]? VerifyProposal(FocusProposal proposal, IReadOnlyList<TaskItem> items)
    {
        var topic = proposal.Topic?.Trim();
        if (topic is not { Length: >= 2 and <= 24 } || topic.Any(char.IsControl) ||
            topic.IndexOfAny(['、', ',', '，', ';', '；']) >= 0 ||
            proposal.Sources is not { Length: >= 2 and <= 5 } ||
            proposal.Sources.Distinct().Count() != proposal.Sources.Length ||
            proposal.Sources.Any(index => index < 1 || index > items.Count))
            return null;
        var evidence = proposal.Sources.Select(index => items[index - 1]).ToArray();
        return evidence.All(task => (task.Title + "\n" + task.FactualNotes()).Contains(topic, StringComparison.OrdinalIgnoreCase))
            ? evidence : null;
    }
}

public static class Recommendations
{
    public static IEnumerable<Recommendation> For(IEnumerable<TaskItem> tasks, DateOnly today, string focus)
    {
        var items = tasks.ToArray();
        var load = items.Count(task => task.IsToday(today));
        var words = focus.Split([' ', '，', '、', '；', ',', ';', '\n'], StringSplitOptions.TrimEntries |
            StringSplitOptions.RemoveEmptyEntries).Where(word => word.Length >= 2).ToArray();
        return items.Where(task => task.CompletedAt is null && !task.IsToday(today))
            .Select(task => Rank(task, today, words))
            .Where(item => item.Score > 0)
            .OrderByDescending(item => item.Score)
            .Take(load < 4 ? 3 : load < 7 ? 2 : 1)
            .Select(item => item.Recommendation);
    }

    private static (int Score, Recommendation Recommendation) Rank(TaskItem task, DateOnly today, string[] words)
    {
        var tomorrow = task.DueOn == today.AddDays(1);
        var carried = task.PlannedOn < today;
        var important = task.HasTag(TaskTag.Important);
        var urgent = task.HasTag(TaskTag.Urgent);
        var text = task.Title + "\n" + task.FactualNotes();
        var keyword = words.FirstOrDefault(word => text.Contains(word, StringComparison.OrdinalIgnoreCase));
        string[] negative = ["取消", "不需要", "无需", "不用", "不必", "不发", "不交", "不给", "不请"];
        string[] handoff = ["需要交给法务", "需要发给法务", "需提交给法务", "请法务审核", "请对方审核", "请对方签字", "需要对方确认", "需要对方回复"];
        var requiresHandoff = !negative.Any(text.Contains) && text.Split(['\n', '，', '。', '；', ',', ';'])
            .Any(clause => handoff.Any(cue => clause.TrimStart().StartsWith(cue, StringComparison.Ordinal)));
        var score = (tomorrow ? 4 : 0) + (important ? 3 : 0) + (urgent ? 2 : 0) + (carried ? 1 : 0)
            + (keyword is null ? 0 : 3);
        var reason = keyword is not null ? $"与你近期关注的「{keyword}」有关"
            : requiresHandoff ? "需要留出审核或交接时间"
            : tomorrow ? "明天到期" : important ? "已标为重要" : urgent ? "已标为紧急" : "之前安排过，仍未完成";
        return (score + (score > 0 && requiresHandoff ? 2 : 0), new(task, reason));
    }
}
