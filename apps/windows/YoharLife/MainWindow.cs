using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow : Window
{
    private const int WideWorkspaceWidth = 960;
    private const int SidebarWidth = 172;
    private const int TaskPanelWidth = 350;
    private static readonly CultureInfo Chinese = CultureInfo.GetCultureInfo("zh-CN");
    private static readonly string DataFolder = Environment.GetEnvironmentVariable("YOHAR_LIFE_DATA_DIR")
        ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Yohar Life");
    private readonly TaskStore store = new(DataFolder);
    private readonly TextBox composer = new() { PlaceholderText = "告诉我你要做什么" };
    private readonly Grid shell = new();
    private readonly Grid workspace = new();
    private readonly StackPanel mainContent = Stack(11);
    private readonly StackPanel panelContent = Stack(13);
    private readonly StackPanel composerActions = Stack(8, horizontal: true);
    private readonly Border composerBar = new();
    private readonly InfoBar status = new() { IsClosable = true };
    private readonly Grid sidebar = new();
    private readonly Border workspaceWash = new() { IsHitTestVisible = false, Height = 225, VerticalAlignment = VerticalAlignment.Top };
    private readonly Dictionary<Guid, Button> taskButtons = new();
    private readonly Button undoButton;
    private readonly Button resumeButton;
    private readonly StackPanel bottomBar = Stack(6);
    private readonly StackPanel panelHeader = Stack(6);
    private readonly StackPanel panelFooter = Stack(6);
    private readonly ScrollViewer panelScroll;
    private readonly ScrollViewer mainScroll;
    private readonly Border panelBorder;
    private readonly DispatcherTimer tick = new() { Interval = TimeSpan.FromSeconds(5) };
    private Snapshot snapshot = new();
    private Snapshot? undo;
    private Guid? expectedSnapshotId;
    private bool mayWrite;
    private bool working;
    private bool allowClose;
    private string page = "today";
    private string settingsPage = "history";
    private bool showCompleted;
    private bool showRecommendations = true;
    private DateOnly today = LocalToday();
    private EditorDraft? editor;
    private bool showConversation;
    private DevicePreferences preferences = new();
    private SolidColorBrush accent = new(Colors.RoyalBlue);

    private IEnumerable<TaskTag> Tags => TaskTag.BuiltIn.Concat(snapshot.Tags ?? []);

    public MainWindow()
    {
        Title = "Yohar Life";
        SetInitialWindowSize();
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "YoharLife.ico"));
        AppWindow.Closing += OnWindowClosing;
        Activated += (_, _) => UpdateDay();
        Closed += (_, _) =>
        {
            tick.Stop();
            modelRequest?.Cancel();
            LeaveModelSettings();
            StopNotifications();
        };

        mainContent.Padding = new Thickness(24, 23, 24, 16);
        panelContent.Padding = new Thickness(21, 0, 21, 15);
        panelHeader.Padding = new Thickness(20, 20, 20, 17);
        panelFooter.Padding = new Thickness(20, 8, 20, 20);
        workspace.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        workspace.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        workspace.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
        workspace.RowDefinitions.Add(new() { Height = GridLength.Auto });
        workspace.Children.Add(workspaceWash);
        mainScroll = new ScrollViewer { Content = mainContent };
        workspace.Children.Add(mainScroll);
        panelScroll = new ScrollViewer { Content = panelContent };
        var panelLayout = new Grid();
        panelLayout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        panelLayout.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
        panelLayout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        panelLayout.Children.Add(panelHeader);
        Grid.SetRow(panelScroll, 1);
        panelLayout.Children.Add(panelScroll);
        Grid.SetRow(panelFooter, 2);
        panelLayout.Children.Add(panelFooter);
        panelBorder = new Border
        {
            Child = panelLayout,
            BorderThickness = new Thickness(1, 0, 0, 0)
        };
        Grid.SetColumn(panelBorder, 1);
        Grid.SetRowSpan(panelBorder, 2);
        workspace.Children.Add(panelBorder);
        bottomBar.Margin = new Thickness(24, 2, 24, 24);
        composerBar.Padding = new Thickness(7);
        composerBar.CornerRadius = new CornerRadius(12);
        composerBar.BorderThickness = new Thickness(1);
        composer.BorderThickness = new Thickness(0);
        composer.Background = ColorBrush(0, 0);
        composer.VerticalAlignment = VerticalAlignment.Center;
        Name(composer, "告诉我你要做什么");
        composerBar.Child = Split(composer, composerActions);
        undoButton = QuietButton("撤销上次操作", Undo);
        resumeButton = QuietButton("继续梳理", ResumeConversation);
        bottomBar.Children.Add(undoButton);
        bottomBar.Children.Add(resumeButton);
        bottomBar.Children.Add(composerBar);
        Grid.SetRow(bottomBar, 1);
        workspace.Children.Add(bottomBar);
        BindReturn(composer, () => StartIntake(false));
        composer.TextChanged += (_, _) => RenderComposer();

        workspace.SizeChanged += (_, _) =>
        {
            var settingsAreNarrow = workspace.ActualWidth < 410;
            if (page == "settings" && settingsAreNarrow != compactSettings) RenderPage();
            else Arrange();
        };
        shell.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
        shell.RowDefinitions.Add(new() { Height = GridLength.Auto });
        shell.ColumnDefinitions.Add(new() { Width = new GridLength(SidebarWidth) });
        shell.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        shell.Children.Add(sidebar);
        Grid.SetColumn(workspace, 1);
        shell.Children.Add(workspace);
        Grid.SetRow(status, 1);
        Grid.SetColumnSpan(status, 2);
        shell.Children.Add(status);
        Shortcut(VirtualKey.N, VirtualKeyModifiers.Control, () => { if (page != "settings") NewLocalTask(); });
        Shortcut(VirtualKey.Z, VirtualKeyModifiers.Control, () => { if (editor is null && !working) Undo(); });
        Shortcut(VirtualKey.Enter, VirtualKeyModifiers.Control, () => { if (editor is { IsNew: false }) SaveEditor(); });
        Shortcut(VirtualKey.Escape, VirtualKeyModifiers.None, () =>
        {
            if (working) return;
            if (editor is not null) CloseEditor();
            else if (showConversation) CloseConversationPanel();
        });
        Content = shell;
        shell.ActualThemeChanged += (_, _) =>
        {
            ApplyTheme();
            RenderPage();
            if (editor is not null) RenderEditor();
            else if (showConversation) RenderConversation();
        };
        LoadPreferences();
        LoadTasks();
        ApplyTheme();
        RenderPage();
        StartNotifications();
        tick.Tick += (_, _) => { UpdateDay(); NotifyDue(); };
        tick.Start();
    }

    private void SetInitialWindowSize()
    {
        // AppWindow takes physical pixels, while the window's design size is in DIPs.
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var dpi = GetDpiForWindow(hwnd);
        var scale = dpi == 0 ? 1d : dpi / 96d;
        var workArea = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        AppWindow.Resize(new SizeInt32(
            Math.Min((int)Math.Round(1080 * scale), workArea.Width),
            Math.Min((int)Math.Round(740 * scale), workArea.Height)));
    }

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern uint GetDpiForWindow(nint hwnd);

    private void LoadTasks()
    {
        try
        {
            var loaded = store.Load();
            snapshot = loaded.Snapshot;
            expectedSnapshotId = snapshot.SnapshotId;
            mayWrite = true;
            if (loaded.Recovered) Report("已从上一份有效快照恢复。", InfoBarSeverity.Warning);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            mayWrite = false;
            Report("无法读取本机任务。原文件已保留。", InfoBarSeverity.Error, Button("重新读取", () =>
            {
                LoadTasks();
                if (mayWrite) RenderPage();
            }));
        }
    }

    private async Task<bool> Commit(Snapshot desired, string message, IEnumerable<AttachmentSource>? additions = null, bool recordUndo = true)
    {
        if (!mayWrite || working) return false;
        var previous = snapshot;
        var expected = expectedSnapshotId;
        working = true;
        RenderComposer();
        try
        {
            snapshot = await Task.Run(() => store.Save(desired, expected, additions));
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            Report("保存失败。原有任务和当前草稿已保留。请检查文件，若另一窗口已更新请重新打开应用。",
                InfoBarSeverity.Error);
            return false;
        }
        finally
        {
            working = false;
            RenderComposer();
        }
        expectedSnapshotId = snapshot.SnapshotId;
        undo = recordUndo ? previous : null;
        scheduledReminders = SyncSystemReminders();
        RenderPage();
        Report(message);
        return true;
    }

    private async void Undo()
    {
        if (undo is { } previous) await Commit(previous, "已撤销。", recordUndo: false);
    }

    private async Task Navigate(string target)
    {
        if (target == page || working || !await CanLeaveEditor()) return;
        if (target != page)
        {
            if (page == "settings") LeaveModelSettings();
            editor = null;
            showConversation = false;
            page = target;
            if (target == "settings") settingsPage = "history";
        }
        RenderPage();
        if (page == "today") RestoreFocus();
    }

    private void RenderPage()
    {
        mainContent.Children.Clear();
        taskButtons.Clear();
        BuildNavigation();
        if (page == "settings") RenderSettings();
        else RenderTasks();
        RenderComposer();
        Arrange();
    }

    private void RenderTasks()
    {
        var selected = Tags.FirstOrDefault(tag => "tag:" + tag.Id == page);
        var isToday = page == "today";
        var open = snapshot.Tasks.Where(task => task.CompletedAt is null &&
            (isToday ? task.IsToday(today) : selected is null || task.HasTag(selected.Id)))
            .OrderByDescending(task => task.Priority).ToArray();
        var title = Heading(selected?.Name ?? (isToday ? "Today" : "全部任务"), isToday ? 46 : 34);
        var meta = isToday ? Label(today.ToString("M月d日 ddd", Chinese), 13, brush: Secondary)
            : Label($"{open.Length} 项", 13, brush: Secondary);
        meta.VerticalAlignment = VerticalAlignment.Bottom;
        meta.Margin = new Thickness(0, 0, 0, 5);
        var heading = Split(title, meta);
        heading.Margin = new Thickness(0, 0, 0, 7);
        mainContent.Children.Add(heading);
        mainContent.Children.Add(Divider());
        var list = Stack(0);
        if (!isToday)
        {
            var filter = new TextBox { PlaceholderText = "搜索标题或备注" };
            Name(filter, "搜索标题或备注");
            mainContent.Children.Add(filter);
            void RefreshList()
            {
                var query = filter.Text.Trim();
                list.Children.Clear();
                taskButtons.Clear();
                var results = open.Where(t => t.Title.Contains(query, StringComparison.CurrentCultureIgnoreCase) ||
                    t.Notes.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToArray();
                meta.Text = $"{results.Length} 项";
                foreach (var task in results) list.Children.Add(TaskRow(task));
                if (results.Length == 0) list.Children.Add(Empty(query.Length > 0 ? "没有匹配的任务" : "没有未完成的任务"));
            }
            filter.TextChanged += (_, _) => RefreshList();
            RefreshList();
        }
        else foreach (var task in open) list.Children.Add(TaskRow(task));
        if (isToday && open.Length == 0)
        {
            list.Margin = new Thickness(0, 10, 0, 17);
            list.Children.Add(Empty(isToday ? "今天暂无待办" : "没有未完成的任务"));
        }
        mainContent.Children.Add(list);
        if (!isToday) return;
        var recommended = Recommendations.For(snapshot.Tasks, today, preferences.Focus).ToArray();
        var suggestions = Stack(7);
        foreach (var item in recommended)
        {
            var content = Stack(3);
            content.Children.Add(Label(item.Task.Title, 15, true));
            content.Children.Add(Label(item.Reason, 13, brush: Secondary));
            var add = CircleButton("\uE710", "加入 Today：" + item.Task.Title, async () =>
            {
                if (!MayChangeList()) return;
                if (await UpdateTask(item.Task with { PlannedOn = today }, "已加入 Today。")) RestoreFocus(item.Task.Id);
            });
            var openSuggestion = QuietButton(item.Task.Title, async () => await OpenTask(item.Task));
            openSuggestion.Content = content;
            openSuggestion.HorizontalAlignment = HorizontalAlignment.Stretch;
            suggestions.Children.Add(Split(openSuggestion, add));
        }
        if (recommended.Length == 0) suggestions.Children.Add(Empty("暂无适合加入今天的任务"));
        var updateFocus = AccentButton("更新近况", UpdateFocus);
        var memoryNotice = IsLocalMemoryReady() ? new TextBlock()
            : Label("本机模型暂不可用，暂时无法自动更新记忆。", 11, brush: Secondary);
        var focusRow = Split(memoryNotice, updateFocus);
        focusRow.Margin = new Thickness(0, 10, 0, 3);
        memoryNotice.VerticalAlignment = VerticalAlignment.Center;
        suggestions.Children.Add(focusRow);
        mainContent.Children.Add(Disclosure("Today 推荐", suggestions, showRecommendations, value => showRecommendations = value));
        var done = snapshot.Tasks.Where(task => CompletionDay(task) == today)
            .OrderByDescending(task => task.CompletedAt).ToArray();
        var completed = Stack(0);
        foreach (var task in done) completed.Children.Add(TaskRow(task, completed: true));
        mainContent.Children.Add(Disclosure($"今日已完成 · {done.Length}", completed, showCompleted, value => showCompleted = value));
    }

    private UIElement TaskRow(TaskItem task, bool completed = false)
    {
        var check = CircleButton(completed ? "\uE73E" : "\uEA3A", (completed ? "重新打开 " : "完成 ") + task.Title, async () =>
        {
            if (!MayChangeList()) return;
            if (await UpdateTask(task with
            {
                CompletedAt = completed ? null : DateTimeOffset.UtcNow,
                CompletedOn = completed ? null : today
            }, completed ? "任务已重新打开。" : "任务已完成。")) RestoreFocus(task.Id);
        });
        check.IsEnabled = mayWrite;
        var title = QuietButton(task.Title, async () => await OpenTask(task));
        title.Padding = new Thickness(0, 2, 4, 2);
        taskButtons[task.Id] = title;
        if (completed && title.Content is TextBlock titleLabel) titleLabel.TextDecorations = Windows.UI.Text.TextDecorations.Strikethrough;
        var details = Stack(2);
        details.Children.Add(title);
        var meta = new List<string>();
        if (task.DueOn is { } due) meta.Add("截止 " + due.ToString("M月d日", Chinese));
        if (task.ReminderAt is { } time) meta.Add("提醒 " + time.ToLocalTime().ToString("M月d日 HH:mm", Chinese));
        if (meta.Count > 0) details.Children.Add(Label(string.Join(" · ", meta), 12, brush: Secondary));
        var labels = Tags.Where(tag => task.HasTag(tag.Id)).Select(tag => (UIElement)TagPill(tag)).ToArray();
        FrameworkElement row = details;
        if (labels.Length > 0)
        {
            var chips = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal };
            foreach (var label in labels) { ((FrameworkElement)label).Margin = new Thickness(0, 0, 8, 0); chips.Children.Add(label); }
            chips.MaxWidth = 160;
            chips.HorizontalAlignment = HorizontalAlignment.Right;
            row = Split(details, chips);
        }
        return new Border { Child = Split(check, row, endStretches: true), Padding = new Thickness(2, 5, 2, 6),
            BorderThickness = new Thickness(0, 0, 0, 1), BorderBrush = ResourceBrush("DividerStrokeColorDefaultBrush"),
            Background = editor?.Item.Id == task.Id ? new SolidColorBrush(WithOpacity(accent.Color, 22)) : null };
    }

    private Task<bool> UpdateTask(TaskItem item, string message)
    {
        var changed = item with { UpdatedAt = DateTimeOffset.UtcNow };
        return Commit(snapshot with { Tasks = snapshot.Tasks.Select(task => task.Id == changed.Id ? changed : task).ToArray() }, message);
    }

    private bool MayChangeList()
    {
        if (working) return false;
        if (editor is null) return true;
        Report("请先保存或取消右侧草稿。", InfoBarSeverity.Warning);
        return false;
    }

    private void Arrange()
    {
        var hasPanel = editor is not null || (showConversation && thread.Count > 0);
        var narrow = shell.ActualWidth is > 0 and < WideWorkspaceWidth;
        shell.ColumnDefinitions[0].Width = new GridLength(shell.ActualWidth is > 0 and < 650 ? 132 : SidebarWidth);
        panelBorder.Visibility = hasPanel ? Visibility.Visible : Visibility.Collapsed;
        mainScroll.Visibility = hasPanel && narrow ? Visibility.Collapsed : Visibility.Visible;
        var showTodayFooter = page == "today" && !(hasPanel && narrow);
        composerBar.Visibility = showTodayFooter && thread.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        resumeButton.Visibility = showTodayFooter && thread.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        resumeButton.IsEnabled = !working && editor is null;
        undoButton.Visibility = undo is not null && editor is null && page != "settings" && !(hasPanel && narrow) ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetColumn(panelBorder, narrow ? 0 : 1);
        panelBorder.Width = narrow ? double.NaN : TaskPanelWidth;
    }

    private void UpdateDay()
    {
        var now = LocalToday();
        if (now == today) return;
        today = now;
        RenderPage();
    }

    private async void OnWindowClosing(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowClosingEventArgs args)
    {
        if (allowClose || (editor is null && !working)) return;
        args.Cancel = true;
        if (working || !await CanLeaveEditor()) return;
        allowClose = true;
        Close();
    }

    private void Report(string message, InfoBarSeverity severity = InfoBarSeverity.Success, Button? action = null)
    {
        status.Message = message;
        status.Severity = severity;
        status.ActionButton = action;
        status.IsOpen = true;
    }

    private void Shortcut(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
    {
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
        accelerator.Invoked += (_, args) => { action(); args.Handled = true; };
        shell.KeyboardAccelerators.Add(accelerator);
    }

    private static void BindReturn(TextBox field, Action submit)
    {
        var composing = false;
        field.TextCompositionStarted += (_, _) => composing = true;
        field.TextCompositionEnded += (_, _) => composing = false;
        field.KeyDown += (_, args) =>
        {
            if (args.Key != VirtualKey.Enter || composing) return;
            args.Handled = true;
            submit();
        };
    }

    private Border Card(UIElement child) => new() { Child = child, Padding = new Thickness(14),
        CornerRadius = new CornerRadius(8), Background = ResourceBrush("CardBackgroundFillColorDefaultBrush"),
        BorderBrush = ResourceBrush("CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1) };

    private TextBlock Empty(string text) => Label(text, 14, brush: Secondary);
    private Brush? Secondary => ResourceBrush("TextFillColorSecondaryBrush");
    private static Brush? ResourceBrush(string key) => Application.Current.Resources.TryGetValue(key, out var value) ? value as Brush : null;
    private static void Name(UIElement element, string name) => AutomationProperties.SetName(element, name);
    private static DateOnly LocalToday() => DateOnly.FromDateTime(DateTime.Now);
    private static DateOnly? CompletionDay(TaskItem task) => task.CompletedAt is { } completed
        ? task.CompletedOn ?? DateOnly.FromDateTime(completed.ToLocalTime().DateTime) : null;
    private static StackPanel Stack(double spacing, bool horizontal = false) => new()
        { Spacing = spacing, Orientation = horizontal ? Orientation.Horizontal : Orientation.Vertical };
    private static TextBlock Label(string text, double size, bool bold = false, Brush? brush = null)
    {
        var label = new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap };
        if (bold) label.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        if (brush is not null) label.Foreground = brush;
        return label;
    }

    private static Button Button(string text, Action action)
    {
        var button = new Button { Content = Label(text, 14) };
        button.Click += (_, _) => action();
        return button;
    }

    private Button Primary(string text, Action action)
    {
        var button = Button(text, action);
        button.Background = accent;
        button.Foreground = new SolidColorBrush(Colors.White);
        return button;
    }

    private static Grid Split(UIElement start, FrameworkElement end, bool endStretches = false)
    {
        var line = new Grid { ColumnSpacing = 10 };
        var star = new GridLength(1, GridUnitType.Star);
        line.ColumnDefinitions.Add(new() { Width = endStretches ? GridLength.Auto : star });
        line.ColumnDefinitions.Add(new() { Width = endStretches ? star : GridLength.Auto });
        line.Children.Add(start);
        Grid.SetColumn(end, 1);
        line.Children.Add(end);
        return line;
    }

    private static SolidColorBrush TagBrush(string color) => new(color switch
    {
        "orange" => Colors.DarkOrange, "red" => Colors.IndianRed, "green" => Colors.SeaGreen,
        "purple" => Colors.MediumPurple, "pink" => Colors.DeepPink, _ => Colors.DodgerBlue
    });
}
