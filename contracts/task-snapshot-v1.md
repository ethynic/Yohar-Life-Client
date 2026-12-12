# 待办快照 v1

Mac Swift 实现和 Windows C# 实现共同使用 UTF-8 `manifest.json`。格式标识为 `yohar-life.tasks`，`schemaVersion` 为 `1`。

| 字段 | 格式 |
| --- | --- |
| `datasetId`、`snapshotId` | UUID。保存保留数据集 ID，更新快照 ID。 |
| `tasks[]` | `id`、`title`、`notes`、`createdAt`、`updatedAt`。可选 `tagIds`、`attachmentIds`、`dueOn`、`plannedOn`、`reminderAt`、`completedAt`、`completedOn`。 |
| `tags[]` | 自定义标签的 `id`、`name`、`color`。颜色值 `orange`、`red`、`blue`、`green`、`purple`、`pink`。内置标签引用 `builtin:important`、`builtin:urgent`。 |
| `attachments[]` | `id`、`originalFileName`、`contentType`、`byteCount`、`sha256`。内容类型由来源平台填写，附件预览按文件名交给本机。 |

日历日期使用 `YYYY-MM-DD`，时间戳采用 ISO 8601。导出使用 UTC 秒精度，与 Mac v1 编码一致。完成日期另存，用于跨时区后的历史分组。读取允许缺省或 `null` 的可选数组。

含附件时使用 ZIP，根目录包含 `manifest.json` 和 `attachments/<UUID>`。导出采用大写附件 UUID 文件名，对应 Swift 的 `uuidString`。检查版本、实体关系、附件字节数和 SHA-256。无附件可单独导出清单。
