[English](README.md) | **简体中文** | [Türkçe](README_tr.md) | [Русский](README_RU.md)

# Anx Reader Vault

Anx Reader Vault 基于 [Anx Reader](https://github.com/Anxcye/anx-reader) 开发，支持 EPUB、MOBI、AZW3、FB2、TXT、PDF 等格式。你可以在本地管理书籍、做笔记，也可以把书库加密同步到自己的云存储。AI 和语音服务按需配置。

## [测试版 6360 下载](https://github.com/ningguy6-lang/anx-reader/releases/tag/vault-1.15.0-6360)

**1.15.0+6360**　新增中文正文排版、脚注上标、仿真翻页与覆盖翻页，简化 AI 设置和隐私选项。

| 平台 | 安装包 |
| --- | --- |
| Android | [通用 APK（已签名）](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Android.apk) |
| Windows x64 | [安装版 EXE](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Windows-x64-Setup.exe) · [便携版 ZIP](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Windows-x64.zip)（未签名） |
| macOS（Apple 芯片和 Intel） | [磁盘映像 DMG](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-macOS.dmg)（未经 Apple 公证） |
| Linux x86_64 | [AppImage](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Linux-x86_64.AppImage) · [tar.gz](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Linux-x86_64.tar.gz) |
| iOS 15.2 及以上 | [未签名 IPA](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-iOS-unsigned.ipa)（需自行签名） |

[安装与升级说明](https://github.com/ningguy6-lang/anx-reader/releases/tag/vault-1.15.0-6360) · [SHA-256 校验值](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/SHA256SUMS.txt) · [版本记录](assets/CHANGELOG.md) · [MIT 许可](LICENSE)

> **Mac 测试版升级提醒**　已有云端书库请沿用原书库密码。当前钥匙串版本的自动备份可在验证后接入主密码。更早测试版使用的独立钥匙串和旧备份目录将保留在原处，需要时请先在对应版本恢复并导出。[升级说明](docs/vault-storage.md#mac-版升级)

## 第一次使用

1. 在书架点「+」导入书籍。用「文件夹」建立多层目录，文件夹会显示书籍封面缩略图。
2. 在书架顶部搜索书籍、笔记或设置。输入 `S3` 可直接找到云存储服务，输入「字体」可进入字体管理。普通搜索在本机完成。
3. 换设备时，打开「设置 → 更多设置 → 同步」，填写相同的云存储位置和书库密码。先同步书架、封面、笔记和进度，打开书籍时再下载原书。

## 常用功能

| 想做什么 | 从哪里开始 |
| --- | --- |
| [书库主密码](docs/vault-storage.md#一个密码管理书库) | 在「同步」中用一个主密码管理本地加密、云端同步和加密备份。「本地书库加密」与「在此设备上记住密码」默认关闭，可分别开启。 |
| [加密同步](docs/vault-storage.md) | 选择 WebDAV、Amazon S3、兼容 S3 的服务、Cloudflare R2、Backblaze B2 或 Azure Blob。用「仅删除本地文件」释放空间。 |
| [本地备份](docs/vault-storage.md#本地导出和导入) | 在「同步 → 本地备份」导出普通 ZIP 或加密备份。导入时可合并，或二次确认后覆盖本机书库。 |
| [从原版迁移](docs/vault-storage.md#导入原版-anx-reader-云端数据) | 在「同步」读取原版 WebDAV 书架，选择书籍、笔记和进度合并到本机。原网盘内容保持不变。 |
| [自动备份](docs/vault-storage.md#备份时间) | 分别设置云端同步和本地备份的时间。可在翻页后立即执行、延迟几分钟，或在打开和关闭书籍时检查。 |
| [找回误删内容](docs/vault-storage.md#云端版本历史) | 在「云端版本历史」按时间或次数保留版本，预览后勾选要补回的书和笔记。 |
| 调整阅读体验 | 导入字体，分别应用于全局阅读、单本阅读或应用界面。阅读竖排古籍时可在翻页方式中选「横向滚动」。 |
| 整理书架 | 移动书籍、管理标签，在书籍详情中更换本地封面或用 AI 生成封面。 |
| [AI 隐私](docs/ai-and-voice.md#ai-隐私) | 在「设置 → AI 隐私」按数据类型、用途和图书白名单或黑名单管理共享。权限默认关闭，仅在本机生效。开发新功能请先读[隐私接入规则](docs/ai-privacy.md)。 |
| [翻译与提问](docs/ai-and-voice.md) | 选中文字后翻译或点「问这段」。开启「边读边译」后可调预译页数、前文和书内用例。 |
| [核对引文](docs/reading-evidence.md) | 从回答跳回同一版本的原文。生成章节、PDF 单页或全书报告，查看覆盖记录，导出 Markdown 和 JSON。 |
| [连续听书](docs/ai-and-voice.md) | 支持熄屏听书、分角色朗读、定时关闭（1–120 分钟）和自动续章。可选系统 TTS、阿里云、微软 Azure、OpenAI、豆包 2.0、MiniMax 和 ElevenLabs。可让已配置的文字模型识别人物、生成声音提示。 |
| 语音输入 | 在「语音输入与助手」选择豆包或 DeepSeek。豆包提供录完转文字、实时转写和已有音频识别。 |
| [聊天与生图](docs/ai-and-voice.md) | 按模型设置思考强度和默认工具权限。联网搜索单独开启。可在 AI 设置中指定默认生图模型，生成封面前调整尺寸、画质和格式。 |
| [阅读统计](docs/reading-statistics.md) | 按周、月、年或全部记录查看阅读和标注趋势。设置每日目标，比较阅读习惯，按图书、作者和分组查看时间分布。原有卡片保留在「自选卡片」。 |
| 管理阅读时长 | 在统计页核对书籍和日期范围后删除记录。误删后可在 7 天内从「最近删除」撤销。 |
| 分析阅读习惯 | 在「统计 → AI 分析」编辑提示词，决定是否附上书名和进度，预览发送内容。 |
| PDF 转 EPUB | 在「更多设置」配置 Marker 或 Datalab。长按或右键 PDF，选择「更多 → 转换为 EPUB」，重排版单独入库。 |

**数据边界**　同步内容始终加密。开启本地加密后，应用内的原书、封面和书库数据库也会加密。调用 AI、在线朗读、转写语音或转换 PDF 时，所选服务会收到相应的明文内容或音频，可能产生费用。[了解各功能会发送什么](docs/ai-and-voice.md)

## 构建与安装

使用 [Flutter 3.50.3](.fvmrc) 和随附的 Dart 3.14.3。从仓库根目录运行以下命令进行开发调试。

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
dart run build_runner build
flutter run
```

已配置本机签名时，可使用以下命令更新应用。两个平台使用同一应用标识 `com.anxcye.anxReader.vaultNative`，各自使用不同的签名身份。

| 平台 | 编译并覆盖安装 | 操作说明 |
| --- | --- | --- |
| Android | `./release_build.sh android -d` | [专机配置与签名](docs/android-device.md)。脚本包含代码生成。去掉 `-d` 只构建 ARM64 APK。 |
| macOS | `./release_build.sh macos -d` | [本机签名和安装](docs/local-builds.md)。首次先生成代码，覆盖前退出应用。 |

[阅读体验与自动化验收](docs/ergonomics-implementation.md) · [构建与验证记录](docs/local-builds.md) · [参与开发](CONTRIBUTING.md#让安读更好) · [故障排除](docs/troubleshooting.md#简体中文) · [反馈问题](https://github.com/ningguy6-lang/anx-reader/issues)

<details>
<summary>早期界面截图</summary>

| ![](./docs/images/zh/wide1.png) | ![](./docs/images/zh/wide2.png) |
| :--------------------------: | :--------------------------: |
| ![](./docs/images/zh/wide3.png) | ![](./docs/images/zh/wide4.png) |
| ![](./docs/images/zh/wide5.png) | ![](./docs/images/zh/wide6.png) |
| ![](./docs/images/zh/wide7.png) | ![](./docs/images/zh/wide8.png) |


| ![](./docs/images/zh/mobile1.png) | ![](./docs/images/zh/mobile2.png) | ![](./docs/images/zh/mobile3.png) |
| :----------------------------: | :----------------------------: | :----------------------------: |
| ![](./docs/images/zh/mobile4.png) | ![](./docs/images/zh/mobile5.png) | ![](./docs/images/zh/mobile6.png) |
| ![](./docs/images/zh/mobile7.png) | ![](./docs/images/zh/mobile8.png) | ![](./docs/images/zh/mobile9.png) |

</details>
