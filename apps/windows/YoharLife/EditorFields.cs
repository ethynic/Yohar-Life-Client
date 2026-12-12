using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private FrameworkElement ScheduleFields(EditorDraft draft)
    {
        var fields = Stack(13);
        var due = DatePicker(null, draft.Item.DueOn);
        due.HorizontalAlignment = HorizontalAlignment.Left;
        Name(due, "截止日期");
        var dueLabel = Label("截止日期", 13);
        dueLabel.VerticalAlignment = VerticalAlignment.Center;
        var clear = AccentButton("", () => due.Date = null, "\uE894", surface: true);
        Name(clear, "清除截止日期");
        ToolTipService.SetToolTip(clear, "清除截止日期");
        var dateRow = Stack(8, horizontal: true);
        dateRow.Children.Add(dueLabel);
        dateRow.Children.Add(due);
        dateRow.Children.Add(clear);
        fields.Children.Add(dateRow);
        var addDate = AccentButton("添加截止日期", () =>
        {
            due.Date = new DateTimeOffset(today.ToDateTime(new TimeOnly(12, 0), DateTimeKind.Local));
            due.Focus(FocusState.Programmatic);
        }, "\uE787", surface: true);
        fields.Children.Add(addDate);

        var plannedDate = DatePicker(null, draft.Item.PlannedOn);
        plannedDate.HorizontalAlignment = HorizontalAlignment.Left;
        Name(plannedDate, "安排日期");
        var planRow = Stack(8, horizontal: true);
        var planLabel = Label("安排日期", 13);
        planLabel.VerticalAlignment = VerticalAlignment.Center;
        planRow.Children.Add(planLabel);
        planRow.Children.Add(plannedDate);
        var clearPlan = AccentButton("", () => plannedDate.Date = null, "\uE894", surface: true);
        Name(clearPlan, "清除安排日期");
        ToolTipService.SetToolTip(clearPlan, "清除安排日期");
        planRow.Children.Add(clearPlan);
        fields.Children.Add(planRow);
        var plan = new Button();
        plan.Click += (_, _) =>
        {
            plannedDate.Date = draft.Item.PlannedOn == today ? null
                : new DateTimeOffset(today.ToDateTime(new TimeOnly(12, 0), DateTimeKind.Local));
        };
        plannedDate.DateChanged += (_, _) =>
        {
            draft.Item = draft.Item with { PlannedOn = ToDay(plannedDate.Date) };
            RefreshSchedule();
        };
        fields.Children.Add(plan);
        fields.Children.Add(ReminderButton(draft));
        void RefreshSchedule()
        {
            clearPlan.IsEnabled = draft.Item.PlannedOn is not null;
            var hasDate = draft.Item.DueOn is not null;
            dateRow.Visibility = hasDate ? Visibility.Visible : Visibility.Collapsed;
            addDate.Visibility = hasDate ? Visibility.Collapsed : Visibility.Visible;
            plan.Visibility = draft.Item.DueOn == today ? Visibility.Collapsed : Visibility.Visible;
            var scheduled = draft.Item.PlannedOn == today;
            var text = scheduled ? "从 Today 移出" : "安排到 Today";
            var plannedInk = ColorBrush(shell.ActualTheme == ElementTheme.Dark ? 0xFFAE6Au : 0xB95300u);
            PaintAccentButton(plan, text, "\uE706", scheduled ? plannedInk : accent, surface: true);
            Name(plan, text);
        }
        due.DateChanged += (_, _) =>
        {
            draft.Item = draft.Item with { DueOn = ToDay(due.Date) };
            RefreshSchedule();
        };
        RefreshSchedule();
        return fields;
    }

    private Button ReminderButton(EditorDraft draft)
    {
        var button = new Button();
        void RefreshReminder()
        {
            var time = draft.Item.ReminderAt?.ToLocalTime();
            var caption = time is { } value ? value.ToString("M月d日 HH:mm", Chinese) : "添加提醒";
            PaintAccentButton(button, caption, "\uE916", accent, surface: true);
            Name(button, time is null ? "添加提醒" : $"编辑提醒：{caption}");
        }
        button.Click += (_, _) =>
        {
            var initial = draft.Item.ReminderAt?.ToLocalTime() ?? DateTimeOffset.Now.AddHours(1);
            var date = DatePicker("提醒日期", DateOnly.FromDateTime(initial.DateTime));
            var time = new TimePicker { Header = "时间", ClockIdentifier = "24HourClock", MinuteIncrement = 1,
                SelectedTime = new TimeSpan(initial.Hour, initial.Minute, 0) };
            var error = Label("", 12, brush: Secondary);
            error.Visibility = Visibility.Collapsed;
            var fields = Stack(10);
            fields.MinWidth = 250;
            fields.Children.Add(date);
            fields.Children.Add(time);
            fields.Children.Add(error);
            var flyout = new Flyout { Content = fields };
            var actions = Stack(8, horizontal: true);
            actions.HorizontalAlignment = HorizontalAlignment.Right;
            if (draft.Item.ReminderAt is not null)
                actions.Children.Add(AccentButton("清除提醒", () =>
                {
                    draft.Item = draft.Item with { ReminderAt = null };
                    RefreshReminder();
                    flyout.Hide();
                }));
            actions.Children.Add(Primary("确认提醒", () =>
            {
                if (ToDay(date.Date) is not { } day || time.SelectedTime is not { } hourAndMinute)
                {
                    error.Text = "请选择提醒日期和时间。";
                    error.Visibility = Visibility.Visible;
                    return;
                }
                var local = day.ToDateTime(TimeOnly.FromTimeSpan(hourAndMinute));
                if (TimeZoneInfo.Local.IsInvalidTime(local))
                {
                    error.Text = "当前时区没有这个时间，请重新选择。";
                    error.Visibility = Visibility.Visible;
                    return;
                }
                draft.Item = draft.Item with { ReminderAt = new DateTimeOffset(local, TimeZoneInfo.Local.GetUtcOffset(local)) };
                RefreshReminder();
                flyout.Hide();
            }));
            fields.Children.Add(actions);
            flyout.ShowAt(button);
        };
        RefreshReminder();
        return button;
    }

    private FrameworkElement TagFields(EditorDraft draft)
    {
        var fields = Stack(6);
        fields.Children.Add(Label("标签", 12));
        var tags = Stack(5);
        fields.Children.Add(tags);
        void PaintTags()
        {
            tags.Children.Clear();
            foreach (var selected in new[] { true, false })
            {
                var matches = Tags.Concat(draft.NewTags).Where(tag => draft.Item.HasTag(tag.Id) == selected).ToArray();
                if (matches.Length == 0) continue;
                var chips = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal };
                foreach (var tag in matches)
                {
                    var color = TagBrush(tag.Color).Color;
                    var button = QuietButton((selected ? "移除标签 " : "添加标签 ") + tag.Name, () =>
                    {
                        var ids = draft.Item.TagIds ?? [];
                        draft.Item = draft.Item with { TagIds = selected
                            ? ids.Where(id => !id.Equals(tag.Id, StringComparison.OrdinalIgnoreCase)).ToArray()
                            : [.. ids, tag.Id] };
                        PaintTags();
                    });
                    var chip = Stack(5, horizontal: true);
                    chip.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3),
                        Background = new SolidColorBrush(color), VerticalAlignment = VerticalAlignment.Center });
                    chip.Children.Add(Label(tag.Name, 11));
                    if (selected) chip.Children.Add(Glyph("\uE711", 8, Secondary));
                    button.Content = chip;
                    button.Background = new SolidColorBrush(WithOpacity(color, selected ? (byte)58 : (byte)28));
                    button.CornerRadius = new CornerRadius(12);
                    button.Padding = new Thickness(7, 4, 7, 4);
                    button.Margin = new Thickness(0, 0, 6, 2);
                    chips.Children.Add(button);
                }
                tags.Children.Add(chips);
            }
        }
        PaintTags();

        var entry = Stack(6);
        entry.Visibility = Visibility.Collapsed;
        var name = new TextBox { PlaceholderText = "新标签名称", MaxLength = 16 };
        Name(name, "新标签名称");
        var colorChoice = new ComboBox { ItemsSource = new[] { "橙色", "红色", "蓝色", "绿色", "紫色", "粉色" },
            SelectedIndex = 2 };
        Name(colorChoice, "颜色");
        var notice = Label("", 12, brush: Secondary);
        notice.Visibility = Visibility.Collapsed;
        var addTag = AccentButton("新建标签", () =>
        {
            entry.Visibility = Visibility.Visible;
            name.Focus(FocusState.Programmatic);
        }, "\uE710");
        void CreateTag()
        {
            var value = name.Text.Trim();
            if (value.Length == 0) return;
            if (Tags.Concat(draft.NewTags).Any(tag => tag.Name.Equals(value, StringComparison.OrdinalIgnoreCase)))
            {
                notice.Text = "此标签名称已使用。";
                notice.Visibility = Visibility.Visible;
                name.Focus(FocusState.Programmatic);
                return;
            }
            var tag = new TaskTag(Guid.NewGuid().ToString().ToUpperInvariant(), value, TaskTag.Colors[colorChoice.SelectedIndex]);
            draft.NewTags.Add(tag);
            draft.Item = draft.Item with { TagIds = [.. draft.Item.TagIds ?? [], tag.Id] };
            name.Text = "";
            entry.Visibility = Visibility.Collapsed;
            PaintTags();
            addTag.Focus(FocusState.Programmatic);
        }
        var create = AccentButton("创建标签", CreateTag, surface: true);
        create.IsEnabled = false;
        name.TextChanged += (_, _) =>
        {
            create.IsEnabled = !string.IsNullOrWhiteSpace(name.Text);
            notice.Visibility = Visibility.Collapsed;
        };
        BindReturn(name, CreateTag);
        var controls = Stack(8, horizontal: true);
        controls.Children.Add(colorChoice);
        controls.Children.Add(create);
        controls.Children.Add(AccentButton("取消", () =>
        {
            entry.Visibility = Visibility.Collapsed;
            name.Text = "";
            addTag.Focus(FocusState.Programmatic);
        }));
        entry.Children.Add(name);
        entry.Children.Add(controls);
        entry.Children.Add(notice);
        fields.Children.Add(addTag);
        fields.Children.Add(entry);
        return fields;
    }
}
