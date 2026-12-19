[English](README.md) | **简体中文** | [Türkçe](README_tr.md)

<p align="center">
  <img src="./docs/images/Anx-logo.jpg" alt="Anx-logo" width="100" />
</p>
<h1 align="center">Anx Reader - 让阅读更专注</h1>

[GitHub](https://github.com/ningguy6-lang/anx-reader) · [MIT](./LICENSE)


Anx Reader，一款为热爱阅读的你精心打造的电子书阅读器。集成多种 AI 能力，支持丰富的电子书格式，让阅读更智能、更专注。现代化界面设计，只为提供纯粹的阅读体验。


![](./docs/images/main.jpg)


| 功能模块 | 详细说明 | 状态 |
| --- | --- | --- |
| 多种格式 | EPUB/MOBI/AZW3/FB2/TXT/PDF 已支持 | ✅ |
| [多端加密同步](./docs/vault-storage.md) | 可选 WebDAV、Amazon S3、兼容 S3 的服务、Cloudflare R2、Backblaze B2 和 Azure Blob<br>先同步书架、封面、笔记和进度，打开书籍时下载原书 | ✅ |
| AI 助理 | 按阅读进度与风格整理书架<br>生成思维导图辅助理解<br>AI 词典与即时翻译<br>提供观点分析与内容总结 | ✅ |
| 自定义阅读体验 | 调整字间距、段间距、行间距与边距<br>自定义字体大小、样式与字重<br>配置阅读配色、背景图片<br>设置对齐方式与自定义样式 | ✅ |
| 记录笔记 | 多配色与样式选择<br>按时间、章节排序并可按颜色筛选<br>导出 TXT/Markdown/CSV 等多种格式<br>一键生成美观卡片便于分享 | ✅ |
| 阅读统计 | 记录阅读时长<br>按年/月/周/日维度查看<br>阅读热力图呈现习惯变化 | ✅ |
| 其他 | 听书功能：支持多模型、语速、音色与定时<br>书籍全文翻译：原文、译文对照阅读<br>节省空间：云端上传节省本地存储，随用随下<br>简繁转换：中文简繁体一键转换 | ✅ |
| OPDS 书源 | 支持 OPDS 书源，支持自定义添加  |  🛠️  |

已发布的版本可前往 [GitHub Releases](https://github.com/ningguy6-lang/anx-reader/releases) 下载。

### 我遇到了问题，怎么办？
查看[故障排除](./docs/troubleshooting.md#简体中文)

在 [GitHub Issues](https://github.com/ningguy6-lang/anx-reader/issues) 搜索已有问题或提交反馈。

### 截图
| ![](./docs/images/zh/wide1.png) | ![](./docs/images/zh/wide2.png) |
| :--------------------------: | :--------------------------: |
| ![](./docs/images/zh/wide3.png) | ![](./docs/images/zh/wide4.png) |
| ![](./docs/images/zh/wide5.png) | ![](./docs/images/zh/wide6.png) |
| ![](./docs/images/zh/wide7.png) | ![](./docs/images/zh/wide8.png) |


| ![](./docs/images/zh/mobile1.png) | ![](./docs/images/zh/mobile2.png) | ![](./docs/images/zh/mobile3.png) |
| :----------------------------: | :----------------------------: | :----------------------------: |
| ![](./docs/images/zh/mobile4.png) | ![](./docs/images/zh/mobile5.png) | ![](./docs/images/zh/mobile6.png) |
| ![](./docs/images/zh/mobile7.png) | ![](./docs/images/zh/mobile8.png) | ![](./docs/images/zh/mobile9.png) |

## 构建
希望从源码构建安读？请参考以下步骤：
- 安装 [Flutter 3.50.3](https://docs.flutter.dev/install/archive)，自带 Dart 3.14.3。
- 克隆并进入项目目录。
- 运行 `flutter pub get` 。
- 运行 `flutter gen-l10n` 生成多语言文件。
- 运行 `dart run build_runner build` 生成 Riverpod 代码。
- 运行 `flutter run` 启动应用。

macOS 构建需要完整的 Xcode。首次构建时，sodium 的原生构建钩子会编译 libsodium。

Android 专机完成[本机签名配置](./docs/android-device.md)后，运行 `./release_build.sh android -d` 即可编译并覆盖安装 Anx Reader Vault。去掉 `-d` 可以只生成 ARM64 安装包。
