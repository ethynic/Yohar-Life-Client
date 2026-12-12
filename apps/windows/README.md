# Yohar Life for Windows

使用 C#、.NET 10 LTS 和 WinUI 3。[数据格式](../../contracts/task-snapshot-v1.md)

## 启动与测试

在仓库根目录用 PowerShell 执行。需要 .NET 10 SDK。制作 MSIX 另需 Windows SDK。

~~~powershell
powershell -NoProfile -File apps/windows/start-debug.ps1
dotnet test apps/windows/YoharLife.Tests/YoharLife.Tests.csproj
~~~

启动脚本轮换两个调试输出目录。构建成功后先请求旧调试窗口正常退出，确认退出再打开新版。旧窗口有待处理草稿时按应用提示操作。可用 `-DotNet` 指定 .NET 10 的 `dotnet.exe` 并用 `-DataDirectory` 指定独立验收数据目录。默认数据目录为 `%LOCALAPPDATA%\Yohar Life`。直接运行测试遇到 .NET 工作负载初始化异常时可加 `-p:MSBuildEnableWorkloadResolver=false`。

Today 可以离线整理输入并打开草稿。使用 DeepSeek 或智谱时，在「设置 → 模型」选服务商，点击「添加密钥」，保存后单独确认「设为默认」。测试连接使用合成示例待办。Windows 语音识别使用系统的麦克风和语音权限。

## 制作 MSIX

~~~powershell
powershell -NoProfile -File apps/windows/packaging/build-msix.ps1 -Architecture x64
powershell -NoProfile -File apps/windows/packaging/build-msix.ps1 -Architecture arm64
~~~

默认输出到 `artifacts/windows`。脚本保留自包含发布目录，方便直接运行其中的 `YoharLife.exe`。正式安装包通过 `-CertificateThumbprint` 选择当前用户证书库中的证书，`-Publisher` 填写对应的证书主题。需要 App Installer 时提供 `-InstallerUri` 与 `-PackageUri`，两者都用 HTTPS。「关于 → 检查新版本」读取 Windows App Installer 的回执。 [Microsoft App Installer](https://learn.microsoft.com/windows/msix/app-installer/app-installer-file-overview)

普通开发版在应用运行时发送提醒。MSIX 版把未来的提醒交给 Windows 调度，并读回接收结果。
