using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private ModelProvider modelSettingsProvider = CloudTaskModel.Providers[0];
    private Grid? modelSettingsView;
    private PasswordBox? modelKeyInput;
    private bool modelKeyEditing;
    private string? modelSettingsNotice;
    private CancellationTokenSource? modelConnectionTest;

    private void SelectSettingsSection(string section)
    {
        if (settingsPage == section) return;
        LeaveModelSettings();
        settingsPage = section;
        if (section == "models") modelSettingsProvider = PreferredModelSettingsProvider();
        RenderPage();
    }

    private ModelProvider PreferredModelSettingsProvider() =>
        CloudTaskModel.Providers.FirstOrDefault(provider => provider.Id == preferences.Provider) ?? CloudTaskModel.Providers[0];

    private void LeaveModelSettings()
    {
        CancelModelConnectionTest();
        ClearModelKeyEditor();
        modelSettingsView = null;
        modelSettingsNotice = null;
    }

    private void ClearModelKeyEditor()
    {
        if (modelKeyInput is not null) modelKeyInput.Password = "";
        modelKeyInput = null;
        modelKeyEditing = false;
    }

    private void CancelModelConnectionTest()
    {
        var previous = modelConnectionTest;
        modelConnectionTest = null;
        previous?.Cancel();
    }

    private void Models()
    {
        var layout = new Grid { RowSpacing = 12, ColumnSpacing = 12 };
        layout.ColumnDefinitions.Add(new());
        layout.ColumnDefinitions.Add(new());
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        layout.SizeChanged += (_, _) => ArrangeModelSettings(layout);
        modelSettingsView = layout;
        settingsContent.Children.Add(layout);
        DrawModelSettings();
    }

    private void DrawModelSettings()
    {
        if (modelSettingsView is not { } layout) return;
        var rememberedInput = modelKeyEditing ? modelKeyInput?.Password : null;
        if (modelKeyInput is not null) modelKeyInput.Password = "";
        modelKeyInput = null;
        var provider = modelSettingsProvider;
        var configured = HasKey(provider);
        var isDefault = configured && preferences.Provider == provider.Id;

        var providers = Stack(5);
        foreach (var entry in CloudTaskModel.Providers)
        {
            var isSelected = entry == provider;
            var hasKey = HasKey(entry);
            var isActive = hasKey && preferences.Provider == entry.Id;
            var state = hasKey ? "已配置" : "未配置";
            var item = QuietButton(entry.Name, () =>
            {
                if (modelSettingsProvider == entry) return;
                CancelModelConnectionTest();
                ClearModelKeyEditor();
                modelSettingsNotice = null;
                modelSettingsProvider = entry;
                DrawModelSettings();
            });
            item.HorizontalAlignment = HorizontalAlignment.Stretch;
            item.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            item.Padding = new Thickness(8);
            item.Background = new SolidColorBrush(WithOpacity(accent.Color, isSelected ? (byte)32 : (byte)10));
            var text = Stack(3);
            text.Children.Add(Label(entry.Name, 13, true));
            text.Children.Add(Label(state, 11, brush: Secondary));
            var leading = Split(Glyph(entry.Id == "deepSeek" ? "\uE945" : "\uECA5", 14, accent), text, endStretches: true);
            item.Content = isActive ? Split(leading, Glyph("\uE73E", 13, accent)) : leading;
            Name(item, $"{entry.Name}，{state}" + (isActive ? "，默认" : ""));
            if (isSelected) AutomationProperties.SetItemStatus(item, "当前服务商");
            providers.Children.Add(item);
        }

        var detail = Stack(10);
        var title = Label(provider.Name, 17, true);
        if (isDefault) detail.Children.Add(Split(title, Label("当前默认", 12, true, accent)));
        else detail.Children.Add(title);
        var picker = new ComboBox { ItemsSource = provider.Models, SelectedItem = SelectedModel(provider) };
        Name(picker, "模型");
        picker.SelectionChanged += (_, _) =>
        {
            if (layout != modelSettingsView || modelSettingsProvider != provider ||
                picker.SelectedItem is not string selected || selected == SelectedModel(provider)) return;
            CancelModelConnectionTest();
            modelSettingsNotice = null;
            if (SavePreferences(preferences with { Models = new(preferences.Models) { [provider.Id] = selected } }))
                DrawModelSettings();
            else picker.SelectedItem = SelectedModel(provider);
        };
        detail.Children.Add(Split(Label("模型", 14), picker));
        if (configured)
        {
            var mask = Stack(8, horizontal: true);
            mask.Children.Add(Label("••••••••••••", 14));
            mask.Children.Add(Glyph("\uE72E", 12, Secondary));
            mask.Children.Add(Label("已配置", 12, brush: Secondary));
            Name(mask, "密钥已配置");
            detail.Children.Add(mask);
        }
        if (modelKeyEditing)
        {
            var placeholder = provider.Id == "bigModel" ? "标准 API Key" : "API Key";
            var input = new PasswordBox { PlaceholderText = placeholder, PasswordRevealMode = PasswordRevealMode.Hidden,
                Password = rememberedInput ?? "" };
            modelKeyInput = input;
            Name(input, placeholder);
            var save = Primary("保存密钥", () => SaveModelSettingsKey(provider, input));
            save.IsEnabled = !string.IsNullOrWhiteSpace(input.Password);
            input.PasswordChanged += (_, _) => save.IsEnabled = !string.IsNullOrWhiteSpace(input.Password);
            detail.Children.Add(input);
            detail.Children.Add(ModelSettingsActions(save, QuietButton("取消", () =>
            {
                ClearModelKeyEditor();
                modelSettingsNotice = null;
                DrawModelSettings();
            })));
        }
        else if (configured)
        {
            var test = Button("测试连接", async () => await TestModelConnection(provider));
            test.IsEnabled = modelConnectionTest is null;
            detail.Children.Add(ModelSettingsActions(
                Button("更换密钥", EditModelKey), test, Button("移除密钥", () => RemoveModelSettingsKey(provider))));
            if (!isDefault) detail.Children.Add(Primary("设为默认", async () => await ConfirmDefaultModel(provider)));
        }
        else detail.Children.Add(Button("添加密钥", EditModelKey));

        if (modelConnectionTest is not null)
        {
            var testing = Stack(7, horizontal: true);
            testing.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true });
            testing.Children.Add(Label("正在测试连接", 12, brush: Secondary));
            detail.Children.Add(testing);
        }
        if (modelSettingsNotice is not null)
        {
            var notice = Label(modelSettingsNotice, 13);
            AutomationProperties.SetLiveSetting(notice, AutomationLiveSetting.Polite);
            detail.Children.Add(notice);
        }
        detail.Children.Add(Divider());
        detail.Children.Add(Empty("API Key 由 Windows 加密并保存在本机。"));
        detail.Children.Add(Empty("设为默认后，服务商会收到本次待办对话的消息和日期参考。修改已有待办时，只发送本次修改指令和日期参考。测试只发送示例文字，费用计入你的服务商账户。"));
        var card = Card(detail);
        card.HorizontalAlignment = HorizontalAlignment.Stretch;
        card.VerticalAlignment = VerticalAlignment.Top;

        layout.Children.Clear();
        layout.Children.Add(providers);
        layout.Children.Add(card);
        ArrangeModelSettings(layout);
    }

    private static void ArrangeModelSettings(Grid layout)
    {
        if (layout.Children.Count < 2 || layout.Children[1] is not FrameworkElement card) return;
        var stacked = layout.ActualWidth is > 0 and < 440;
        layout.ColumnDefinitions[0].Width = stacked ? new GridLength(1, GridUnitType.Star) : new GridLength(146);
        layout.ColumnDefinitions[1].Width = stacked ? new GridLength(0) : new GridLength(1, GridUnitType.Star);
        Grid.SetColumn(card, stacked ? 0 : 1);
        Grid.SetRow(card, stacked ? 1 : 0);
    }

    private static FrameworkElement ModelSettingsActions(params Button[] buttons)
    {
        var container = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal };
        foreach (var button in buttons)
        {
            button.Margin = new Thickness(0, 0, 6, 5);
            container.Children.Add(button);
        }
        return container;
    }

    private void EditModelKey()
    {
        CancelModelConnectionTest();
        modelSettingsNotice = null;
        modelKeyEditing = true;
        DrawModelSettings();
        DispatcherQueue.TryEnqueue(() => modelKeyInput?.Focus(FocusState.Programmatic));
    }

    private void SaveModelSettingsKey(ModelProvider provider, PasswordBox editor)
    {
        var entered = editor.Password.Trim();
        if (entered.Length == 0 || entered.Any(ch => ch is < '!' or > '~'))
        {
            modelSettingsNotice = "请输入有效的 API Key。";
            DrawModelSettings();
            return;
        }
        try
        {
            SaveKey(provider, entered);
            ClearModelKeyEditor();
            modelSettingsNotice = "密钥已保存到本机。";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or CryptographicException)
        {
            modelSettingsNotice = "无法访问本机密钥，请重试。";
        }
        DrawModelSettings();
    }

    private async Task ConfirmDefaultModel(ModelProvider provider)
    {
        var dialog = Dialog($"使用 {provider.Name} 处理待办？",
            Label("服务商会处理本次待办对话的消息或本次修改指令，以及日期参考。费用计入你的服务商账户。", 14),
            "设为默认");
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || modelSettingsView is null || modelSettingsProvider != provider) return;
        CancelModelConnectionTest();
        try
        {
            if (string.IsNullOrWhiteSpace(LoadKey(provider))) modelSettingsNotice = "找不到已保存的 API Key，请重新保存。";
            else if (SavePreferences(preferences with { Provider = provider.Id, EditProviders = [provider.Id] }))
            {
                modelSettingsNotice = null;
                RenderComposer();
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or CryptographicException)
        {
            modelSettingsNotice = "无法访问本机密钥，请重试。";
        }
        DrawModelSettings();
    }

    private void RemoveModelSettingsKey(ModelProvider provider)
    {
        CancelModelConnectionTest();
        try
        {
            File.Delete(KeyPath(provider));
            if (preferences.Provider == provider.Id)
            {
                var cleared = preferences with { Provider = null, EditProviders = [] };
                if (!SavePreferences(cleared)) preferences = cleared;
            }
            modelSettingsNotice = "已移除此设备上的密钥。";
            RenderComposer();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            modelSettingsNotice = "无法移除本机密钥，请重试。";
        }
        DrawModelSettings();
    }

    private async Task TestModelConnection(ModelProvider provider)
    {
        if (modelConnectionTest is not null) return;
        using var request = new CancellationTokenSource();
        modelConnectionTest = request;
        modelSettingsNotice = null;
        DrawModelSettings();
        try
        {
            var key = LoadKey(provider);
            if (string.IsNullOrWhiteSpace(key))
            {
                modelSettingsNotice = "找不到已保存的 API Key，请重新保存。";
                return;
            }
            await model.TestAsync(provider, SelectedModel(provider), key, request.Token);
            if (modelConnectionTest == request) modelSettingsNotice = "连接成功，模型已返回有效的示例待办。";
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (error is HttpRequestException or IOException or InvalidDataException or InvalidOperationException or
            OperationCanceledException or JsonException or KeyNotFoundException or CryptographicException or UnauthorizedAccessException or FormatException)
        {
            if (modelConnectionTest == request)
                modelSettingsNotice = error switch
                {
                    HttpRequestException { StatusCode: HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden }
                        => "服务商拒绝访问，请检查 API Key 和账号权限。",
                    HttpRequestException { StatusCode: HttpStatusCode.PaymentRequired or HttpStatusCode.TooManyRequests }
                        => "服务商报告余额、额度或请求频率受限。",
                    InvalidDataException or JsonException or KeyNotFoundException or InvalidOperationException
                        => "模型暂未返回可用的示例待办。",
                    CryptographicException or UnauthorizedAccessException or IOException
                        => "无法访问本机密钥，请重试。",
                    FormatException => "请输入有效的 API Key。",
                    _ => "连接测试失败，请检查网络或稍后重试。"
                };
        }
        finally
        {
            if (modelConnectionTest == request)
            {
                modelConnectionTest = null;
                DrawModelSettings();
            }
        }
    }
}
