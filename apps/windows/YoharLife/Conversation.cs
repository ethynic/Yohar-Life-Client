using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private readonly List<IntakeMessage> thread = [];
    private static readonly HttpClient modelHttp = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(30) };
    private readonly CloudTaskModel model = new(modelHttp);
    private IntakeTurn? lastTurn;
    private IntakeTurn? lastProposal;
    private int lastProposalMessageCount;
    private IntakeTurn? lastAdvice;
    private EditorDraft? parkedDraft;
    private int parkedMessageCount;
    private CancellationTokenSource? modelRequest;
    private ModelProvider? threadProvider;
    private string replyText = "";
    private bool pendingReply;
    private string? conversationError;

    private ModelProvider? ActiveProvider => CloudTaskModel.Providers.FirstOrDefault(provider => provider.Id == preferences.Provider && HasKey(provider));

    private void RenderComposer()
    {
        composerActions.Children.Clear();
        composer.IsEnabled = mayWrite && !working && editor is null && thread.Count == 0;
        composer.Visibility = thread.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (page != "today" || thread.Count > 0) return;
        if (!mayWrite || editor is not null) return;
        var hasInput = !string.IsNullOrWhiteSpace(composer.Text);
        var voice = CircleButton("\uE720", "语音输入", async () => await Dictate(composer));
        voice.IsEnabled = !working;
        composerActions.Children.Add(voice);
        if (hasInput) composerActions.Children.Add(Primary("直接记下来", () => StartIntake(true)));
        else composerActions.Children.Add(Primary("新建任务", NewLocalTask));
        if (ActiveProvider is null)
        {
            composerActions.Children.Add(QuietButton("配置模型", OpenModelSettings));
        }
        else
        {
            var send = CircleButton("\uE74A", "发送", () => StartIntake(false), prominent: true);
            send.IsEnabled = hasInput && !working;
            composerActions.Children.Add(send);
        }
    }

    private void NewLocalTask()
    {
        if (!mayWrite || working || editor is not null || thread.Count > 0) return;
        if (page == "today" && !string.IsNullOrWhiteSpace(composer.Text)) { StartIntake(true); return; }
        BeginEditor(new TaskItem { Title = "", PlannedOn = page == "today" ? today : null }, isNew: true);
    }

    private void ResumeConversation()
    {
        if (working || thread.Count == 0 || editor is not null) return;
        showConversation = true;
        RenderConversation();
        RenderPage();
    }

    private async void StartIntake(bool direct)
    {
        if (editor is not null || !mayWrite || working || thread.Count > 0) return;
        var input = composer.Text.Trim();
        if (input.Length == 0) { composer.Focus(FocusState.Programmatic); return; }
        if (direct || ActiveProvider is not { } provider)
        {
            BeginEditor(TaskIntake.Draft(input, today) with { TagIds = TaskIntake.ExplicitTags(new[] { input }, Tags) }, isNew: true);
            return;
        }
        threadProvider = provider;
        thread.Add(new("user", input));
        showConversation = true;
        pendingReply = true;
        RenderPage();
        await RequestTurn();
    }

    private void OpenModelSettings()
    {
        LeaveModelSettings();
        page = "settings";
        settingsPage = "models";
        modelSettingsProvider = threadProvider ?? PreferredModelSettingsProvider();
        RenderPage();
    }

    private async Task RequestTurn()
    {
        if (!pendingReply || modelRequest is not null || threadProvider is not { } provider) return;
        using var request = new CancellationTokenSource();
        modelRequest = request;
        conversationError = null;
        RenderConversation();
        try
        {
            var selectedModel = SelectedModel(provider);
            var key = LoadKey(provider);
            if (key is null)
            {
                conversationError = $"请重新配置 {provider.Name}，或直接记录当前内容。";
                return;
            }
            var result = await model.AskAsync(provider, selectedModel, key, thread.ToArray(), today, request.Token);
            if (modelRequest != request || request.IsCancellationRequested) return;
            lastTurn = result;
            pendingReply = false;
            if (result.Kind == "draft")
            {
                lastProposal = result;
                lastProposalMessageCount = thread.Count;
                if (showConversation && page == "today" && editor is null) OpenThreadDraft(result, includeSuggestions: false);
            }
            else
            {
                var message = result.Text ?? "";
                if (result.Kind == "advice")
                {
                    lastAdvice = result;
                    if (result.Suggestions is { Length: > 0 })
                        message += "\n" + string.Join("\n", result.Suggestions.Take(3).Select(text => "• " + text));
                }
                thread.Add(new("assistant", message));
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (error is HttpRequestException or IOException or InvalidDataException or InvalidOperationException
            or UnauthorizedAccessException or System.Text.Json.JsonException or KeyNotFoundException or OperationCanceledException
            or System.Security.Cryptography.CryptographicException)
        {
            if (modelRequest == request && !request.IsCancellationRequested)
                conversationError = "模型请求失败。可以重试或直接记录当前内容。";
        }
        finally
        {
            if (modelRequest == request)
            {
                modelRequest = null;
                if (showConversation && editor is null) RenderConversation();
                RenderComposer();
                Arrange();
            }
        }
    }

    private void RenderConversation()
    {
        if (thread.Count == 0 || editor is not null) return;
        panelHeader.Children.Clear();
        panelContent.Children.Clear();
        panelFooter.Children.Clear();
        panelHeader.Children.Add(Split(Label("梳理任务", 21, true), QuietButton("返回 Today", CloseConversationPanel)));
        panelHeader.Children.Add(Divider());
        foreach (var message in thread)
        {
            var bubble = Stack(4);
            var fromUser = message.Role == "user";
            bubble.Children.Add(Label(fromUser ? "你" : "Yohar", 12, true, fromUser ? accent : Secondary));
            bubble.Children.Add(Label(message.Content, 14));
            var card = Card(bubble);
            card.HorizontalAlignment = fromUser ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            if (fromUser) card.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(WithOpacity(accent.Color, 19));
            panelContent.Children.Add(card);
        }
        if (modelRequest is not null)
        {
            panelContent.Children.Add(new ProgressRing { IsActive = true, Width = 22, Height = 22 });
        }
        if (conversationError is not null)
        {
            panelContent.Children.Add(new InfoBar { IsOpen = true, Severity = InfoBarSeverity.Warning, Message = conversationError });
            panelContent.Children.Add(threadProvider is { } provider && !HasKey(provider)
                ? Button("配置模型", OpenModelSettings)
                : Button("重试", async () => await RequestTurn()));
        }
        if (lastTurn is { Kind: "question" } result && !pendingReply)
        {
            foreach (var choice in result.Choices?.Where(choice => !string.IsNullOrWhiteSpace(choice)).Take(3) ?? [])
                panelContent.Children.Add(Button(choice, () => SendReply(choice)));
        }
        var reply = new TextBox { PlaceholderText = "回复智能体", Text = replyText, IsEnabled = !pendingReply };
        reply.TextChanged += (_, _) => replyText = reply.Text;
        BindReturn(reply, () => SendReply(reply.Text));
        panelFooter.Children.Add(Divider());
        panelFooter.Children.Add(Split(reply, CircleButton("\uE74A", "发送", () => SendReply(reply.Text), prominent: true)));
        if (parkedDraft is not null || (!pendingReply && lastTurn?.Kind is "advice" or "draft"))
            panelFooter.Children.Add(Primary("查看待办草稿", () => OpenThreadDraft(lastProposal ?? lastTurn, lastTurn?.Kind == "advice")));
        var actions = Stack(5, horizontal: true);
        actions.Children.Add(QuietButton("直接记下来", () => OpenThreadDraft(lastProposal, false, direct: true)));
        actions.Children.Add(QuietButton("结束梳理", () => { EndConversation(); RenderPage(); RestoreFocus(); }));
        panelFooter.Children.Add(actions);
        Arrange();
        DispatcherQueue.TryEnqueue(() =>
        {
            if (showConversation && editor is null) panelScroll.ChangeView(null, panelScroll.ScrollableHeight, null, true);
        });
    }

    private async void SendReply(string reply)
    {
        if (modelRequest is not null || pendingReply || string.IsNullOrWhiteSpace(reply)) return;
        thread.Add(new("user", reply.Trim()));
        replyText = "";
        pendingReply = true;
        await RequestTurn();
    }

    private void OpenThreadDraft(IntakeTurn? turn, bool includeSuggestions, bool direct = false)
    {
        if (thread.Count == 0) return;
        if (parkedDraft is not null && (thread.Count == parkedMessageCount || direct))
        {
            if (direct)
            {
                CancelTurnForCapture();
                var newReplies = thread.Skip(parkedMessageCount).Where(message => message.Role == "user").Select(message => message.Content);
                parkedDraft.Item = TaskIntake.DirectCapture(parkedDraft.Item, parkedDraft.Original, newReplies, Tags);
                parkedMessageCount = thread.Count;
            }
            editor = parkedDraft;
            RenderPage();
            RenderEditor(focusTitle: true);
            return;
        }
        if (direct) CancelTurnForCapture();
        var evidence = thread.Where(message => message.Role == "user").Select(message => message.Content).ToArray();
        var task = TaskIntake.Draft(evidence[0], today, turn, evidence) with { TagIds = TaskIntake.ExplicitTags(evidence, Tags) };
        if (direct)
        {
            var newReplies = thread.Skip(Math.Max(1, lastProposalMessageCount)).Where(message => message.Role == "user")
                .Select(message => message.Content);
            task = TaskIntake.DirectCapture(task, task, newReplies, Tags);
        }
        else if (turn?.Kind != "draft" && evidence.Length > 1) task = task with { Notes = string.Join("\n", evidence.Skip(1)) };
        if ((includeSuggestions || (!direct && RequestsAdvice(evidence[^1]))) && (lastAdvice ?? turn) is { } advice)
        {
            var suggestions = new[] { advice.Text }.Concat(advice.Suggestions ?? []).Where(text => !string.IsNullOrWhiteSpace(text));
            task = task with { Notes = (task.Notes + "\n\n建议准备：\n" + string.Join("\n", suggestions)).Trim() };
        }
        BeginEditor(task, isNew: true, fromThread: true);
    }

    private void CancelTurnForCapture()
    {
        if (modelRequest is not { } request || !pendingReply) return;
        request.Cancel();
        modelRequest = null;
        conversationError = "本轮回复已停止。可以重试，或核对当前草稿。";
    }

    private static bool RequestsAdvice(string text) => text.Contains("建议") &&
        new[] { "放进去", "写进去", "保留", "加上", "带上" }.Any(text.Contains);

    private void CloseConversationPanel()
    {
        showConversation = false;
        RenderPage();
    }

    private void EndConversation()
    {
        modelRequest?.Cancel();
        modelRequest = null;
        thread.Clear();
        threadProvider = null;
        lastTurn = null;
        lastProposal = null;
        lastProposalMessageCount = 0;
        lastAdvice = null;
        parkedDraft = null;
        pendingReply = false;
        replyText = "";
        conversationError = null;
        showConversation = false;
    }
}
