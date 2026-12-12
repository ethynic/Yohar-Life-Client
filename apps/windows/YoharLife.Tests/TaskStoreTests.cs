using System.IO.Compression;
using System.Text.Json;
using Xunit;
using YoharLife.Core;

namespace YoharLife.Tests;

public sealed class TaskStoreTests : IDisposable
{
    private readonly string folder = Directory.CreateTempSubdirectory("yohar-test-").FullName;

    [Fact]
    public void PersistsAndRecoversThePreviousValidSnapshot()
    {
        var store = new TaskStore(folder);
        var initial = store.Load().Snapshot;
        var first = store.Save(initial with { Tasks = [new() { Title = "合成任务" }] }, initial.SnapshotId);
        var second = store.Save(first with { Tasks = [first.Tasks[0] with { Title = "修改" }] }, first.SnapshotId);
        Assert.Equal(second.SnapshotId, new TaskStore(folder).Load().Snapshot.SnapshotId);
        Assert.Throws<IOException>(() => store.Save(first, first.SnapshotId));

        File.WriteAllText(Path.Combine(folder, "manifest.json"), "{invalid");
        var recovered = store.Load();
        Assert.True(recovered.Recovered);
        Assert.Equal(first.SnapshotId, recovered.Snapshot.SnapshotId);
        store.Save(recovered.Snapshot, recovered.Snapshot.SnapshotId);
        Assert.False(store.Load().Recovered);
        File.WriteAllText(Path.Combine(folder, "manifest.json"), "{}");
        Assert.Equal(first.SnapshotId, store.Load().Snapshot.SnapshotId);
    }

    [Fact]
    public void ReadsAMacV1ManifestWithOptionalArraysAndFixedCalendarDays()
    {
        var path = Path.Combine(folder, "mac.json");
        File.WriteAllText(path, """
            {
              "format": "yohar-life.tasks", "schemaVersion": 1, "scopedAssistantReceipts": [{"revision":3}],
              "datasetId": "68FF70C5-F946-4529-86EC-ABDD9A905853", "snapshotId": "12798042-6F52-4322-A8DC-69E4E539AEC2",
              "tasks": [{
                "id": "88D9026F-B51B-46E2-94ED-4C47614ACC05", "title": "合成任务", "notes": "", "revision":3, "assistantSuggestedNotes":["样例"],
                "createdAt": "2026-11-22T20:00:00Z", "updatedAt": "2026-11-22T20:00:00Z",
                "completedAt": "2026-11-22T20:00:00Z", "completedOn": "2026-11-23", "tagIds": null
              }]
            }
            """);
        var store = new TaskStore(Path.Combine(folder, "new-library"));
        var copy = store.RestoreToNewLibrary(path, TaskStore.InspectBackup(path));
        var saved = store.Save(copy with { Tasks = [..copy.Tasks, new() { Title = "其他任务" }] }, copy.SnapshotId);
        var result = store.Load().Snapshot;
        Assert.Equal(saved.SnapshotId, result.SnapshotId);
        Assert.Equal(3, result.Extensions!["scopedAssistantReceipts"][0].GetProperty("revision").GetInt32());
        var task = result.Tasks[0];
        Assert.Equal(3, task.Extensions!["revision"].GetInt32());
        Assert.Equal("样例", task.Extensions!["assistantSuggestedNotes"][0].GetString());
        Assert.Equal(new DateOnly(2026, 11, 23), task.CompletedOn);
        Assert.Null(task.TagIds);
        Assert.Equal(TimeSpan.Zero, task.CompletedAt!.Value.Offset);
    }

    [Fact]
    public void CopiesAttachmentsAndKeepsFilesNeededForUndo()
    {
        var store = new TaskStore(folder);
        var initial = store.Load().Snapshot;
        var attachment = Guid.NewGuid();
        var source = Path.Combine(folder, "example.txt");
        File.WriteAllText(source, "synthetic attachment");
        var task = new TaskItem { Title = "附件样例", AttachmentIds = [attachment] };
        var saved = store.Save(initial with { Tasks = [task] }, initial.SnapshotId,
            [new(attachment, source, "example.txt", "text/plain")]);
        File.Delete(source);
        var removed = store.Save(saved with { Tasks = [task with { AttachmentIds = [] }] }, saved.SnapshotId);
        var restored = store.Save(saved, removed.SnapshotId);
        var file = Assert.Single(restored.Attachments!);
        Assert.Equal("synthetic attachment", File.ReadAllText(store.PreparePreview(file)));
        var backup = Path.Combine(folder, "backup.zip");
        store.Export(backup, restored);
        using (var zip = ZipFile.OpenRead(backup))
        {
            Assert.NotNull(zip.GetEntry("attachments/" + attachment.ToString().ToUpperInvariant()));
            using var manifest = JsonDocument.Parse(zip.GetEntry("manifest.json")!.Open());
            var time = manifest.RootElement.GetProperty("tasks")[0].GetProperty("createdAt").GetString();
            Assert.Matches(@"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$", time!);
        }
        Assert.Equal(file.Sha256, Assert.Single(TaskStore.InspectBackup(backup).Attachments!).Sha256);
        var target = new TaskStore(Path.Combine(folder, "restore"));
        var preview = TaskStore.InspectBackup(backup);
        Assert.Throws<InvalidDataException>(() => target.RestoreToNewLibrary(backup, preview with { Tasks = [] }));
        var copy = target.RestoreToNewLibrary(backup, preview);
        Assert.Equal(copy.SnapshotId, target.Load().Snapshot.SnapshotId);
        Assert.Equal("synthetic attachment", File.ReadAllText(target.AttachmentPath(attachment)));
        Assert.Throws<IOException>(() => target.RestoreToNewLibrary(backup, preview));
        var empty = target.Save(copy with { Tasks = [] }, copy.SnapshotId);
        Assert.True(File.Exists(target.AttachmentPath(attachment)));
        target.Save(empty, empty.SnapshotId);
        Assert.False(File.Exists(target.AttachmentPath(attachment)));
        using (var zip = ZipFile.Open(backup, ZipArchiveMode.Update))
            zip.GetEntry("attachments/" + attachment.ToString().ToUpperInvariant())!.Delete();
        Assert.Throws<InvalidDataException>(() => TaskStore.InspectBackup(backup));
        Assert.Equal(restored.SnapshotId, store.Load().Snapshot.SnapshotId);
    }

    [Fact]
    public void FailingAttachmentCopyDoesNotCommitOrLeavePartialFiles()
    {
        var store = new TaskStore(folder);
        var initial = store.Load().Snapshot;
        var saved = store.Save(initial with { Tasks = [new() { Title = "原任务" }] }, initial.SnapshotId);
        var first = Guid.NewGuid();
        var missing = Guid.NewGuid();
        var source = Path.Combine(folder, "source.txt");
        File.WriteAllText(source, "fixture");
        var task = saved.Tasks[0] with { AttachmentIds = [first, missing] };
        Assert.Throws<FileNotFoundException>(() => store.Save(saved with { Tasks = [task] }, saved.SnapshotId,
            [new(first, source, "source.txt", "text/plain"), new(missing, source + ".missing", "missing.txt", "text/plain")]));
        Assert.False(File.Exists(store.AttachmentPath(first)));
        Assert.Equal(saved.SnapshotId, store.Load().Snapshot.SnapshotId);
    }

    public void Dispose() => Directory.Delete(folder, recursive: true);
}
