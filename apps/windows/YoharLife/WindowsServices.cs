using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Windows.Data.Xml.Dom;
using Windows.Globalization;
using Windows.Media.SpeechRecognition;
using Windows.UI.Notifications;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private bool notificationsAvailable;
    private ToastNotifier? systemScheduler;
    private HashSet<Guid> scheduledReminders = [];
    private readonly Dictionary<Guid, DateTimeOffset> displayedReminders = [];
    private DateTimeOffset lastNotificationTick = DateTimeOffset.Now;
    private const string ReminderGroup = "yohar-life";

    private void StartNotifications()
    {
        try
        {
            _ = Windows.ApplicationModel.Package.Current;
            systemScheduler = ToastNotificationManager.CreateToastNotifier();
        }
        catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        try
        {
            var manager = AppNotificationManager.Default;
            if (!AppNotificationManager.IsSupported()) return;
            manager.NotificationInvoked += OnNotification;
            manager.Register();
            notificationsAvailable = true;
        }
        catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        scheduledReminders = SyncSystemReminders();
    }

    private void OnNotification(AppNotificationManager sender, AppNotificationActivatedEventArgs args) =>
        DispatcherQueue.TryEnqueue(() => Activate());

    private void StopNotifications()
    {
        if (!notificationsAvailable) return;
        var manager = AppNotificationManager.Default;
        manager.NotificationInvoked -= OnNotification;
        try { manager.Unregister(); }
        catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
    }

    private HashSet<Guid> SyncSystemReminders()
    {
        var scheduled = new HashSet<Guid>();
        if (systemScheduler is not { } notifier || !mayWrite) return scheduled;
        try
        {
            if (notifier.Setting != NotificationSetting.Enabled) return scheduled;
            var desired = snapshot.Tasks.Where(task => task.CompletedAt is null && task.ReminderAt > DateTimeOffset.Now)
                .ToDictionary(ReminderIdentifier);
            foreach (var item in notifier.GetScheduledToastNotifications().Where(item => item.Group == ReminderGroup))
            {
                if (desired.TryGetValue(item.Id, out var task) && item.DeliveryTime == task.ReminderAt &&
                    item.Content.GetXml() == ReminderContent(task).GetXml())
                {
                    desired.Remove(item.Id);
                    scheduled.Add(task.Id);
                }
                else notifier.RemoveFromSchedule(item);
            }
            foreach (var (id, task) in desired)
            {
                var toast = new ScheduledToastNotification(ReminderContent(task), task.ReminderAt!.Value)
                {
                    Id = id, Tag = id, Group = ReminderGroup
                };
                notifier.AddToSchedule(toast);
            }
            var accepted = notifier.GetScheduledToastNotifications().Where(item => item.Group == ReminderGroup)
                .Select(item => item.Id).ToHashSet();
            foreach (var (id, task) in desired)
                if (accepted.Contains(id)) scheduled.Add(task.Id);
        }
        catch (Exception error) when (error is InvalidOperationException or ArgumentException or System.Runtime.InteropServices.COMException) { }
        return scheduled;
    }

    private static string ReminderIdentifier(TaskItem task) => task.Id.ToString("N")[..16];

    private static XmlDocument ReminderContent(TaskItem task)
    {
        var document = new XmlDocument();
        document.LoadXml("<toast><visual><binding template=\"ToastGeneric\"><text>待办提醒</text><text/></binding></visual></toast>");
        document.GetElementsByTagName("text")[1].InnerText = task.Title;
        return document;
    }

    private void NotifyDue()
    {
        if (systemScheduler is not null || !notificationsAvailable) return;
        var now = DateTimeOffset.Now;
        foreach (var task in snapshot.Tasks.Where(task => task.CompletedAt is null && task.ReminderAt > lastNotificationTick && task.ReminderAt <= now))
        {
            var due = task.ReminderAt!.Value;
            if (displayedReminders.TryGetValue(task.Id, out var seen) && seen == due) continue;
            try
            {
                var notification = new AppNotificationBuilder().AddText("待办提醒").AddText(task.Title).BuildNotification();
                notification.Tag = ReminderIdentifier(task);
                AppNotificationManager.Default.Show(notification);
                displayedReminders[task.Id] = due;
            }
            catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException)
            {
                Report("Windows 通知未送出，请检查通知设置。", InfoBarSeverity.Warning);
            }
        }
        lastNotificationTick = now;
    }

    private async Task Dictate(TextBox target)
    {
        if (working) return;
        working = true;
        var description = Label("正在准备语音识别…", 15, true);
        description.TextAlignment = TextAlignment.Center;
        var activity = new ProgressRing { IsActive = true, Width = 39, Height = 39, Foreground = accent };
        var listening = Glyph("\uE720", 34, accent);
        listening.HorizontalAlignment = HorizontalAlignment.Center;
        listening.Visibility = Visibility.Collapsed;
        var languageDisplay = Empty("");
        languageDisplay.TextAlignment = TextAlignment.Center;
        var panel = Stack(10);
        panel.MinWidth = 275;
        panel.Children.Add(activity);
        panel.Children.Add(listening);
        panel.Children.Add(description);
        panel.Children.Add(languageDisplay);
        var dialog = Dialog("语音输入", panel, "停止录音");
        dialog.IsPrimaryButtonEnabled = false;
        var display = dialog.ShowAsync();
        using var cancel = new CancellationTokenSource();
        dialog.Closed += (_, _) => cancel.Cancel();
        try
        {
            var languageTag = preferences.SpeechLanguage == "system"
                ? ApplicationLanguages.Languages.Select(item => item.Split('-')[0]).FirstOrDefault(item => item is "zh" or "en") == "en"
                    ? "en-US" : "zh-CN"
                : preferences.SpeechLanguage;
            var language = SpeechRecognizer.SupportedTopicLanguages.FirstOrDefault(item => item.LanguageTag.Equals(languageTag, StringComparison.OrdinalIgnoreCase));
            if (language is null) throw new InvalidOperationException();
            languageDisplay.Text = language.DisplayName;
            using var recognizer = new SpeechRecognizer(language);
            recognizer.Constraints.Add(new SpeechRecognitionTopicConstraint(SpeechRecognitionScenario.Dictation, "task"));
            var compiled = await recognizer.CompileConstraintsAsync().AsTask(cancel.Token);
            if (compiled.Status != SpeechRecognitionResultStatus.Success) throw new InvalidOperationException();
            recognizer.StateChanged += (_, change) => DispatcherQueue.TryEnqueue(() =>
            {
                if (cancel.IsCancellationRequested || change.State != SpeechRecognizerState.Capturing) return;
                activity.IsActive = false;
                activity.Visibility = Visibility.Collapsed;
                listening.Visibility = Visibility.Visible;
                description.Text = "正在录音，可以说话";
                dialog.IsPrimaryButtonEnabled = true;
            });
            dialog.PrimaryButtonClick += async (_, args) =>
            {
                args.Cancel = true;
                dialog.IsPrimaryButtonEnabled = false;
                listening.Visibility = Visibility.Collapsed;
                activity.Visibility = Visibility.Visible;
                activity.IsActive = true;
                description.Text = "正在转写…";
                try { await recognizer.StopRecognitionAsync(); }
                catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException)
                {
                    activity.IsActive = false;
                    description.Text = "无法停止录音。可取消后重试。";
                }
            };
            var result = await recognizer.RecognizeAsync().AsTask(cancel.Token);
            if (result.Status == SpeechRecognitionResultStatus.Success && !string.IsNullOrWhiteSpace(result.Text))
            {
                target.Text = string.IsNullOrWhiteSpace(target.Text) ? result.Text : target.Text.TrimEnd() + " " + result.Text;
                target.SelectionStart = target.Text.Length;
                dialog.Hide();
                Report("语音已转写，可修改后再发送。");
            }
            else throw new InvalidOperationException();
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { }
        catch (Exception error) when (error is InvalidOperationException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            activity.IsActive = false;
            activity.Visibility = Visibility.Collapsed;
            listening.Visibility = Visibility.Collapsed;
            description.Text = "Windows 语音识别不可用或没有听到内容。请检查麦克风、语音语言和联机语音设置。";
            dialog.IsPrimaryButtonEnabled = false;
            dialog.CloseButtonText = "返回文字输入";
        }
        finally
        {
            await display;
            working = false;
            RenderComposer();
            target.Focus(FocusState.Programmatic);
        }
    }
}
