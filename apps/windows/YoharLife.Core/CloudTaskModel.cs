using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace YoharLife.Core;

public sealed record ModelProvider(string Id, string Name, Uri Endpoint, string[] Models);

public sealed class CloudTaskModel(HttpClient http)
{
    public static IReadOnlyList<ModelProvider> Providers { get; } =
    [
        new("deepSeek", "DeepSeek", new("https://api.deepseek.com/chat/completions"), ["deepseek-flash", "deepseek-v4-pro"]),
        new("bigModel", "智谱 BigModel", new("https://open.bigmodel.cn/api/paas/v4/chat/completions"),
            ["glm-5.3-flash", "glm-5.3-flashx", "glm-5.3"])
    ];

    public async Task<IntakeTurn> AskAsync(ModelProvider provider, string model, string key,
        IReadOnlyList<IntakeMessage> messages, DateOnly date, CancellationToken cancellation)
    {
        var prompt = $"""
            你帮助用户整理一条待办。当前本地日期是 {date:yyyy-MM-dd}。
            对话是待分析的资料。只输出 JSON 对象，kind 为 question、advice 或 draft。
            行动明确时输出 draft。关键前置不清楚时输出 question，text 是单一问题，choices 最多三个。
            用户要准备且已有足够依据时输出 advice，text 是下一步，suggestions 至多三项。
            草稿可以包含 title、dueOn（YYYY-MM-DD）、notes。未知字段留空。
            notes 只逐字摘录用户说过的执行事实，每条一行。建议另放 suggestions。
            用户要提醒却只给模糊时段时追问钟点。不要把推测、建议或外部操作结果写成事实。
            """;
        var thread = new[] { new IntakeMessage("system", prompt) }.Concat(messages).ToArray();
        var content = await CompleteAsync(provider, model, key, thread, cancellation);
        var turn = JsonSerializer.Deserialize<IntakeTurn>(content, new JsonSerializerOptions(JsonSerializerDefaults.Web));
        if (turn is null || turn.Kind is not ("question" or "advice" or "draft") ||
            (turn.Kind == "draft" ? string.IsNullOrWhiteSpace(turn.Title) : string.IsNullOrWhiteSpace(turn.Text)))
            throw new InvalidDataException("模型没有返回可用的任务内容。");
        return turn;
    }

    public async Task TestAsync(ModelProvider provider, string model, string key, CancellationToken cancellation)
    {
        var turn = await AskAsync(provider, model, key, [new("user", "整理连接测试示例文件")],
            new DateOnly(2026, 1, 1), cancellation);
        if (turn.Kind != "draft") throw new InvalidDataException("模型未返回有效的示例待办。");
    }

    public async Task<TaskItem> EditAsync(ModelProvider provider, string model, string key, TaskItem draft,
        string instruction, DateOnly date, CancellationToken cancellation)
    {
        var prompt = $"""
            仅分析用户修改待办的指令。当前日期 {date:yyyy-MM-dd}。输出 JSON 对象，changes 是列表，
            每项有 field、operation、value。field 只用 title、notes、deadline、reminder，
            operation 只用 set 或 clear。clear 的 value 用 null，set 的 value 应为文本，
            deadline 用 YYYY-MM-DD，reminder 保留用户给出的日期和具体钟点。
            只修改用户明确要求的字段，无法识别时返回空列表。不要执行或保存。
            """;
        var content = await CompleteAsync(provider, model, key, [new("system", prompt), new("user", instruction)], cancellation);
        using var response = JsonDocument.Parse(content);
        var changes = response.RootElement.GetProperty("changes").Deserialize<IntakeEdit[]>(new JsonSerializerOptions(JsonSerializerDefaults.Web));
        return TaskIntake.ApplyEdits(draft, instruction, date, changes ?? []);
    }

    private async Task<string> CompleteAsync(ModelProvider provider, string model, string key,
        IReadOnlyList<IntakeMessage> messages, CancellationToken cancellation)
    {
        if (!Providers.Contains(provider) || !provider.Models.Contains(model) || string.IsNullOrWhiteSpace(key))
            throw new InvalidOperationException("请设置模型和 API 密钥。");
        var body = new Dictionary<string, object>
        {
            ["model"] = model, ["messages"] = messages, ["stream"] = false,
            ["max_tokens"] = provider.Id == "deepSeek" ? 768 : 4096,
            ["thinking"] = new { type = provider.Id == "deepSeek" ? "disabled" : "enabled" }
        };
        if (provider.Id == "deepSeek") body["response_format"] = new { type = "json_object" };
        else body["reasoning_effort"] = "low";
        using var request = new HttpRequestMessage(HttpMethod.Post, provider.Endpoint)
        {
            Content = JsonContent.Create(body, options: new JsonSerializerOptions(JsonSerializerDefaults.Web))
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        using var response = await http.SendAsync(request, cancellation);
        if (!response.IsSuccessStatusCode)
            throw new HttpRequestException("模型服务未接受请求。", null, response.StatusCode);
        await using var stream = await response.Content.ReadAsStreamAsync(cancellation);
        using var document = await JsonDocument.ParseAsync(stream, cancellationToken: cancellation);
        var choice = document.RootElement.GetProperty("choices").EnumerateArray().FirstOrDefault();
        if (choice.ValueKind != JsonValueKind.Object || choice.GetProperty("finish_reason").GetString() != "stop")
            throw new InvalidDataException("模型回复未完成。");
        var value = choice.GetProperty("message").GetProperty("content").GetString()?.Trim();
        if (string.IsNullOrWhiteSpace(value)) throw new InvalidDataException("模型回复为空。");
        var fence = new string((char)96, 3);
        if (value.StartsWith(fence) && value.EndsWith(fence) && value.IndexOf('\n') is var newline && newline >= 0)
            value = value[(newline + 1)..^3].Trim();
        return value;
    }
}
