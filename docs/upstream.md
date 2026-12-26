# Vault 上游同步记录

## Anx Reader 1.15.0-beta.11

本次从 Vault `0f802048` 开始，逐项核对 [Anxcye/anx-reader 从 alpha.35 到 beta.11 的变更](https://github.com/Anxcye/anx-reader/compare/0c7fc1ad...2fce3435)。上游截止提交为 `2fce3435a2b883e3547f0aeb26999c6318f62058`。三批分别移植，Git 历史没有把全部上游提交标为已合入。下一次可用 `git log --oneline 2fce3435..upstream/develop` 检查新提交。

| 批次 | 采用的上游改动 | Vault 的适配 |
| --- | --- | --- |
| 1 | PDF 书签容错、大目录索引、无动画滑动定位、电量查询、Windows 关闭和存储迁移、数据库连接生命周期 | 保留 PDF 分段读取和本地字库。迁移在启动时校验，受保护的书库先解锁，原目录保留。设备路径和待迁移任务不随备份传播。 |
| 2 | 仿真与覆盖翻页、双栏跨章、选区稳定、自定义标注色 | 保留竖排横向滚动、原书定位、朗读、翻译、笔记草稿和原阅读窗口校验。旧标注颜色仍可筛选。 |
| 3 | 书架、笔记、阅读面板、设置和对话控件，玻璃样式与动效、圆角、图标线宽 | 复用 [上游组件](../packages/anx_reader_ui/README.md)，保留自定义字体、墨水屏、纯黑模式、设置搜索、七种朗读服务、[AI 隐私](ai-privacy.md)和[加密同步](vault-storage.md)。 |

上游整库 WebDAV 快照替换流程与 Vault 的加密同步格式不同，暂未引入。HarmonyOS、上游发布和签名流程、开发预览应用、新增越南语和波斯语也留待单独评估。保留 Vault 的 Flutter 版本和应用标识。

## 复测

按 [构建说明](../README_zh.md#构建与安装) 还原依赖并生成代码。在仓库根目录运行以下命令。首轮生成测试样书，无界面浏览器回写页内定位数据，最后一轮复用这些数据并启用本机 HTTPS 测试。需要本机有 Chrome 和 OpenSSL，Chrome 路径可通过 `CHROME_PATH` 指定。检查 Node 测试摘要里的跳过数，找不到浏览器时相关测试会跳过。

```sh
mkdir -p .fvm
ANX_READING_FIXTURES=1 ANX_TEST_CONVERT_EPUB=1 flutter test --no-pub test/reading_session_test.dart test/pdf_conversion_test.dart
node --test assets/foliate-js/test/*.test.mjs
ANX_TEST_BUNDLE=1 ANX_READING_FIXTURES=1 ANX_TEST_CONVERT_EPUB=1 node --test --test-concurrency=2 test/*.test.mjs
ANX_REPLAY_RANGES=1 ANX_TEST_CONVERT_EPUB=1 ANX_TEST_HTTPS=1 flutter test --no-pub --concurrency=4
```

Windows 迁移测试在临时书库中运行。原生窗口退出、多进程文件锁和移动磁盘仍需在 Windows 上验证。
