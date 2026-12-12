# Yohar Life

周五要交方案，周三想先问一下报价。可要是把截止日期改到周三，过两天再看，就记不清到底哪天交了。

Yohar Life 把这两个日期分开了。**周五交，今天先做**。从清单里选一件事加入今天，原来的截止日留着。今天顾不上，移出去就行。

## 先试一件小事

1. 新建一条「交方案」，把截止日期设在后天。
2. 在清单里把它加入今天，再打开详情看看日期。
3. 完成后，在设置里的「已完成任务」看看这周做了什么。

能手写就直接写。遇到不知道怎么开始的事，也可以配上自己的 DeepSeek 或智谱密钥，问问助理。Mac 和 iPhone 支持单独聊一条任务。模型按服务商的规则计费。

## 现在能用哪一版？

| 设备 | 当前情况 |
| --- | --- |
| Mac | 支持 macOS 14 及以上，准备通过官网直接下载。首批安装包仍在测试 |
| Windows | 已有 WinUI 3 开发版，优先验证 Windows 11 x64。普通开发版关掉程序后无法提醒 |
| iPhone | 和 Mac 一起开发，暂未上架 App Store。当前工程要求 iOS 26.5 及以上 |
| Android | 还在规划，暂时没有安装包 |

目前可以从下面的源码构建。官网地址为 [life.yohar.ai](https://life.yohar.ai)，开放下载后会在那里列出版本和校验值。

## 钱和数据

- 本地功能和效率工具都免费，没有单独的效率包。愿意支持开发的话，以后可以在官网请我喝杯咖啡。
- 不用登录。任务、标签和附件保存在当前设备上。几台设备之间暂时不会同步。重装或换电脑前请先保留数据副本。
- 手动记事不需要模型。使用云端助理时，服务商会收到你发送的内容和日期参考。在 Apple 设备允许讨论已有任务后，还会发送标题、截止日和最近的对话，可以单独选择是否带上备注。别把密钥或私人资料放进反馈截图里。
- 免费客户端按 [Apache-2.0](LICENSE) 开源。未来的同步等服务端代码不在开源范围内。依赖和品牌说明见 [NOTICE](NOTICE)。

## 自己构建

- Mac 用 Xcode 打开 [Mac 工程](apps/macos/YoharLife.xcodeproj)，选择 YoharLife 和 My Mac。第一次构建需要下载 Sparkle。工作区检查可运行 `bash apps/macos/Tests/run-workspace-checks.sh`。
- iPhone 用 Xcode 打开 [iOS 工程](apps/ios/YoharLife.xcodeproj)，先选符合要求的模拟器。真机签名和天气权限需单独配置。两端均使用仓库里的共享代码，建议完整克隆。
- Windows 在 Windows 11 上安装 .NET 10 SDK，按 [Windows 启动说明](apps/windows/README.md) 运行。任务文件格式见 [快照说明](contracts/task-snapshot-v1.md)。

欢迎在 [Issues](https://github.com/ethynic/Yohar-Life-Client/issues) 留下你遇到的问题。写上系统版本、点了哪里、原本希望发生什么就够了。涉及私人信息时，请换成虚构的例子。
