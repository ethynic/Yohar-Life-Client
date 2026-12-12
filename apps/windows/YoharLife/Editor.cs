using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using Windows.System;
using YoharLife.Core;

namespace YoharLife;

public sealed partial class MainWindow
{
    private sealed class EditorDraft(TaskItem item, bool isNew, bool fromThread)
    {
        public TaskItem Item { get; set; } = item;
        public TaskItem Original { get; } = item;
        public bool IsNew { get; } = isNew;
        public bool FromThread { get; } = fromThread;
        public List<TaskTag> NewTags { get; } = [];
        public List<AttachmentSource> Sources { get; } = [];
        public string Instruction { get; set; } = "";
        public string? PreviewedInstruction { get; set; }
        public bool NeedsPreview => !string.IsNullOrWhiteSpace(Instruction) && PreviewedInstruction != Instruction.Trim();
        public bool IsDirty => Item != Original || NewTags.Count > 0 || Sources.Count > 0 || NeedsPreview;
    }

    private void BeginEditor(TaskItem item, bool isNew = false, bool fromThread = false)
    {
        if (!mayWrite || working) return;
        editor = new(item, isNew, fromThread);
        RenderPage();
        RenderEditor(focusTitle: true);
    }

    private void RenderEditor(bool focusTitle = false)
    {
        if (editor is not { } draft) return;
        panelHeader.Children.Clear();
        panelContent.Children.Clear();
        panelFooter.Children.Clear();
        var item = draft.Item;
        var submit = Primary(draft.IsNew ? "确认添加" : "保存", SaveEditor);
        submit.CornerRadius = new CornerRadius(7);
        submit.IsEnabled = !string.IsNullOrWhiteSpace(draft.Item.Title) || draft.NeedsPreview;
        var heading = Label(draft.IsNew ? "确认任务" : "编辑任务", 17, true);
        if (draft.FromThread) panelHeader.Children.Add(Split(heading, AccentButton("返回对话", () => ParkDraft(draft))));
        else panelHeader.Children.Add(heading);
        if (!draft.IsNew) panelContent.Children.Add(InstructionBar(draft, submit));
        var title = new TextBox { PlaceholderText = "任务标题", Text = item.Title, MinHeight = 26 };
        Name(title, "任务标题");
        title.TextChanged += (_, _) =>
        {
            draft.Item = draft.Item with { Title = title.Text };
            submit.IsEnabled = !string.IsNullOrWhiteSpace(title.Text) || draft.NeedsPreview;
        };
        panelContent.Children.Add(title);
        panelContent.Children.Add(ScheduleFields(draft));
        panelContent.Children.Add(TagFields(draft));

        var notes = new TextBox { Text = item.Notes, PlaceholderText = "添加备注…", AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap, Height = 108 };
        Name(notes, "备注");
        ScrollViewer.SetVerticalScrollBarVisibility(notes, ScrollBarVisibility.Auto);
        notes.TextChanged += (_, _) => draft.Item = draft.Item with { Notes = notes.Text };
        var notesField = Stack(6);
        notesField.Children.Add(Label("备注", 12, brush: Secondary));
        notesField.Children.Add(notes);
        panelContent.Children.Add(notesField);
        var attachmentField = Stack(8);
        attachmentField.Children.Add(Label("附件", 12));
        var attachments = Stack(5);
        attachmentField.Children.Add(attachments);
        void PaintAttachments()
        {
            attachments.Children.Clear();
            attachments.Visibility = (draft.Item.AttachmentIds?.Length ?? 0) == 0 ? Visibility.Collapsed : Visibility.Visible;
            foreach (var id in draft.Item.AttachmentIds ?? [])
            {
                var existing = (snapshot.Attachments ?? []).FirstOrDefault(file => file.Id == id);
                var selection = draft.Sources.FirstOrDefault(file => file.Id == id);
                var name = existing?.OriginalFileName ?? selection?.Name ?? "附件";
                var size = existing?.ByteCount ?? selection?.ByteCount;
                var description = size is null ? name : $"{name}  ·  {size:N0} B";
                var file = existing is null ? (UIElement)Label(description, 13) : Button(description, async () => await Preview(existing));
                var remove = Button("移除", () =>
                {
                    draft.Item = draft.Item with { AttachmentIds = (draft.Item.AttachmentIds ?? []).Where(current => current != id).ToArray() };
                    draft.Sources.RemoveAll(source => source.Id == id);
                    PaintAttachments();
                });
                Name(remove, "移除附件 " + name);
                attachments.Children.Add(Split(file, remove));
            }
        }
        PaintAttachments();
        attachmentField.Children.Add(AccentButton("添加附件", async () =>
        {
            try
            {
                var picker = OpenPicker("*");
                var selected = await picker.PickMultipleFilesAsync();
                if (editor != draft) return;
                foreach (var file in selected)
                {
                    if (string.IsNullOrWhiteSpace(file.Path)) continue;
                    var details = await file.GetBasicPropertiesAsync();
                    if (editor != draft) return;
                    var source = new AttachmentSource(Guid.NewGuid(), file.Path, file.Name, file.ContentType, (long)details.Size);
                    draft.Sources.Add(source);
                    draft.Item = draft.Item with { AttachmentIds = [.. draft.Item.AttachmentIds ?? [], source.Id] };
                }
                PaintAttachments();
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
            {
                Report("无法打开文件选择器。", InfoBarSeverity.Error);
            }
        }, "\uE723", surface: true));
        panelContent.Children.Add(attachmentField);
        if (!draft.IsNew)
            panelContent.Children.Add(QuietButton("删除任务", async () =>
            {
                if (working || editor != draft) return;
                var confirm = Dialog("删除这项任务？", Label("将删除任务并取消提醒，当前草稿也会丢弃。", 14), "删除");
                if (await confirm.ShowAsync() != ContentDialogResult.Primary || working || editor != draft) return;
                var remaining = snapshot.Tasks.Where(t => t.Id != draft.Original.Id).ToArray();
                if (remaining.Length + 1 != snapshot.Tasks.Length) return;
                if (!await Commit(snapshot with { Tasks = remaining }, "已删除任务。")) return;
                CloseEditor();
                Report("已删除任务。", action: Button("撤销", Undo));
            }));

        var buttons = Stack(8, horizontal: true);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        buttons.Children.Add(AccentButton("取消", CloseEditor, surface: true));
        buttons.Children.Add(submit);
        panelFooter.Children.Add(buttons);
        if (focusTitle) DispatcherQueue.TryEnqueue(() => title.Focus(FocusState.Programmatic));
        Arrange();
    }

    private FrameworkElement InstructionBar(EditorDraft draft, Button submit)
    {
        var instruction = new TextBox { PlaceholderText = "告诉我你要怎么改", Text = draft.Instruction };
        Name(instruction, "告诉我你要怎么改");
        var action = CircleButton("\uE74A", "预览修改", SaveEditor, prominent: true);
        var clear = QuietButton("清空指令", () =>
        {
            instruction.Text = "";
            instruction.Focus(FocusState.Programmatic);
        });
        var buttons = Stack(4, horizontal: true);
        buttons.Children.Add(clear);
        buttons.Children.Add(action);
        void Refresh()
        {
            var hasText = !string.IsNullOrWhiteSpace(draft.Instruction);
            clear.Visibility = hasText ? Visibility.Visible : Visibility.Collapsed;
            action.IsEnabled = hasText && !working;
            var name = draft.NeedsPreview ? "预览修改" : "保存修改";
            Name(action, name);
            ToolTipService.SetToolTip(action, name);
            if (submit.Content is TextBlock buttonLabel) buttonLabel.Text = draft.NeedsPreview ? "预览修改" : "保存";
            submit.IsEnabled = !string.IsNullOrWhiteSpace(draft.Item.Title) || draft.NeedsPreview;
        }
        instruction.TextChanged += (_, _) => { draft.Instruction = instruction.Text; Refresh(); };
        instruction.Loaded += (_, _) =>
        {
            if (draft.PreviewedInstruction is null) return;
            instruction.Focus(FocusState.Programmatic);
            instruction.SelectionStart = instruction.Text.Length;
        };
        BindReturn(instruction, () => { if (!string.IsNullOrWhiteSpace(draft.Instruction)) SaveEditor(); });
        Refresh();
        return Split(instruction, buttons);
    }

    private async Task PrepareInstruction(EditorDraft draft)
    {
        var instruction = draft.Instruction.Trim();
        if (ActiveProvider is { } provider)
        {
            if (await AuthorizeEdit(provider) && editor == draft)
                await ApplyCloudEdit(draft, instruction, provider);
            return;
        }
        var changed = TaskIntake.Edit(draft.Item, instruction, today);
        if (changed == draft.Item) { Report("未识别到可应用的字段，请手动修改或清空指令。", InfoBarSeverity.Warning); return; }
        PreviewInstruction(draft, changed, instruction);
    }

    private async Task<bool> AuthorizeEdit(ModelProvider provider)
    {
        if (preferences.EditProviders.Contains(provider.Id)) return true;
        var dialog = Dialog("允许模型整理修改指令？", Label($"使用智能编辑时，修改指令将发给 {provider.Name}。现有任务和附件留在本机。", 14),
            "允许");
        return await dialog.ShowAsync() == ContentDialogResult.Primary &&
            SavePreferences(preferences with { EditProviders = [.. preferences.EditProviders, provider.Id] });
    }

    private void PreviewInstruction(EditorDraft draft, TaskItem changed, string instruction)
    {
        draft.Item = changed;
        draft.PreviewedInstruction = instruction;
        RenderEditor();
        Report("草稿已更新，请核对后保存。");
    }

    private async Task ApplyCloudEdit(EditorDraft draft, string instruction, ModelProvider provider)
    {
        if (working || string.IsNullOrWhiteSpace(instruction)) return;
        var basis = draft.Item;
        working = true;
        Report("正在分析编辑指令。", InfoBarSeverity.Informational);
        try
        {
            var key = LoadKey(provider) ?? throw new InvalidOperationException();
            var changed = await model.EditAsync(provider, SelectedModel(provider), key, basis,
                instruction.Trim(), today, CancellationToken.None);
            if (editor != draft || draft.Item != basis)
            {
                Report("草稿在请求期间已修改，请重新预览。", InfoBarSeverity.Warning);
                return;
            }
            working = false;
            PreviewInstruction(draft, changed, instruction);
        }
        catch (Exception error) when (error is HttpRequestException or IOException or InvalidDataException or InvalidOperationException or
            OperationCanceledException or System.Text.Json.JsonException or KeyNotFoundException or
            System.Security.Cryptography.CryptographicException or UnauthorizedAccessException)
        {
            Report("模型未能预览修改。可以用本机预览或手动编辑。", InfoBarSeverity.Warning);
        }
        finally { working = false; }
    }

    private async void SaveEditor() => await SaveEditorAsync();

    private async Task<bool> SaveEditorAsync()
    {
        if (editor is not { } draft || working) return false;
        if (draft.NeedsPreview)
        {
            await PrepareInstruction(draft);
            return false;
        }
        var item = draft.Item with { Title = draft.Item.Title.Trim(), UpdatedAt = DateTimeOffset.UtcNow };
        if (item.Title.Length == 0) { Report("请输入任务标题。", InfoBarSeverity.Warning); return false; }
        var next = snapshot with
        {
            Tasks = draft.IsNew ? [.. snapshot.Tasks, item] : snapshot.Tasks.Select(task => task.Id == item.Id ? item : task).ToArray(),
            Tags = [.. snapshot.Tags ?? [], .. draft.NewTags.Where(tag => item.HasTag(tag.Id))]
        };
        panelScroll.IsEnabled = false;
        try
        {
            if (!await Commit(next, draft.IsNew ? "任务已添加。" : "已保存任务。", draft.Sources.ToArray())) return false;
        }
        finally { panelScroll.IsEnabled = true; }
        editor = null;
        if (draft.FromThread) EndConversation();
        if (draft.IsNew && page == "today") composer.Text = "";
        RenderPage();
        if (item.ReminderAt is not null && scheduledReminders.Contains(item.Id))
            Report("任务已保存，Windows 已接收提醒安排。", action: Button("撤销", Undo));
        else if (item.ReminderAt is { } at && at > DateTimeOffset.Now && systemScheduler is null && notificationsAvailable)
            Report("任务已保存。保持 Yohar Life 运行以接收 Windows 通知。", action: Button("撤销", Undo));
        else if (item.ReminderAt is not null)
            Report("任务已保存。请检查提醒时间和 Windows 通知状态。", InfoBarSeverity.Warning, Button("撤销", Undo));
        RestoreFocus(draft.IsNew ? null : item.Id);
        return true;
    }

    private void CloseEditor()
    {
        if (working) return;
        var previous = editor;
        editor = null;
        if (previous?.FromThread == true) EndConversation();
        RenderPage();
        RestoreFocus(previous?.IsNew == false ? previous.Item.Id : null);
    }

    private void ParkDraft(EditorDraft draft)
    {
        if (working) return;
        parkedDraft = draft;
        parkedMessageCount = thread.Count;
        editor = null;
        showConversation = true;
        RenderConversation();
        RenderPage();
    }

    private bool askingToLeave;

    private async Task<bool> CanLeaveEditor()
    {
        if (editor?.IsDirty != true) return true;
        if (askingToLeave) return false;
        askingToLeave = true;
        try
        {
            var dialog = Dialog("如何处理当前草稿？", Label("当前修改还没有保存。", 14), "保存", "继续编辑");
            dialog.SecondaryButtonText = "放弃修改";
            return await dialog.ShowAsync() switch
            {
                ContentDialogResult.Primary => await SaveEditorAsync(),
                ContentDialogResult.Secondary => true,
                _ => false
            };
        }
        finally { askingToLeave = false; }
    }

    private async Task Preview(Attachment attachment)
    {
        try
        {
            var path = await Task.Run(() => store.PreparePreview(attachment));
            var file = await Windows.Storage.StorageFile.GetFileFromPathAsync(path);
            if (!await Launcher.LaunchFileAsync(file)) Report("Windows 找不到可以打开该附件的应用。", InfoBarSeverity.Warning);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            Report("附件无法读取或校验失败。", InfoBarSeverity.Error);
        }
    }

    private FileOpenPicker OpenPicker(params string[] extensions)
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var extension in extensions) picker.FileTypeFilter.Add(extension);
        return picker;
    }

    private ContentDialog Dialog(string title, UIElement content, string primary, string close = "取消") =>
        new() { XamlRoot = shell.XamlRoot, Title = title, Content = content, PrimaryButtonText = primary, CloseButtonText = close };

    private static CalendarDatePicker DatePicker(string? header, DateOnly? value) =>
        new() { Header = header, PlaceholderText = "选择日期", Language = "zh-CN",
            Date = value is { } date ? new DateTimeOffset(date.ToDateTime(new TimeOnly(12, 0), DateTimeKind.Local)) : null,
            HorizontalAlignment = HorizontalAlignment.Stretch };

    private static DateOnly? ToDay(DateTimeOffset? date) => date is { } value ? DateOnly.FromDateTime(value.Date) : null;
}
