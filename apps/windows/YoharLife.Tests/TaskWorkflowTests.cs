using System.Net;
using System.Text.Json;
using Xunit;
using YoharLife.Core;

namespace YoharLife.Tests;

public sealed class TaskWorkflowTests
{
    private static readonly DateOnly Today = new(2026, 11, 23);

    [Theory]
    [InlineData("明天提交", 1)]
    [InlineData("周一回顾", 0)]
    [InlineData("下周一回顾", 7)]
    [InlineData("下星期天发布", 13)]
    public void DraftUsesCalendarDays(string input, int offset) =>
        Assert.Equal(Today.AddDays(offset), TaskIntake.Draft(input, Today).DueOn);

    [Theory]
    [InlineData("明天先做，周五交方案，今天下午三点提醒我")]
    [InlineData("周五交方案，安排到明天，今天下午三点提醒我")]
    public void PlanningAndReminderRemainIndependentOfDeadline(string input)
    {
        var draft = TaskIntake.Draft(input, Today);
        Assert.Equal("交方案", draft.Title);
        Assert.Equal(Today.AddDays(1), draft.PlannedOn);
        Assert.Equal(Today.AddDays(4), draft.DueOn);
        Assert.Equal(Today.ToDateTime(new TimeOnly(15, 0)), draft.ReminderAt!.Value.DateTime);
        Assert.False(draft.IsToday(Today));
        Assert.True(draft.IsToday(Today.AddDays(1)));
    }

    [Theory]
    [InlineData("周三或周五交稿")]
    [InlineData("明天交稿，周五交稿")]
    [InlineData("明天先做，后天先做，周五交稿")]
    public void AmbiguousDatesRequireManualChoiceEvenWithModelProposal(string input)
    {
        var turn = new IntakeTurn("draft", null, null, "交稿", "2026-11-27", null, null);
        var draft = TaskIntake.Draft(input, Today, turn);
        Assert.Null(draft.DueOn);
        Assert.Null(draft.PlannedOn);
        Assert.Equal(input, draft.Title);
    }

    [Fact]
    public void ReminderRequiresAnExplicitTimeAndCue()
    {
        Assert.Equal(15, TaskIntake.Draft("明天下午三点半提醒我交稿", Today).ReminderAt!.Value.Hour);
        Assert.Equal(30, TaskIntake.Draft("明天下午三点半提醒我交稿", Today).ReminderAt!.Value.Minute);
        Assert.Null(TaskIntake.Draft("明天下午三点交稿", Today).ReminderAt);
        Assert.Null(TaskIntake.Draft("明天下午提醒我交稿", Today).ReminderAt);
        Assert.Null(TaskIntake.Draft("明天三点或五点提醒我交稿", Today).ReminderAt);
        Assert.Null(TaskIntake.Draft("明天三点不要提醒我交稿", Today).ReminderAt);
    }

    [Fact]
    public void MacPrototypeReminderExampleKeepsTheDeadlineEmpty()
    {
        var draft = TaskIntake.Draft("今天下午3点提醒我给供应商回电话", Today);
        Assert.Equal("给供应商回电话", draft.Title);
        Assert.Null(draft.DueOn);
        Assert.Equal(Today, draft.PlannedOn);
        Assert.Equal(15, draft.ReminderAt!.Value.Hour);
    }

    [Fact]
    public void ExplicitDeadlineAndReminderCanHaveDifferentDates()
    {
        var draft = TaskIntake.Draft("明天提交合同，今天下午三点提醒我", Today);
        Assert.Equal("提交合同", draft.Title);
        Assert.Equal(Today.AddDays(1), draft.DueOn);
        Assert.Equal(Today, DateOnly.FromDateTime(draft.ReminderAt!.Value.DateTime));
    }

    [Fact]
    public void MacPrototypeQuotationExampleSeparatesTitleNotesAndTag()
    {
        const string input = "明天提交报价，备注写上报价含税，加上紧急标签";
        var draft = TaskIntake.Draft(input, Today);
        Assert.Equal("提交报价", draft.Title);
        Assert.Equal("报价含税", draft.Notes);
        Assert.Equal(Today.AddDays(1), draft.DueOn);
        Assert.Equal(new[] { TaskTag.Urgent }, TaskIntake.ExplicitTags([input], TaskTag.BuiltIn));
    }

    [Fact]
    public void DirectCaptureKeepsManualChangesAndFlagsEarlierModelFieldsAfterNewReplies()
    {
        var original = new TaskItem
        {
            Title = "确认预算", DueOn = Today.AddDays(1),
            ReminderAt = new DateTimeOffset(2026, 11, 24, 9, 0, 0, TimeSpan.Zero),
            TagIds = [TaskTag.Important],
            Notes = "预算以新版为准\n\n建议准备：\n找同事核对"
        };
        var manual = original with { DueOn = Today.AddDays(2), TagIds = [TaskTag.Important, TaskTag.Urgent] };
        var draft = TaskIntake.DirectCapture(manual, original, ["合同时间还不确定"], TaskTag.BuiltIn);
        Assert.Equal(Today.AddDays(2), draft.DueOn);
        Assert.Null(draft.ReminderAt);
        Assert.Equal(new[] { TaskTag.Urgent }, draft.TagIds);
        Assert.Contains("合同时间还不确定", draft.FactualNotes());
        Assert.Contains("先前草稿（待核对）", draft.Notes);
        Assert.DoesNotContain("找同事核对", draft.Notes);
    }

    [Fact]
    public void UnsupportedModelDatesAndEditFieldsAreIgnored()
    {
        var turn = new IntakeTurn("draft", null, null, "提交", "2026-12-08", null, null);
        var draft = TaskIntake.Draft("明天提交", Today, turn);
        Assert.Equal(Today.AddDays(1), draft.DueOn);
        var updated = TaskIntake.Edit(draft, "把标题改成提交测试稿", Today);
        Assert.Equal("提交测试稿", updated.Title);
        Assert.Equal(draft.DueOn, updated.DueOn);
        Assert.Equal(draft, TaskIntake.Edit(draft, "把提醒改成下午", Today));
    }

    [Fact]
    public void DraftUsesVerbatimFactsAndExplicitExistingTags()
    {
        var turn = new IntakeTurn("draft", null, null, "提交", null, "先让同事审阅\n已经发出", null);
        var draft = TaskIntake.Draft("提交，先让同事审阅，标为重要、紧急", Today, turn);
        Assert.Equal("先让同事审阅", draft.Notes);
        Assert.Equal(Today, draft.PlannedOn);
        Assert.Equal(new[] { TaskTag.Important, TaskTag.Urgent },
            TaskIntake.ExplicitTags(["这个会议很重要", "标为重要、紧急"], TaskTag.BuiltIn));
        Assert.Empty(TaskIntake.ExplicitTags(["参加重要会议"], TaskTag.BuiltIn));
    }

    [Fact]
    public void CloudEditRejectsUnsupportedDatesAndDuplicateFields()
    {
        var task = new TaskItem { Title = "测试用例" };
        Assert.Throws<InvalidDataException>(() => TaskIntake.ApplyEdits(task, "截止改为明天", Today,
            [new("deadline", "set", "2026-11-25")]));
        Assert.Throws<InvalidDataException>(() => TaskIntake.ApplyEdits(task, "改标题", Today,
            [new("title", "set", "样例"), new("title", "set", "重复")]));
        var edited = TaskIntake.ApplyEdits(task, "截止改为明天", Today, [new("deadline", "set", "2026-11-24")]);
        Assert.Equal(Today.AddDays(1), edited.DueOn);
        Assert.Equal(task.Title, edited.Title);
    }

    [Fact]
    public void FocusSuggestionsRequireRepeatedRecentTaskEvidence()
    {
        var tag = new TaskTag(Guid.NewGuid().ToString(), "摄影展", "blue");
        var task = new TaskItem { Title = "摄影展准备", TagIds = [tag.Id], CompletedAt = DateTimeOffset.UtcNow, CompletedOn = Today };
        var old = task with { Id = Guid.NewGuid(), CompletedOn = Today.AddDays(-35) };
        var snapshot = new Snapshot { Tasks = [task, old], Tags = [tag] };
        Assert.Empty(RecentFocus.Suggest(snapshot, Today));
        var second = task with { Id = Guid.NewGuid(), Title = "摄影展材料" };
        var candidate = Assert.Single(RecentFocus.Suggest(snapshot with { Tasks = [task, old, second] }, Today));
        Assert.Equal(new[] { task.Id, second.Id }, candidate.Evidence.Select(item => item.Id));
    }

    [Fact]
    public void LocalModelNeedsIndependentFactualSourcesForItsFocusProposal()
    {
        var tasks = new[]
        {
            new TaskItem { Title = "筹备摄影展" },
            new TaskItem { Title = "确认场地", Notes = "用于摄影展" },
            new TaskItem { Title = "走访", Notes = "建议准备：\n摄影展" }
        };
        Assert.Null(RecentFocus.VerifyProposal(new("摄影展", [1, 1]), tasks));
        Assert.Null(RecentFocus.VerifyProposal(new("摄影展", [1, 3]), tasks));
        Assert.Equal(tasks.Take(2), RecentFocus.VerifyProposal(new("摄影展", [1, 2]), tasks));
    }

    [Fact]
    public void RankingFiltersTodayAndCompletedAndDoesNotUseSuggestedNotesAsEvidence()
    {
        var imminent = new TaskItem { Title = "交稿", DueOn = Today.AddDays(1), Notes = "需要交给法务" };
        var focus = new TaskItem { Title = "摄影展安排" };
        var alreadyPlanned = new TaskItem { Title = "摄影展布置", DueOn = Today, PlannedOn = Today };
        var done = new TaskItem { Title = "摄影展资料", CompletedAt = DateTimeOffset.UtcNow };
        var onlySuggestion = new TaskItem { Title = "资料", Notes = "建议准备：\n摄影展资料" };
        var options = new[] { imminent, focus, alreadyPlanned, done, onlySuggestion };
        Assert.Equal(imminent.Id, Assert.Single(Recommendations.For(options, Today, "")).Task.Id);
        Assert.Equal(new[] { imminent.Id, focus.Id }, Recommendations.For(options, Today, "摄影展").Select(item => item.Task.Id));
    }

    [Fact]
    public async Task CloudClientParsesDraftAndUsesOnlyTheSelectedEndpoint()
    {
        var provider = CloudTaskModel.Providers[0];
        using var http = new HttpClient(new FakeHandler(async request =>
        {
            Assert.Equal(provider.Endpoint, request.RequestUri);
            Assert.Equal("fixture-key", request.Headers.Authorization!.Parameter);
            using var body = JsonDocument.Parse(await request.Content!.ReadAsStringAsync());
            Assert.Equal("合成任务", body.RootElement.GetProperty("messages")[1].GetProperty("content").GetString());
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""
                    {"choices":[{"finish_reason":"stop","message":{"content":"{\"kind\":\"draft\",\"title\":\"合成任务\"}"}}]}
                    """)
            };
        }));
        var turn = await new CloudTaskModel(http).AskAsync(provider, provider.Models[0], "fixture-key",
            [new("user", "合成任务")], Today, CancellationToken.None);
        Assert.Equal("draft", turn.Kind);
        Assert.Equal("合成任务", turn.Title);
    }

    [Theory]
    [InlineData("""{"kind":"draft","title":"整理示例文件"}""", true)]
    [InlineData("""{"kind":"draft","title":""}""", false)]
    [InlineData("""{"kind":"question","text":"要整理什么？"}""", false)]
    [InlineData("""{"ok":true}""", false)]
    public async Task ConnectionTestRequiresAValidDraftFromTheSampleTask(string response, bool valid)
    {
        var provider = CloudTaskModel.Providers[0];
        using var http = new HttpClient(new FakeHandler(async request =>
        {
            using var body = JsonDocument.Parse(await request.Content!.ReadAsStringAsync());
            var messages = body.RootElement.GetProperty("messages");
            Assert.Equal(2, messages.GetArrayLength());
            Assert.Equal("整理连接测试示例文件", messages[1].GetProperty("content").GetString());
            Assert.Equal(provider.Endpoint, request.RequestUri);
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(JsonSerializer.Serialize(new
                {
                    choices = new[] { new { finish_reason = "stop", message = new { content = response } } }
                }))
            };
        }));
        var model = new CloudTaskModel(http);
        if (valid) await model.TestAsync(provider, provider.Models[0], "fixture-key", CancellationToken.None);
        else await Assert.ThrowsAsync<InvalidDataException>(() =>
            model.TestAsync(provider, provider.Models[0], "fixture-key", CancellationToken.None));
    }

    private sealed class FakeHandler(Func<HttpRequestMessage, Task<HttpResponseMessage>> send) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) => send(request);
    }
}
