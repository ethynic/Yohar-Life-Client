using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private sealed record Palette(uint SideStart, uint SideEnd, uint SidebarInk, uint Selection, uint Paper, uint Wash, uint Accent);
    private Palette palette = PaletteFor("blue", dark: false);
    private bool compactSettings;

    private static Palette PaletteFor(string theme, bool dark) => (theme, dark) switch
    {
        ("purple", false) => new(0xF0EDF9, 0xE9E4F5, 0x382C57, 0xDED5F4, 0xFBFAFF, 0xEAE0FA, 0x544090),
        ("purple", true) => new(0x2D283E, 0x363049, 0xEEE7F8, 0x493D63, 0x24222D, 0x3C3056, 0xDAC8FF),
        ("green", false) => new(0x1C3029, 0x263E34, 0xF2F3EA, 0x395A4B, 0xFBFAF5, 0xE3EDDF, 0x275740),
        ("green", true) => new(0x17241F, 0x20332B, 0xE8EEE5, 0x32483C, 0x202420, 0x2E4034, 0xB8DDBC),
        (_, true) => new(0x17273E, 0x253B59, 0xE6EFFF, 0x39577C, 0x192331, 0x273F5E, 0xB7D7FF),
        _ => new(0x19365A, 0x24486F, 0xF4F8FF, 0x3A5C86, 0xF9FBFF, 0xD6E6FD, 0x204B82)
    };

    private static SolidColorBrush ColorBrush(uint rgb, byte opacity = 255) =>
        new(Color.FromArgb(opacity, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));

    private static Color WithOpacity(Color color, byte opacity) => Color.FromArgb(opacity, color.R, color.G, color.B);

    private static LinearGradientBrush Gradient(Color start, Color end, bool diagonal = false) => new()
    {
        StartPoint = new Point(0, 0), EndPoint = new Point(diagonal ? 1 : 0, 1),
        GradientStops = { new GradientStop { Color = start, Offset = 0 }, new GradientStop { Color = end, Offset = 1 } }
    };

    private void ApplyTheme()
    {
        var highContrast = new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast;
        palette = PaletteFor(preferences.Theme, shell.ActualTheme == ElementTheme.Dark);
        accent = highContrast ? ResourceBrush("AccentFillColorDefaultBrush") as SolidColorBrush ?? ColorBrush(palette.Accent)
            : ColorBrush(palette.Accent);
        shell.Background = highContrast ? ResourceBrush("ApplicationPageBackgroundThemeBrush") : ColorBrush(palette.Paper);
        var paper = ColorBrush(palette.Paper).Color;
        workspaceWash.Background = highContrast ? null : Gradient(ColorBrush(palette.Wash).Color,
            WithOpacity(paper, 0));
        sidebar.Background = highContrast ? shell.Background
            : Gradient(ColorBrush(palette.SideStart).Color, ColorBrush(palette.SideEnd).Color, diagonal: true);
        composerBar.BorderBrush = new SolidColorBrush(WithOpacity(accent.Color, 85));
        composerBar.Background = highContrast ? shell.Background : ResourceBrush("CardBackgroundFillColorDefaultBrush") ?? ColorBrush(palette.Paper);
        panelBorder.BorderBrush = ResourceBrush("DividerStrokeColorDefaultBrush");
        panelBorder.Background = highContrast ? shell.Background : ColorBrush(palette.Paper);
        PaintAccentButton(resumeButton, "继续梳理", "\uE8F2", accent, surface: true);
        if (!highContrast && Microsoft.UI.Windowing.AppWindowTitleBar.IsCustomizationSupported())
        {
            var titleBar = AppWindow.TitleBar;
            var caption = ColorBrush(shell.ActualTheme == ElementTheme.Dark ? 0xECF0F5u : 0x21354Eu).Color;
            titleBar.BackgroundColor = paper;
            titleBar.ForegroundColor = caption;
            titleBar.ButtonBackgroundColor = paper;
            titleBar.ButtonForegroundColor = caption;
            titleBar.InactiveBackgroundColor = paper;
            titleBar.ButtonInactiveBackgroundColor = paper;
        }
    }

    private void BuildNavigation()
    {
        if (sidebar.RowDefinitions.Count == 0)
        {
            sidebar.Padding = new Thickness(17, 24, 17, 24);
            sidebar.RowSpacing = 10;
            sidebar.RowDefinitions.Add(new() { Height = GridLength.Auto });
            sidebar.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
            sidebar.RowDefinitions.Add(new() { Height = GridLength.Auto });
        }
        sidebar.Children.Clear();
        var navigationItems = Stack(6);
        var highContrast = new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast;
        var ink = highContrast ? ResourceBrush("TextFillColorPrimaryBrush") : ColorBrush(palette.SidebarInk);
        var brand = Heading("Yohar Life", 23);
        brand.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        brand.Foreground = ink;
        brand.TextWrapping = TextWrapping.NoWrap;
        brand.TextTrimming = TextTrimming.CharacterEllipsis;
        brand.Margin = new Thickness(0, 0, 0, 20);
        sidebar.Children.Add(brand);
        Button Entry(string label, string key, string glyph, TaskTag? tag = null)
        {
            var button = QuietButton(label, async () => await Navigate(key));
            button.HorizontalAlignment = HorizontalAlignment.Stretch;
            button.Padding = new Thickness(10, 8, 8, 8);
            button.MinHeight = 34;
            button.CornerRadius = new CornerRadius(8);
            var row = Stack(9, horizontal: true);
            row.Children.Add(tag is null ? Glyph(glyph, 14, ink) : new Border
            {
                Background = TagBrush(tag.Color), Width = 8, Height = 8, CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 0, 2, 0)
            });
            row.Children.Add(Label(label, 13, page == key, ink));
            button.Content = row;
            button.Background = page == key && !highContrast ? ColorBrush(palette.Selection) : ColorBrush(0, 0);
            if (!highContrast)
            {
                button.Resources["ButtonBackgroundPointerOver"] = ColorBrush(palette.Selection);
                button.Resources["ButtonBackgroundPressed"] = ColorBrush(palette.Selection);
            }
            if (page == key) AutomationProperties.SetItemStatus(button, "当前页面");
            return button;
        }

        navigationItems.Children.Add(Entry("Today", "today", "\uE706"));
        navigationItems.Children.Add(Entry("全部任务", "all", "\uE7C4"));
        var navRule = new SolidColorBrush(WithOpacity((ink as SolidColorBrush)?.Color ?? Colors.White, 86));
        navigationItems.Children.Add(new Border { Height = 1, Background = navRule, Margin = new Thickness(0, 4, 0, 2) });
        var label = Label("标签", 11, true, ink);
        label.Opacity = .76;
        label.Margin = new Thickness(10, 1, 0, 4);
        navigationItems.Children.Add(label);
        foreach (var tag in Tags) navigationItems.Children.Add(Entry(tag.Name, "tag:" + tag.Id, "", tag));
        var scroll = new ScrollViewer { Content = navigationItems };
        Grid.SetRow(scroll, 1);
        sidebar.Children.Add(scroll);
        var footer = Stack(10);
        footer.Children.Add(new Border { Height = 1, Background = navRule });
        footer.Children.Add(Entry("设置", "settings", "\uE713"));
        Grid.SetRow(footer, 2);
        sidebar.Children.Add(footer);
    }

    private static TextBlock Heading(string text, double size)
    {
        var result = Label(text, size);
        result.FontFamily = new FontFamily("Georgia");
        AutomationProperties.SetHeadingLevel(result, AutomationHeadingLevel.Level1);
        return result;
    }

    private static FontIcon Glyph(string glyph, double size = 14, Brush? brush = null)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = size, FontFamily = new FontFamily("Segoe Fluent Icons") };
        if (brush is not null) icon.Foreground = brush;
        return icon;
    }

    private static Button QuietButton(string title, Action action)
    {
        var button = Button(title, action);
        button.BorderThickness = new Thickness(0);
        button.Background = ColorBrush(0, 0);
        button.HorizontalContentAlignment = HorizontalAlignment.Left;
        button.Padding = new Thickness(6, 3, 6, 3);
        Name(button, title);
        return button;
    }

    private Button CircleButton(string glyph, string label, Action action, bool prominent = false)
    {
        var brush = prominent ? ColorBrush(shell.ActualTheme == ElementTheme.Dark ? 0x17273Eu : 0xFFFFFFu) : accent;
        var button = QuietButton(label, action);
        button.Width = 31;
        button.Height = 31;
        button.HorizontalContentAlignment = HorizontalAlignment.Center;
        button.CornerRadius = new CornerRadius(16);
        button.Padding = new Thickness(0);
        button.Background = prominent ? accent : new SolidColorBrush(WithOpacity(accent.Color, 21));
        button.Content = Glyph(glyph, 14, brush);
        ToolTipService.SetToolTip(button, label);
        return button;
    }

    private static Border Divider() => new() { Height = 1, Background = ResourceBrush("DividerStrokeColorDefaultBrush") };

    private Button AccentButton(string text, Action action, string? glyph = null, bool surface = false)
    {
        var button = QuietButton(text, action);
        PaintAccentButton(button, text, glyph, accent, surface);
        return button;
    }

    private static void PaintAccentButton(Button button, string text, string? glyph, SolidColorBrush ink, bool surface)
    {
        var row = Stack(8, horizontal: true);
        if (glyph is not null) row.Children.Add(Glyph(glyph, 14, ink));
        if (text.Length > 0) row.Children.Add(Label(text, 13, brush: ink));
        button.Content = row;
        button.BorderThickness = new Thickness(0);
        button.Padding = surface ? new Thickness(12, 4, 12, 4) : new Thickness(0, 3, 0, 3);
        button.MinHeight = surface ? 25 : 23;
        button.CornerRadius = new CornerRadius(7);
        button.Background = new SolidColorBrush(WithOpacity(ink.Color, surface ? (byte)15 : (byte)0));
    }

    private Border TagPill(TaskTag tag)
    {
        var color = TagBrush(tag.Color).Color;
        var text = Label(tag.Name, 11, true);
        return new() { Child = text, Background = new SolidColorBrush(WithOpacity(color, 39)),
            CornerRadius = new CornerRadius(10), Padding = new Thickness(7, 3, 7, 3) };
    }

    private FrameworkElement Disclosure(string label, FrameworkElement content, bool open, Action<bool> changed)
    {
        var section = Stack(3);
        section.Margin = new Thickness(0, 5, 0, 0);
        var header = new ToggleButton { IsChecked = open, CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0), Padding = new Thickness(0, 5, 6, 5), Background = ColorBrush(0, 0) };
        header.Resources["ToggleButtonBackgroundChecked"] = ColorBrush(0, 0);
        header.Resources["ToggleButtonBackgroundCheckedPointerOver"] = new SolidColorBrush(WithOpacity(accent.Color, 18));
        header.Resources["ToggleButtonBackgroundCheckedPressed"] = new SolidColorBrush(WithOpacity(accent.Color, 30));
        Name(header, label);
        var group = Stack(5, horizontal: true);
        var chevron = Glyph(open ? "\uE96E" : "\uE970", 8, Secondary);
        group.Children.Add(chevron);
        group.Children.Add(Label(label, 14, true, ResourceBrush("TextFillColorPrimaryBrush")));
        header.Content = group;
        content.Margin = new Thickness(0, 4, 0, 0);
        content.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        header.Click += (_, _) =>
        {
            var next = header.IsChecked == true;
            chevron.Glyph = next ? "\uE96E" : "\uE970";
            content.Visibility = next ? Visibility.Visible : Visibility.Collapsed;
            changed(next);
        };
        section.Children.Add(header);
        section.Children.Add(content);
        return section;
    }

    private async Task OpenTask(TaskItem task)
    {
        if (!mayWrite || working || editor?.Item.Id == task.Id || !await CanLeaveEditor()) return;
        showConversation = false;
        BeginEditor(snapshot.Tasks.FirstOrDefault(item => item.Id == task.Id) ?? task);
    }

    private void RestoreFocus(Guid? taskId = null) => DispatcherQueue.TryEnqueue(() =>
    {
        if (taskId is { } id && taskButtons.TryGetValue(id, out var row) && row.Focus(FocusState.Programmatic)) return;
        if (page == "today" && composer.IsEnabled) composer.Focus(FocusState.Programmatic);
    });

    private async void UpdateFocus()
    {
        var input = new TextBox { Text = preferences.Focus, PlaceholderText = "例如：摄影展已经结束" };
        Name(input, "近期关注");
        var fields = Stack(7);
        fields.Children.Add(input);
        fields.Children.Add(Empty("这会替换当前近况，原话保存在本机。"));
        if (await Dialog("更新你最近在关注的事", fields, "确认近况").ShowAsync() != ContentDialogResult.Primary) return;
        if (SaveFocus(input.Text)) RenderPage();
    }

    private bool SaveFocus(string text)
    {
        var value = text.Trim();
        var updated = new Dictionary<string, RememberedText>(preferences.Memory)
            { ["focus"] = new(value, DateTimeOffset.UtcNow) };
        if (!SavePreferences(preferences with { Focus = value, Memory = updated })) return false;
        Report("近期关注已更新。");
        return true;
    }
}
