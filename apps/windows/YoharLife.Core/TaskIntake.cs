using System.Globalization;
using System.Text.RegularExpressions;

namespace YoharLife.Core;

public sealed record IntakeTurn(string Kind, string? Text, string[]? Choices, string? Title,
    string? DueOn, string? Notes, string[]? Suggestions);
public sealed record IntakeMessage(string Role, string Content);
public sealed record IntakeEdit(string Field, string Operation, string? Value);

public static class TaskIntake
{
    private const string DayPrefix = @"(?:\d{4}-\d{2}-\d{2}|(?:\d{4}年)?\d{1,2}月\d{1,2}[日号]?|大后天|后天|明天|明早|今天|今晚|(?:下|本)?(?:周|星期)[一二三四五六日天])";
    private const string PlanCue = @"^(?:" + DayPrefix + @"\s*(?:先做|先处理|开始做|开始处理|开始准备|动手)|(?:安排到|安排在|计划在)\s*" + DayPrefix + @")";
    private const string LabelCue = @"(?:加上|加个|打上|添加|补上)\s*(?:标签\s*[：:]?\s*)?([^，,。.!！；;\r\n]+?)标签(?=$|[，,。.!！；;\r\n])|(?:标签(?:为|是)?|标为|标记为|标成)\s*[：:]?\s*([^。.!！；;\r\n]+)";
    private const string NotesCue = @"^备注(?:写上|加上|写成|写为|写|是|为|[:：])\s*(.+)$";

    public static TaskItem Draft(string input, DateOnly today, IntakeTurn? turn = null, IEnumerable<string>? evidence = null)
    {
        var statements = (evidence ?? [input]).ToArray();
        var clauses = statements.SelectMany(Clauses).ToArray();
        var plans = clauses.Where(IsPlan).Select(source => Day(source, today)).OfType<DateOnly>().Distinct().ToArray();
        var deadlines = clauses.Where(source => !IsPlan(source)).Select(source => Deadline(source, today))
            .OfType<DateOnly>().Distinct().ToArray();
        // A model cannot resolve conflicting dates on the user's behalf.
        var unclear = deadlines.Length > 1 || plans.Length > 1 ||
            clauses.Any(source => !Regex.IsMatch(source, NotesCue) && Regex.Matches(source, DayPrefix).Count > 1);
        DateOnly? date = !unclear && deadlines.Length == 1 ? deadlines[0] : null;
        var reminderIndex = Array.FindLastIndex(clauses, source => source.Contains("提醒"));
        var reminderContext = reminderIndex < 0 ? "" : clauses[reminderIndex];
        if (reminderIndex >= 0 && Reminder(reminderContext, today) is null && reminderIndex + 1 < clauses.Length &&
            Regex.IsMatch(clauses[reminderIndex + 1], @"^(?:上午|下午|晚上|凌晨)?[零一二三四五六七八九十两\d]{1,3}(?:[:：]\d{2}|点(?:半|\d{1,2}分?)?)$"))
            reminderContext += "，" + clauses[reminderIndex + 1];
        var reminder = unclear ? null : Reminder(reminderContext, Day(reminderContext, today) ?? date ?? today);
        var title = unclear ? string.Join("，", statements) : string.IsNullOrWhiteSpace(turn?.Title) ? LocalTitle(input) : turn.Title.Trim();
        var explicitNotes = clauses.Select(source => Regex.Match(source, NotesCue)).Where(match => match.Success)
            .Select(match => match.Groups[1].Value.Trim());
        var verifiedNotes = (turn?.Notes ?? "").Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Where(note => note != title && statements.Any(source => source.Contains(note, StringComparison.Ordinal)))
            .Concat(explicitNotes)
            .Distinct(StringComparer.Ordinal);
        var planToday = !unclear && plans.Length == 0 && title.Length > 0 && date is null &&
            (reminder is null || DateOnly.FromDateTime(reminder.Value.LocalDateTime) == today);
        return new TaskItem
        {
            Title = title, DueOn = date, PlannedOn = !unclear && plans.Length == 1 ? plans[0] : planToday ? today : null, ReminderAt = reminder,
            Notes = string.Join("\n", verifiedNotes)
        };
    }

    public static string[] ExplicitTags(IEnumerable<string> statements, IEnumerable<TaskTag> knownTags)
    {
        var labels = statements.SelectMany(statement => Regex.Matches(statement, LabelCue)
                .Select(match => match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value))
            .SelectMany(source => source.Split(['、', '，', ',', '和'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        return knownTags.Where(tag => labels.Contains(tag.Name)).Select(tag => tag.Id).ToArray();
    }

    public static TaskItem DirectCapture(TaskItem item, TaskItem original, IEnumerable<string> replies, IEnumerable<TaskTag> tags)
    {
        var additions = replies.Where(reply => !string.IsNullOrWhiteSpace(reply)).ToArray();
        var notes = new[] { item.FactualNotes().Trim() }.Concat(additions).Where(note => note.Length > 0).ToList();
        var reference = new List<string>();
        const string heading = "先前草稿（待核对）";
        var existingReference = item.Notes.Split(heading, 2, StringSplitOptions.None);
        if (existingReference.Length == 2 && !string.IsNullOrWhiteSpace(existingReference[1]))
            reference.Add(existingReference[1].Trim());
        if (additions.Length > 0)
        {
            if (item.DueOn is { } due && item.DueOn == original.DueOn)
            {
                reference.Add($"截止日期：{due:yyyy-MM-dd}");
                item = item with { DueOn = null };
            }
            if (item.ReminderAt is { } reminder && item.ReminderAt == original.ReminderAt)
            {
                reference.Add($"提醒时间：{reminder.ToLocalTime():yyyy-MM-dd HH:mm}");
                item = item with { ReminderAt = null };
            }
            var earlier = tags.Where(tag => item.HasTag(tag.Id) && original.HasTag(tag.Id)).ToArray();
            if (earlier.Length > 0)
            {
                reference.Add("标签：" + string.Join("、", earlier.Select(tag => tag.Name)));
                item = item with { TagIds = (item.TagIds ?? []).Where(id =>
                    earlier.All(tag => !id.Equals(tag.Id, StringComparison.OrdinalIgnoreCase))).ToArray() };
            }
        }
        if (reference.Count > 0) notes.Add(heading + "\n" + string.Join("\n", reference));
        return item with { Notes = string.Join("\n\n", notes) };
    }

    private static string[] Clauses(string source) =>
        source.Split(['，', ',', '。', '；', ';', '\n'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);

    private static bool IsPlan(string clause) => Regex.IsMatch(clause, PlanCue) &&
        !Regex.IsMatch(clause, "提醒|截止|到期|最晚|最迟");

    private static DateOnly? Deadline(string clause, DateOnly today)
    {
        if (Regex.IsMatch(clause, NotesCue) || Regex.IsMatch(clause, @"^(?:加上|加个|打上|添加|标签|标为)")) return null;
        if (clause.Contains("提醒") && !Regex.IsMatch(clause, "截止|到期|最晚|最迟")) return null;
        return Day(clause, today);
    }

    private static string LocalTitle(string input)
    {
        var title = Clauses(input).FirstOrDefault(clause =>
            !Regex.IsMatch(clause, PlanCue + @"$") && !Regex.IsMatch(clause, NotesCue) &&
            !Regex.IsMatch(clause, @"^(?:截止(?:日(?:期)?)?|到期|加上|加个|打上|标签|标为)(?:[:：\s]|$)|^(?:加上|加个|打上).+标签$")) ?? input.Trim();
        title = Regex.Replace(title, "^" + DayPrefix + @"\s*(?:上午|下午|晚上|凌晨|中午)?\s*", "");
        title = Regex.Replace(title, @"^(?:(?:上午|下午|晚上|凌晨|中午)\s*)?(?:(?:[一二三四五六七八九十两\d]{1,3})(?:[:：]\d{2}|[点时](?:半|\d{1,2}分?)?)\s*)?提醒我\s*", "");
        title = title.Trim(' ', '，', ',', '。', '：', ':');
        return title.Length == 0 ? input.Trim() : title;
    }

    public static TaskItem ApplyEdits(TaskItem item, string instruction, DateOnly today, IReadOnlyList<IntakeEdit> changes)
    {
        if (changes.Count is < 1 or > 4 || changes.Any(change => change is null) ||
            changes.Select(change => change.Field).Distinct().Count() != changes.Count)
            throw new InvalidDataException("模型返回重复或不完整的修改。");
        foreach (var change in changes)
        {
            var value = change.Value?.Trim();
            var clear = change.Operation == "clear" && string.IsNullOrEmpty(value);
            var set = change.Operation == "set" && !string.IsNullOrWhiteSpace(value);
            item = (change.Field, clear, set) switch
            {
                ("title", false, true) => item with { Title = value! },
                ("notes", false, true) => item with { Notes = value! },
                ("notes", true, false) => item with { Notes = "" },
                ("deadline", true, false) => item with { DueOn = null },
                ("deadline", false, true) when Day(instruction, today) is { } day &&
                    day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) == value => item with { DueOn = day },
                ("reminder", true, false) => item with { ReminderAt = null },
                ("reminder", false, true) when Reminder(instruction, Day(instruction, today) ?? item.DueOn ?? today) is { } at
                    => item with { ReminderAt = at },
                _ => throw new InvalidDataException("模型返回的修改无法核对。")
            };
        }
        return item;
    }

    public static TaskItem Edit(TaskItem task, string input, DateOnly today)
    {
        var field = Regex.Match(input, @"^(?:把)?(标题|备注)(?:改成|改为|设为|[:：])\s*(.*)$");
        if (field.Success)
            return field.Groups[1].Value == "标题" ? task with { Title = field.Groups[2].Value.Trim() }
                : task with { Notes = field.Groups[2].Value.Trim() };
        if (input.Contains("清除提醒") || input.Contains("取消提醒")) return task with { ReminderAt = null };
        if (input.Contains("清除截止") || input.Contains("取消截止")) return task with { DueOn = null };
        var day = Day(input, today);
        if (input.Contains("提醒"))
            return Reminder(input, day ?? task.DueOn ?? today) is { } at ? task with { ReminderAt = at } : task;
        return day == null ? task : task with { DueOn = day };
    }

    public static DateOnly? Day(string input, DateOnly today)
    {
        var iso = Regex.Match(input, @"(?<!\d)\d{4}-\d{2}-\d{2}(?!\d)");
        if (iso.Success)
            return DateOnly.TryParseExact(iso.Value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
                ? day : null;
        var monthDay = Regex.Match(input, @"(?:(\d{4})年)?(\d{1,2})月(\d{1,2})[日号]?");
        if (monthDay.Success)
        {
            var year = monthDay.Groups[1].Success ? int.Parse(monthDay.Groups[1].Value) : today.Year;
            var value = $"{year:D4}-{int.Parse(monthDay.Groups[2].Value):D2}-{int.Parse(monthDay.Groups[3].Value):D2}";
            return DateOnly.TryParseExact(value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
                ? day : null;
        }
        if (input.Contains("大后天")) return today.AddDays(3);
        if (input.Contains("后天")) return today.AddDays(2);
        if (input.Contains("明天") || input.Contains("明早")) return today.AddDays(1);
        if (input.Contains("今天") || input.Contains("今晚")) return today;
        var weekday = Regex.Match(input, @"(下|本)?(?:周|星期)([一二三四五六日天])");
        if (!weekday.Success) return null;
        var target = "日一二三四五六天".IndexOf(weekday.Groups[2].Value[0]) % 7;
        var current = ((int)today.DayOfWeek + 6) % 7;
        var offset = (target + 6) % 7 - current;
        if (weekday.Groups[1].Value == "下" || (offset < 0 && weekday.Groups[1].Value != "本")) offset += 7;
        return today.AddDays(offset);
    }

    private static DateTimeOffset? Reminder(string input, DateOnly date)
    {
        if (!input.Contains("提醒") || new[] { "不要提醒", "不提醒", "不用提醒", "取消提醒", "无需提醒" }.Any(input.Contains))
            return null;
        var matches = Regex.Matches(input, @"(?<!\d)([0-9]{1,2}|[一二三四五六七八九十两]{1,3})(?:[:：]([0-9]{2})|[点時时](?:([0-9]{1,2})分?|([半]))?)");
        if (matches.Count != 1) return null;
        var match = matches[0];
        var hour = Hour(match.Groups[1].Value);
        var minute = match.Groups[4].Success ? 30 :
            int.TryParse(match.Groups[2].Value + match.Groups[3].Value, out var parsed) ? parsed : 0;
        if (hour is < 0 or > 23 || minute > 59) return null;
        if (hour < 12 && new[] { "下午", "晚上", "晚间", "傍晚", "今晚" }.Any(input.Contains)) hour += 12;
        var local = date.ToDateTime(new TimeOnly(hour, minute));
        return TimeZoneInfo.Local.IsInvalidTime(local) ? null : new(local, TimeZoneInfo.Local.GetUtcOffset(local));
    }

    private static int Hour(string value)
    {
        if (int.TryParse(value, out var hour)) return hour;
        const string digits = "零一二三四五六七八九";
        if (value == "两") return 2;
        if (value.Length == 1) return value == "十" ? 10 : digits.IndexOf(value[0]);
        var ten = value.IndexOf('十');
        if (ten is < 0 or > 1) return -1;
        var tens = ten == 0 ? 1 : digits.IndexOf(value[0]);
        var ones = value.Length == ten + 1 ? 0 : digits.IndexOf(value[ten + 1]);
        return tens < 0 || ones < 0 ? -1 : tens * 10 + ones;
    }
}
