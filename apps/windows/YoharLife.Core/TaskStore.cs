using System.IO.Compression;
using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YoharLife.Core;

public sealed class TaskStore(string folder)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
        Converters = { new PortableTimestamp() }
    };

    private sealed class PortableTimestamp : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
            reader.TryGetDateTimeOffset(out var value) ? value : throw new JsonException("任务时间戳无效。");

        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
            writer.WriteStringValue(value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
    }

    private string Main => Path.Combine(folder, "manifest.json");
    private string Backup => Path.Combine(folder, "manifest.previous.json");
    public string AttachmentPath(Guid id) => Path.Combine(folder, "attachments", id.ToString());

    public (Snapshot Snapshot, bool Recovered) Load()
    {
        try { return (Read(File.ReadAllBytes(Main)), false); }
        catch (FileNotFoundException) { }
        catch (DirectoryNotFoundException) { }
        catch (Exception error) when (error is JsonException or InvalidDataException)
        {
            return (Read(File.ReadAllBytes(Backup)), true);
        }
        try { return (Read(File.ReadAllBytes(Backup)), true); }
        catch (FileNotFoundException) { return (new(), false); }
        catch (DirectoryNotFoundException) { return (new(), false); }
    }

    public Snapshot Save(Snapshot snapshot, Guid? expectedSnapshotId, IEnumerable<AttachmentSource>? sources = null)
    {
        Directory.CreateDirectory(folder);
        using var lease = File.Open(Path.Combine(folder, "write.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        var current = Load();
        if ((File.Exists(Main) || File.Exists(Backup)) && current.Snapshot.SnapshotId != expectedSnapshotId)
            throw new IOException("本地任务已在另一窗口更新。");

        var references = snapshot.Tasks.SelectMany(task => task.AttachmentIds ?? []).ToHashSet();
        var attachments = (snapshot.Attachments ?? []).Where(item => references.Contains(item.Id)).ToList();
        var created = new List<string>();
        // Only retire files that the previous backup is about to release.
        var retired = new HashSet<Guid>();
        if (!current.Recovered && File.Exists(Main) && File.Exists(Backup))
        {
            try
            {
                var previous = Read(File.ReadAllBytes(Backup));
                retired.UnionWith((previous.Attachments ?? []).Select(file => file.Id));
                retired.ExceptWith((current.Snapshot.Attachments ?? []).Select(file => file.Id));
                retired.ExceptWith(references);
            }
            catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException or JsonException)
            {
                retired.Clear();
            }
        }
        try
        {
            foreach (var source in sources ?? [])
            {
                if (!references.Contains(source.Id)) continue;
                var target = AttachmentPath(source.Id);
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                using var input = File.OpenRead(source.Path);
                using var output = File.Open(target, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
                created.Add(target);
                input.CopyTo(output);
                output.Flush(true);
                output.Position = 0;
                attachments.Add(new(source.Id, source.Name, source.ContentType, output.Length,
                    Convert.ToHexString(SHA256.HashData(output)).ToLowerInvariant()));
            }
            snapshot = snapshot with { SnapshotId = Guid.NewGuid(), Attachments = [.. attachments] };
            Validate(snapshot);
            var temp = Main + "." + Guid.NewGuid().ToString("N");
            try
            {
                using (var output = File.Open(temp, FileMode.CreateNew))
                {
                    JsonSerializer.Serialize(output, snapshot, Json);
                    output.Flush(true);
                }
                if (File.Exists(Main))
                    File.Replace(temp, Main, current.Recovered ? null : Backup);
                else
                    File.Move(temp, Main);
            }
            finally { TryDelete(temp); }
            foreach (var id in retired) TryDelete(AttachmentPath(id));
            return snapshot;
        }
        catch
        {
            foreach (var file in created) TryDelete(file);
            throw;
        }
    }

    public void Export(string destination, Snapshot snapshot)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(snapshot, Json);
        var temp = destination + "." + Guid.NewGuid().ToString("N");
        try
        {
            if (Path.GetExtension(destination).Equals(".json", StringComparison.OrdinalIgnoreCase))
            {
                if (snapshot.Attachments is { Length: > 0 }) throw new InvalidDataException("含附件的备份需要使用 ZIP。");
                File.WriteAllBytes(temp, json);
            }
            else
            {
                using var zip = ZipFile.Open(temp, ZipArchiveMode.Create);
                using (var manifest = zip.CreateEntry("manifest.json").Open()) manifest.Write(json);
                foreach (var attachment in snapshot.Attachments ?? [])
                {
                    using var input = File.OpenRead(AttachmentPath(attachment.Id));
                    Verify(input, attachment);
                    input.Position = 0;
                    using var output = zip.CreateEntry("attachments/" + attachment.Id.ToString().ToUpperInvariant()).Open();
                    input.CopyTo(output);
                }
            }
            File.Move(temp, destination, true);
        }
        finally { TryDelete(temp); }
    }

    public static Snapshot InspectBackup(string path)
    {
        if (Path.GetExtension(path).Equals(".json", StringComparison.OrdinalIgnoreCase))
        {
            if (new FileInfo(path).Length > 32 * 1024 * 1024) throw new InvalidDataException("备份清单过大。");
            var snapshot = Read(File.ReadAllBytes(path));
            if (snapshot.Attachments is { Length: > 0 }) throw new InvalidDataException("缺少附件，请选择 ZIP。");
            return snapshot;
        }

        using var zip = ZipFile.OpenRead(path);
        var entries = zip.Entries.Where(entry => entry.Name.Length != 0)
            .ToLookup(entry => entry.FullName, StringComparer.OrdinalIgnoreCase);
        var manifest = SingleEntry(entries["manifest.json"]);
        if (manifest.Length > 32 * 1024 * 1024) throw new InvalidDataException("备份清单过大。");
        using var stream = manifest.Open();
        var result = Decode(stream);
        foreach (var attachment in result.Attachments ?? [])
        {
            var entry = SingleEntry(entries[$"attachments/{attachment.Id}"]);
            if (entry.Length != attachment.ByteCount) throw new InvalidDataException("附件大小不符。");
            using var file = entry.Open();
            VerifyHash(file, attachment);
        }
        return result;
    }

    public Snapshot RestoreToNewLibrary(string path, Snapshot preview)
    {
        // Keep the original file open for the entire restore and never use user-supplied paths for extraction.
        using var source = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        var verified = InspectBackup(path);
        if (JsonSerializer.Serialize(verified, Json) != JsonSerializer.Serialize(preview, Json))
            throw new InvalidDataException("备份内容已改变，请重新选择。");
        if (File.Exists(Main) || File.Exists(Backup)) throw new IOException("需要全新的任务库。");
        var staging = Directory.CreateTempSubdirectory("YoharRestore-");
        try
        {
            var files = new List<AttachmentSource>();
            if (verified.Attachments is { Length: > 0 } items)
            {
                using var zip = new ZipArchive(source, ZipArchiveMode.Read, leaveOpen: true);
                var entries = zip.Entries.ToLookup(e => e.FullName, StringComparer.OrdinalIgnoreCase);
                foreach (var item in items)
                {
                    var target = Path.Combine(staging.FullName, item.Id.ToString("N"));
                    SingleEntry(entries[$"attachments/{item.Id}"]).ExtractToFile(target);
                    using var staged = File.OpenRead(target);
                    Verify(staged, item);
                    files.Add(new(item.Id, target, item.OriginalFileName, item.ContentType, item.ByteCount));
                }
            }
            // null refuses a competing first write under the same lock as ordinary saves.
            return Save(verified with { Attachments = [] }, null, files);
        }
        finally
        {
            try { staging.Delete(true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    public string PreparePreview(Attachment attachment)
    {
        var name = attachment.OriginalFileName;
        if (name is "." or ".." || name.Length == 0 || name != name.TrimEnd(' ', '.') ||
            name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
            throw new InvalidDataException("附件文件名无法在 Windows 打开。");
        using var input = File.OpenRead(AttachmentPath(attachment.Id));
        Verify(input, attachment);
        input.Position = 0;
        var preview = Path.Combine(folder, "previews", Guid.NewGuid().ToString());
        Directory.CreateDirectory(preview);
        var file = Path.Combine(preview, name);
        using var output = File.Open(file, FileMode.CreateNew);
        input.CopyTo(output);
        return file;
    }

    private static ZipArchiveEntry SingleEntry(IEnumerable<ZipArchiveEntry> entries)
    {
        var candidates = entries.Take(2).ToArray();
        return candidates.Length == 1 ? candidates[0] : throw new InvalidDataException("备份条目缺失或重复。");
    }

    private static void Verify(Stream stream, Attachment attachment)
    {
        if (stream.Length != attachment.ByteCount) throw new InvalidDataException("附件大小不符。");
        VerifyHash(stream, attachment);
    }

    private static void VerifyHash(Stream stream, Attachment attachment)
    {
        if (!Convert.ToHexString(SHA256.HashData(stream)).Equals(attachment.Sha256, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("附件校验失败。");
    }

    private static Snapshot Read(byte[] bytes)
    {
        using var stream = new MemoryStream(bytes);
        return Decode(stream);
    }

    private static Snapshot Decode(Stream stream)
    {
        using var document = JsonDocument.Parse(stream);
        if (document.RootElement.ValueKind != JsonValueKind.Object ||
            !document.RootElement.TryGetProperty("format", out _) ||
            !document.RootElement.TryGetProperty("schemaVersion", out _) ||
            !document.RootElement.TryGetProperty("datasetId", out _) ||
            !document.RootElement.TryGetProperty("snapshotId", out _) ||
            !document.RootElement.TryGetProperty("tasks", out _))
            throw new InvalidDataException("备份清单缺少必要字段。");
        var snapshot = document.RootElement.Deserialize<Snapshot>(Json) ?? throw new InvalidDataException();
        Validate(snapshot);
        return snapshot;
    }

    private static void Validate(Snapshot snapshot)
    {
        if (snapshot.Format != "yohar-life.tasks" || snapshot.SchemaVersion != 1 ||
            snapshot.DatasetId == Guid.Empty || snapshot.SnapshotId == Guid.Empty || snapshot.Tasks is null)
            throw new InvalidDataException("任务清单格式无法读取。");
        var attachments = snapshot.Attachments ?? [];
        var tags = TaskTag.BuiltIn.Concat(snapshot.Tags ?? []).ToArray();
        if (attachments.Any(item => item is null || item.Id == Guid.Empty || item.ByteCount < 0 ||
                string.IsNullOrWhiteSpace(item.OriginalFileName) || item.Sha256 is not { Length: 64 } ||
                !item.Sha256.All(Uri.IsHexDigit)) ||
            tags.Any(tag => tag is null || string.IsNullOrWhiteSpace(tag.Id) || string.IsNullOrWhiteSpace(tag.Name) ||
                !TaskTag.Colors.Contains(tag.Color)) ||
            snapshot.Tasks.Any(task => task is null || string.IsNullOrWhiteSpace(task.Title) || task.Notes is null || task.Id == Guid.Empty))
            throw new InvalidDataException("任务清单包含无法读取的条目。");
        var tagIds = tags.Select(tag => tag.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var attachmentIds = attachments.Select(attachment => attachment.Id).ToHashSet();
        if (tagIds.Count != tags.Length || attachmentIds.Count != attachments.Length ||
            snapshot.Tasks.Select(task => task.Id).Distinct().Count() != snapshot.Tasks.Length ||
            !snapshot.Tasks.All(task => (task.TagIds ?? []).All(tagIds.Contains) &&
                (task.AttachmentIds ?? []).All(attachmentIds.Contains)))
            throw new InvalidDataException("任务清单含有重复或失效的引用。");
    }

    private static void TryDelete(string path)
    {
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
