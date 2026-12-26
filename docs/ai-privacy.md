# 新功能如何遵守 AI 隐私设置

用户在「设置 → AI 隐私」管理权限。使用方法见[数据类型、用途和图书名单](ai-and-voice.md#ai-隐私)。新增模型请求、工具、联网搜索、翻译、朗读、语音助手或文档上传前，先确认功能会读取什么、来自哪本书、发送给哪个服务。页面提示、模型提示词、用户选定模型或一次性批准工具都不能授予书库权限。

## 发送前必须检查什么

1. 在 [privacy.dart](../lib/service/ai/privacy.dart) 中声明数据类型 `AiData` 和用途 `AiExtra`。新用途默认关闭，在[隐私主界面](../lib/page/settings_page/ai_privacy_controls.dart)和「全部开启」确认页提供明确的授权说明。「全部开启」只保存确认时列出的具体权限，旧版授权不能隐式开启新用途，也不能改变图书名单或工具批准。快捷选择从现有授权推算，不单独保存模式。「仅选文」只授予选文提问和翻译的基础权限，清除其他用途。修改快捷选择时，应同时验证旧请求失效、空白名单、保存失败和过期确认。
2. 单书内容在取材时绑定原书的 `book.privacyKey`，随请求传递。切换阅读器、恢复草稿或重试时，不能借用当前打开的书的权限。受名单限制时，缺少或无法识别来源就拒绝。名单只用于本机判断，不把名单和隐私键写进提示词、日志或备份。
3. 读取前用 `privacy.require(data, bookKey: key, extra: use)` 校验必要内容。所有依赖都必须满足。可选字段只有在 `privacy.permits(...)` 通过时才能加入，搜索条件、排序、统计和缓存也要按相同范围处理。`allows` 只检查总开关，`available` 只检查是否存在可用范围，均不能用于放行单本书。
4. 在 [model_gateway.dart](../lib/service/ai/model_gateway.dart) 声明 `ReadingGrant`，用 `ReadingJob` 固定来源、授权、接收方和工具。使用 `aiGenerateStream` 时明确传入用途，联网搜索必须沿用已声明来源的请求。仅允许用户直接输入和固定测试样例走普通输入通道。禁止将书库数据、旧对话附件、工具结果或其摘要改装成普通输入、录音或试听文本。
5. 在排队、重试、工具回传和真正写出请求前复查。文字模型使用 `ModelHttpClient`。非模型通道也要在各自的网络入口检查，处理撤权时取消后续工作。被拒绝的必要数据抛出 `AiPrivacyDenied`，向用户说明受限类型并提供设置入口。不要换服务重试或在返回设置页后自动提交。已经发出的内容无法撤回。

内置提示词生成使用单独的 `AiData.promptTemplate`、`AiExtra.promptRequirements` 和 `ReadingGrant.promptTemplate`。旧版 `generatePrompt` 仅允许发送固定说明，不能授权发送用户输入。新版本需要重新勾选。点击生成时，系统消息描述任务、界面语言和必需变量，用户消息仅包含「想要的效果」中的非空要求。要求只在当前窗口保留，不附加书库数据、聊天、已保存提示词或未保存草稿。此用途不绑定图书。检查升级、拒绝发送、排队撤权和实际请求体时可运行 `flutter test test/ai_prompt_generation_test.dart`。

## 跨书查询和工具

- 把新工具的必要权限登记进 `AiPrivacy.toolRequirements`。每个数据类别对应所需的 `AiExtra`，只需基础权限时填 `null`。`toolBlocks` 列出全部缺项，供运行时拦截、设置和聊天共用。需要整库的工具还要登记到 `_global`，可选字段在 `toolScope` 追踪撤权。未登记的工具不得交给模型。
- 用 [AiBookFilter](../lib/service/ai/book_filter.dart) 在数据库搜索、排序、分页、合计和排名之前确定允许的记录。多类数据取对应权限交集。空集合表示不返回任何书，不能回退成整库查询。无法限定范围的整库操作在启用名单限制时停用。
- 阅读统计只使用与当前授权一致的快照。改变授权后丢弃旧结果，重新聚合。禁止先把全库摘要交给模型再要求模型忽略被排除的书。

## 提交前验证

运行以下测试和对应功能测试。

```sh
flutter test test/ai_privacy_boundary_test.dart test/ai_privacy_test.dart test/reading_analysis_test.dart
flutter test test/page/settings_page/ai_privacy_panel_test.dart
```

至少覆盖未勾选用途、空白名单、黑名单、来源缺失、排队时撤权、已允许的正常路径。用模拟服务断言被拒绝时发送次数为零，并核对允许请求的字段和统计范围。

[边界测试](../test/ai_privacy_boundary_test.dart) 会检查新出现的模型入口和常见网络适配器文件。发现新入口时，先核对实际发送内容、补齐拒绝测试，再更新测试中的文件清单。清单用于提醒代码审查，无法覆盖已登记文件里的所有改动、原生网络代码或所有新 SDK。运行时仍须逐次检查授权。
