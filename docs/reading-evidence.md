# 阅读引文与报告的验证方法

在阅读界面选取原书文字，点“问这段”可以把选文追加到草稿。发送前保留需要引用的原文。回答下的“回到原文”会核对文件版本和引文，必须先打开同一版本。重新打包也可能改变原书摘要。字号、窗口宽度和分栏变化不会改变文件摘要。

阅读工具栏中的“原文与证据报告”按当前 EPUB 阅读顺序中的一节、当前 PDF 一页或全书取材。选定接收方后，授权发送的每个片段最多约 6,000 个 UTF-16 代码单元，可选择最多 8、40 或 200 次请求。一次请求中可包含多个引文。私人注释须单独勾选，只在本机按位置附入报告。已开启保险库同步时，报告、引文和附入的注释随保险库加密同步。手动导出的 Markdown 和 JSON 是明文。

“所选范围已核对”表示连续的源范围均有可定位的原文引文。模型给出的分类和结论仍需读者判断。没有文字层、原文不匹配、重复引文无法唯一定位、超出预算或请求失败时，检查“覆盖记录”。图像页没有自动 OCR。

## 定位文件

- `version` 是完整原书文件的 SHA-256。相同书名、作者、文字和位置不保证版本相同。
- `order` 按 Foliate 的阅读顺序列出从 0 开始的节索引。PDF 的 `page` 从 1 开始。
- `ledger` 记录每节每次处理的半开区间 `[start, end)`、总长度 `total` 和未覆盖原因 `reason`。偏移按源文档有效文本节点的 UTF-16 长度计算，早于空白折叠。
- `items[].quote` 保存核对所用的原文和定位。使用 `focusCfi` 跳到片段内部的唯一短引文，未指定时使用 `cfi`。报告的 `digest` 校验包含该引文的规范空白文本片段。
- `kind` 的取值为 `claim`（作者主张）、`evidence`（证据）、`counterexample`（反例）、`inference`（AI 推断）和 `note`（用户授权附入的私人注释）。

## 离线复测

使用项目的 Flutter 环境和本机无界面浏览器。将 `CHROME_PATH` 设为支持无界面运行的浏览器可执行文件。下列命令从仓库根目录运行，使用合成文件和模拟模型。运行浏览器测试时请确认没有跳过用例。

```sh
mkdir -p .fvm
ANX_READING_FIXTURES=1 flutter test --no-pub test/reading_session_test.dart
ANX_READING_FIXTURES=1 node --test test/reading_source.test.mjs test/reader_search.test.mjs
ANX_REPLAY_RANGES=1 flutter test --no-pub test/reading_session_test.dart
flutter test --no-pub test/ai_delivery_test.dart test/shelf_commands_test.dart test/import_session_test.dart test/vault_test.dart
```

生成的文件都在 `.fvm/`。`edition-a.epub` 和 `edition-b.epub` 同题同作者，第二节内容和位置相同，校验时必须拒绝错版。`mixed.pdf` 含普通文字、使用 CMap 的中文、图像页和末页专用标记。`evidence-a`、`evidence-b` 和 `evidence-mixed` 各有一份 Markdown 和一份 JSON。图像页应显示 `noTextLayer`，第 4 页仍应有引文。
