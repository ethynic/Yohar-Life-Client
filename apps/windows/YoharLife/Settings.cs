using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private sealed record DevicePreferences
    {
        public string Theme { get; init; } = "blue";
        public string Language { get; init; } = "system";
        public string SpeechLanguage { get; init; } = "system";
        public string Focus { get; init; } = "";
        public Dictionary<string, RememberedText> Memory { get; init; } = [];
        public string? Provider { get; init; }
        public string[] EditProviders { get; init; } = [];
        public Dictionary<string, string> Models { get; init; } = [];
    }

    private sealed record RememberedText(string Text, DateTimeOffset UpdatedAt);

    private static string PreferencesPath => Path.Combine(DataFolder, "windows-preferences.json");

    private void LoadPreferences()
    {
        try
        {
            if (File.Exists(PreferencesPath))
                preferences = JsonSerializer.Deserialize<DevicePreferences>(File.ReadAllText(PreferencesPath)) ?? new();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            Report("无法读取本机设置。", InfoBarSeverity.Warning);
        }
    }

    private bool SavePreferences(DevicePreferences next)
    {
        var temporary = PreferencesPath + "." + Guid.NewGuid().ToString("N");
        try
        {
            Directory.CreateDirectory(DataFolder);
            File.WriteAllText(temporary, JsonSerializer.Serialize(next));
            File.Move(temporary, PreferencesPath, true);
            preferences = next;
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Report("设置无法保存，请检查本机存储。", InfoBarSeverity.Error);
            return false;
        }
        finally
        {
            try { File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private StackPanel settingsContent = Stack(12);

    private void RenderSettings()
    {
        mainContent.Children.Add(Heading("设置", 38));
        var sections = new (string Key, string Name, string Glyph)[]
        {
            ("history", "已完成任务", "\uE73E"), ("theme", "外观", "\uE790"), ("language", "语言", "\uE774"),
            ("models", "模型", "\uE950"), ("about", "关于", "\uE946"),
            ("memory", "记忆", "\uE82D"), ("backup", "备份", "\uE8F1")
        };
        var detail = sections.FirstOrDefault(item => item.Key == settingsPage);
        settingsContent = Stack(12);
        settingsContent.Children.Add(Label(detail.Name ?? "设置", 21, true));
        compactSettings = workspace.ActualWidth is > 0 and < 410;
        if (compactSettings)
        {
            var selector = new ComboBox { ItemsSource = sections.Select(item => item.Name).ToArray(),
                SelectedIndex = Math.Max(0, Array.FindIndex(sections, item => item.Key == settingsPage)) };
            Name(selector, "设置分类");
            selector.SelectionChanged += (_, _) =>
            {
                if (selector.SelectedIndex < 0) return;
                SelectSettingsSection(sections[selector.SelectedIndex].Key);
            };
            mainContent.Children.Add(selector);
            mainContent.Children.Add(settingsContent);
        }
        else
        {
            var menu = Stack(3);
            foreach (var section in sections)
            {
                if (section.Key == "memory") menu.Children.Add(Divider());
                var entry = QuietButton(section.Name, () => SelectSettingsSection(section.Key));
                entry.HorizontalAlignment = HorizontalAlignment.Stretch;
                entry.Padding = new Thickness(8, 7, 8, 7);
                var row = Stack(8, horizontal: true);
                row.Children.Add(Glyph(section.Glyph, 14, accent));
                row.Children.Add(Label(section.Name, 13, section.Key == settingsPage));
                entry.Content = row;
                if (section.Key == settingsPage)
                {
                    entry.Background = new SolidColorBrush(WithOpacity(accent.Color, 27));
                    Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(entry, "当前栏目");
                }
                menu.Children.Add(entry);
            }
            var rail = new Border { Child = menu, Width = 138, Padding = new Thickness(0, 0, 10, 0),
                BorderBrush = ResourceBrush("DividerStrokeColorDefaultBrush"), BorderThickness = new Thickness(0, 0, 1, 0) };
            mainContent.Children.Add(Split(rail, settingsContent, endStretches: true));
        }
        switch (settingsPage)
        {
            case "history": History(); break;
            case "theme": Appearance(); break;
            case "language": Languages(); break;
            case "models": Models(); break;
            case "memory": Memory(); break;
            case "backup": Backup(); break;
            case "about": About(); break;
        }
    }

    private void History()
    {
        var groups = snapshot.Tasks.Where(task => task.CompletedAt is not null)
            .GroupBy(task => CompletionDay(task)!.Value)
            .OrderByDescending(group => group.Key).ToArray();
        var recent = groups.Where(group => group.Key >= today.AddDays(-6) && group.Key <= today)
            .SelectMany(group => group.Select(task => $"- {group.Key:yyyy-MM-dd}  {task.Title.Replace('\n', ' ')}")).ToArray();
        if (recent.Length > 0)
        {
            var report = $"# 近七天完成了 {recent.Length} 项\n" + string.Join("\n", recent);
            settingsContent.Children.Add(Button("复制最近七天回顾", () =>
            {
                try
                {
                    var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
                    data.SetText(report);
                    Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(data);
                    Report("已复制完成日期和标题。");
                }
                catch (Exception ex) when (ex is System.Runtime.InteropServices.COMException or UnauthorizedAccessException)
                { Report("剪贴板暂时不可用。", InfoBarSeverity.Warning); }
            }));
        }
        if (groups.Length == 0) settingsContent.Children.Add(Empty("还没有已完成的任务。"));
        foreach (var group in groups)
        {
            var rows = Stack(5);
            rows.Children.Add(Label(group.Key.ToString("yyyy年M月d日", Chinese), 13, true, Secondary));
            foreach (var task in group.OrderByDescending(task => task.CompletedAt))
            {
                var row = Split(Glyph("\uE73E", 11, accent), Label(task.Title, 14), endStretches: true);
                row.MinHeight = 23;
                rows.Children.Add(row);
            }
            settingsContent.Children.Add(rows);
        }
    }

    private void Appearance()
    {
        var themes = new (string Id, string Name)[] { ("purple", "淡紫"), ("green", "松绿"), ("blue", "深蓝") };
        var cards = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal };
        foreach (var theme in themes)
        {
            var colors = PaletteFor(theme.Id, shell.ActualTheme == ElementTheme.Dark);
            var miniature = new Grid { Width = 138, Height = 80, Background = ColorBrush(colors.Paper),
                CornerRadius = new CornerRadius(5) };
            miniature.ColumnDefinitions.Add(new() { Width = new GridLength(33) });
            miniature.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
            miniature.Children.Add(new Border { Background = Gradient(ColorBrush(colors.SideStart).Color, ColorBrush(colors.SideEnd).Color) });
            var sheet = Stack(5);
            sheet.Padding = new Thickness(7, 6, 7, 0);
            sheet.Children.Add(Label("Today", 14, true, ColorBrush(colors.Accent)));
            foreach (var width in new[] { 75, 67, 77 })
                sheet.Children.Add(new Border { Background = ColorBrush(colors.Accent, 42), Width = width, Height = 2,
                    HorizontalAlignment = HorizontalAlignment.Left });
            sheet.Children.Add(new Border { Background = ColorBrush(colors.Wash), CornerRadius = new CornerRadius(3),
                Height = 13, Margin = new Thickness(0, 5, 0, 0) });
            Grid.SetColumn(sheet, 1);
            miniature.Children.Add(sheet);
            var caption = Stack(6);
            caption.Children.Add(miniature);
            caption.Children.Add(Label(theme.Name, 13, true));
            var selected = preferences.Theme == theme.Id;
            var choice = Button(theme.Name, () =>
            {
                if (!SavePreferences(preferences with { Theme = theme.Id })) return;
                ApplyTheme();
                RenderPage();
            });
            Name(choice, theme.Name);
            if (selected) Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(choice, "已选择");
            choice.BorderBrush = selected ? accent : ResourceBrush("CardStrokeColorDefaultBrush");
            choice.BorderThickness = new Thickness(selected ? 2 : 1);
            choice.Content = caption;
            choice.Margin = new Thickness(0, 0, 8, 8);
            cards.Children.Add(choice);
        }
        settingsContent.Children.Add(cards);
        settingsContent.Children.Add(Empty("浅色和深色模式跟随 Windows。"));
    }

    private void Languages()
    {
        settingsContent.Children.Add(Label("界面语言", 16, true));
        foreach (var choice in new[] { (Value: "system", Label: "跟随系统"), (Value: "zh-CN", Label: "简体中文") })
        {
            var radio = new RadioButton { GroupName = "InterfaceLanguage", Content = choice.Label, IsChecked = preferences.Language == choice.Value };
            radio.Click += (_, _) => SavePreferences(preferences with { Language = choice.Value });
            settingsContent.Children.Add(radio);
        }
        settingsContent.Children.Add(Empty("系统语言没有对应的语言包时，界面使用简体中文。"));
        settingsContent.Children.Add(Divider());
        string[] values = ["system", "zh-CN", "en-US"];
        var speech = new ComboBox { Header = "语音识别语言", ItemsSource = new[] { "跟随系统", "普通话", "英语（美国）" },
            SelectedIndex = Math.Max(0, Array.IndexOf(values, preferences.SpeechLanguage)) };
        speech.SelectionChanged += (_, _) =>
        {
            if (speech.SelectedIndex >= 0) SavePreferences(preferences with { SpeechLanguage = values[speech.SelectedIndex] });
        };
        settingsContent.Children.Add(speech);
    }

    private void Memory()
    {
        var focus = new TextBox { Header = "近期关注", Text = preferences.Focus, AcceptsReturn = true, MinHeight = 80,
            TextWrapping = TextWrapping.Wrap, PlaceholderText = "例如：摄影展、客户端发布" };
        settingsContent.Children.Add(focus);
        settingsContent.Children.Add(Empty("用顿号或换行分隔主题，与之相关的待办可进入 Today 推荐。"));
        var local = new Button { Content = "用 Windows 本地模型拟定关注" };
        local.Click += async (_, _) => await ProposeLocalFocus(focus, local);
        settingsContent.Children.Add(local);
        var candidates = RecentFocus.Suggest(snapshot, today).ToArray();
        if (candidates.Length > 0)
        {
            settingsContent.Children.Add(Label("根据近期完成的任务，可补充这些关注主题", 15, true));
            foreach (var candidate in candidates)
            {
                var evidence = string.Join("、", candidate.Evidence.Take(3).Select(task => task.Title));
                var add = Button("添加「" + candidate.Tag.Name + "」", () =>
                {
                    var words = focus.Text.Split(['、', '\n'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
                    if (!words.Contains(candidate.Tag.Name, StringComparer.OrdinalIgnoreCase))
                        focus.Text = string.Join("、", words.Append(candidate.Tag.Name));
                });
                settingsContent.Children.Add(Card(Split(Label(evidence, 13, brush: Secondary), add)));
            }
        }
        settingsContent.Children.Add(Primary("保存近期关注", () =>
        {
            SaveFocus(focus.Text);
        }));
        var fields = new (string Key, string Title)[]
        {
            ("profile", "用户概况"), ("background", "个人背景与经历"), ("values", "世界观与价值观"),
            ("preferences", "喜恶与偏好"), ("expectations", "对智能体的要求")
        };
        var sections = new Expander { Header = "长期记忆", HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var details = Stack(12);
        foreach (var field in fields)
        {
            var saved = preferences.Memory.GetValueOrDefault(field.Key);
            var content = Stack(6);
            var entry = new TextBox { Header = field.Title, Text = saved?.Text ?? "", AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap, MinHeight = 55 };
            content.Children.Add(entry);
            var source = Label(saved is null ? "" : $"本人填写 · {saved.UpdatedAt.ToLocalTime():yyyy-MM-dd HH:mm}", 12, brush: Secondary);
            content.Children.Add(source);
            content.Children.Add(Button("保存" + field.Title, () =>
            {
                var next = new Dictionary<string, RememberedText>(preferences.Memory);
                var value = new RememberedText(entry.Text.Trim(), DateTimeOffset.UtcNow);
                next[field.Key] = value;
                if (SavePreferences(preferences with { Memory = next }))
                {
                    source.Text = $"本人填写 · {value.UpdatedAt.ToLocalTime():yyyy-MM-dd HH:mm}";
                    Report(field.Title + "已保存。");
                }
            }));
            details.Children.Add(content);
        }
        sections.Content = details;
        settingsContent.Children.Add(sections);
    }

    private static string KeyPath(ModelProvider provider) => Path.Combine(DataFolder, "credentials", provider.Id + ".dpapi");

    private static void SaveKey(ModelProvider provider, string key)
    {
        var target = KeyPath(provider);
        var temporary = target + "." + Guid.NewGuid().ToString("N");
        var bytes = Encoding.UTF8.GetBytes(key);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.WriteAllBytes(temporary, ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser));
            File.Move(temporary, target, true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
            try { File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static string? LoadKey(ModelProvider provider)
    {
        byte[] protectedBytes;
        try { protectedBytes = File.ReadAllBytes(KeyPath(provider)); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return null; }
        var bytes = ProtectedData.Unprotect(protectedBytes, null, DataProtectionScope.CurrentUser);
        try { return Encoding.UTF8.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private static bool HasKey(ModelProvider provider) => File.Exists(KeyPath(provider));
    private string SelectedModel(ModelProvider provider) =>
        preferences.Models.TryGetValue(provider.Id, out var name) && provider.Models.Contains(name) ? name : provider.Models[0];

    private void Backup()
    {
        var export = Button("导出本机快照", async () =>
        {
            try
            {
                var exportSnapshot = snapshot;
                var picker = new FileSavePicker { SuggestedFileName = "Yohar-Life" };
                WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
                picker.FileTypeChoices.Add("完整备份", [".zip"]);
                if (exportSnapshot.Attachments is not { Length: > 0 }) picker.FileTypeChoices.Add("任务清单", [".json"]);
                var file = await picker.PickSaveFileAsync();
                if (file is null) return;
                var destination = Path.GetFullPath(file.Path);
                if (destination.StartsWith(Path.TrimEndingDirectorySeparator(Path.GetFullPath(DataFolder)) + Path.DirectorySeparatorChar,
                        StringComparison.OrdinalIgnoreCase))
                    throw new IOException("请选择应用数据目录之外的位置。");
                await Task.Run(() => store.Export(destination, exportSnapshot));
                Report("任务快照已导出。");
            }
            catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
            { Report("导出失败。请选择应用数据目录之外的位置，并确认附件仍可读取。", InfoBarSeverity.Error); }
        });
        export.IsEnabled = mayWrite;
        settingsContent.Children.Add(export);
        settingsContent.Children.Add(Button("检查备份或恢复到新库", async () =>
        {
            try
            {
                var file = await OpenPicker(".json", ".zip").PickSingleFileAsync();
                if (file is null) return;
                var path = file.Path;
                var result = await Task.Run(() => TaskStore.InspectBackup(path));
                var summary = $"{result.Tasks.Length} 项任务，{result.Attachments?.Length ?? 0} 个附件。";
                if (!mayWrite || snapshot.Tasks.Length > 0 || snapshot.Tags?.Length > 0 ||
                    File.Exists(Path.Combine(DataFolder, "manifest.json")) || File.Exists(Path.Combine(DataFolder, "manifest.previous.json")))
                {
                    Report("校验通过。" + summary + "仅可恢复到全新任务库。");
                    return;
                }
                if (working || editor is not null || page != "settings" ||
                    await Dialog("恢复备份？", Label(summary + "将写入新任务库并重新安排未来提醒。", 14), "恢复").ShowAsync()
                        != ContentDialogResult.Primary || working) return;
                working = true;
                try
                {
                    var saved = await Task.Run(() => store.RestoreToNewLibrary(path, result));
                    LoadTasks();
                    if (!mayWrite || snapshot.SnapshotId != saved.SnapshotId) throw new IOException();
                    undo = null;
                    scheduledReminders = SyncSystemReminders();
                    Report("已恢复。" + summary);
                }
                finally { working = false; RenderPage(); }
            }
            catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or JsonException or NotSupportedException or ArgumentException
                or System.Runtime.InteropServices.COMException)
            { Report("检查或恢复未完成，请核对备份、附件和目标库。", InfoBarSeverity.Error); }
        }));
    }

    private void About()
    {
        var icon = new Image { Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri("ms-appx:///Assets/AboutIcon.png")),
            Width = 64, Height = 64 };
        var identity = Stack(4);
        identity.Children.Add(Label("Yohar Life", 24, true));
        identity.Children.Add(Label("版本 " + AppVersion(), 13, brush: Secondary));
        identity.Children.Add(Empty("© 2026 Yohar Life"));
        settingsContent.Children.Add(Split(icon, identity, endStretches: true));
        settingsContent.Children.Add(Divider());
        settingsContent.Children.Add(Label("软件更新", 16, true));
        settingsContent.Children.Add(Empty("通过 Windows 应用安装程序安装后，可按发行渠道的设置自动检查和安装更新。"));
        settingsContent.Children.Add(Button("检查新版本", async () =>
        {
            try
            {
                var package = Windows.ApplicationModel.Package.Current;
                if (package.GetAppInstallerInfo() is null) { Report("当前构建未通过 App Installer 安装。", InfoBarSeverity.Warning); return; }
                var result = await package.CheckUpdateAvailabilityAsync();
                Report(result.Availability switch
                {
                    Windows.ApplicationModel.PackageUpdateAvailability.Available or Windows.ApplicationModel.PackageUpdateAvailability.Required
                        => "有新版，请通过 Windows 应用安装程序更新。",
                    Windows.ApplicationModel.PackageUpdateAvailability.NoUpdates => "已是最新版本。",
                    _ => "暂时无法检查更新。"
                });
            }
            catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException)
            { Report("当前开发版没有可用的 App Installer 更新通道。", InfoBarSeverity.Warning); }
        }));
    }

    private static string AppVersion()
    {
        try
        {
            var version = Windows.ApplicationModel.Package.Current.Id.Version;
            return $"{version.Major}.{version.Minor}.{version.Build}.{version.Revision}";
        }
        catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            return typeof(App).Assembly.GetName().Version?.ToString(3) ?? "开发版";
        }
    }
}
