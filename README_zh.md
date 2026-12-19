[English](README.md) | **简体中文** | [Türkçe](README_tr.md) | [Русский](README_RU.md)

# Anx Reader Vault

Anx Reader Vault 基于 [Anx Reader](https://github.com/Anxcye/anx-reader) 开发，支持 EPUB、MOBI、AZW3、FB2、TXT、PDF 等格式。你可以在本地管理书籍、做笔记，也可以把书库加密同步到自己的云存储。AI 和语音服务按需配置。

**当前源码版本为 1.15.0+6358**，开发分支为 `develop`。本仓库尚未发布安装包。[查看版本记录](assets/CHANGELOG.md) · [公开发布页](https://github.com/ningguy6-lang/anx-reader/releases) · [MIT 许可](LICENSE)

## 第一次使用

1. 在书架点「+」导入书籍。用「文件夹」建立多层目录，文件夹会显示书籍封面缩略图。
2. 在书架顶部搜索书籍、笔记或设置。输入 `S3` 可直接找到云存储服务，输入「字体」可进入字体管理。普通搜索在本机完成。
3. 换设备时，打开「设置 → 更多设置 → 同步」，填写相同的云存储位置和书库密码。先同步书架、封面、笔记和进度，打开书籍时再下载原书。

## 常用功能

| 想做什么 | 从哪里开始 |
| --- | --- |
| [加密同步](docs/vault-storage.md) | 选择 WebDAV、Amazon S3、兼容 S3 的服务、Cloudflare R2、Backblaze B2 或 Azure Blob。用「仅删除本地文件」释放空间。 |
| 调整阅读体验 | 导入字体，分别应用于全局阅读、单本阅读或应用界面。阅读竖排古籍时可在翻页方式中选「横向滚动」。 |
| 整理书架 | 移动书籍、管理标签，在书籍详情中更换本地封面或用 AI 生成封面。 |
| [翻译与提问](docs/ai-and-voice.md) | 选中文字后翻译或点「问这段」。开启「边读边译」后可调预译页数、前文和书内用例。 |
| [核对引文](docs/reading-evidence.md) | 从回答跳回同一版本的原文。生成章节、PDF 单页或全书报告，查看覆盖记录，导出 Markdown 和 JSON。 |
| [连续听书](docs/ai-and-voice.md) | 在「朗读」中开关「自动播放下一章」。可选系统 TTS、阿里云、微软 Azure、OpenAI、豆包 2.0、MiniMax 和 ElevenLabs。 |
| 语音输入 | 在「语音输入与助手」选择豆包或 DeepSeek。豆包提供录完转文字、实时转写和已有音频识别。 |
| 分析阅读习惯 | 在「统计 → AI 分析」编辑提示词，决定是否附上书名和进度，预览发送内容。 |
| PDF 转 EPUB | 在「更多设置」配置 Marker 或 Datalab。长按或右键 PDF，选择「更多 → 转换为 EPUB」，重排版单独入库。 |

**数据边界**　保险库加密保护同步内容。调用 AI、在线朗读、转写语音或转换 PDF 时，所选服务会收到相应的明文内容或音频，可能产生费用。[了解各功能会发送什么](docs/ai-and-voice.md)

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

[构建与验证记录](docs/local-builds.md) · [参与开发](CONTRIBUTING.md#让安读更好) · [故障排除](docs/troubleshooting.md#简体中文) · [反馈问题](https://github.com/ningguy6-lang/anx-reader/issues)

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
