[English](#English)
[简体中文](#简体中文)
[Русский](#русский)

# English
## Upgrading on macOS

The bookshelf opens before the single Keychain request completes. If you decline, local reading stays available. Restart to try again. Automatic sync and scheduled local backups wait for authorization.

This build leaves earlier Keychain items and local recovery points untouched. It cannot use them. Re-enter credentials for services that used Keychain. Reconnect to the same cloud location with the original vault password. Books and notes stay in place. Manually exported backups can still be imported with their own passwords.

## Importing books
Check the [supported formats](../README.md), local file access and available storage. On Android, update the system WebView if several known-good books fail. For cloud-only books, verify the connection in [Sync](vault-storage.md).

## Narration stops after a section
Search for “Automatically play the next chapter” and enable it. Check the sleep timer. Try a short sample with the selected voice. For online speech, verify the service, key and quota. See [narration settings](ai-and-voice.md).

## How to Obtain Log Files
After **reproducing the issue**, go to Settings → More Settings → Advanced → Logs. Use the button in the top right to export a local copy. Keep the full log private. When reporting a problem, share only the relevant error message with sensitive details removed.

For some issues, you may need to first disable the "Clear logs on startup" option in the "Advanced" interface to export the log file after reproducing the issue.

# 简体中文
## Mac 启动时反复要求合并密钥

如果看到「合并本机密钥」或「继续合并」，请核对当前打开的应用版本。新版已移除该页面，启动时先显示书架。若当前会话未解锁，退出应用并重新打开即可再次授权。升级后需要重新填写原来由钥匙串保存的凭据，详见 [Mac 版升级](vault-storage.md#mac-版升级)。

## 无法导入书籍
先确认[格式受支持](../README_zh.md)、文件可在本机读取且空间充足。若多本正常文件都打不开，检查 Android 系统 WebView。云端占位书请先确认[同步设置](vault-storage.md)中的连接可用。

## 朗读在小节末停下
搜索「自动播放下一章」，确认开关已打开、定时停止未到期。若中途停止，在「朗读」中用短句试听。系统 TTS 请检查语音包，在线服务请检查密钥、网络和额度。详见[连续听书](ai-and-voice.md)。

## Android 覆盖安装失败
查看[专机安装说明](android-device.md)。检查设备授权、目标设备、原签名和版本号，保留原应用及数据。

## 如何得到日志文件
**重现问题后**，进入设置 → 更多设置 → 高级 → 日志，点击右上角按钮可将日志导出到本机。请勿公开完整日志。反馈问题时，只引用相关报错并隐去敏感信息。

部分问题可能需要先关闭“高级”界面的“启动时清空日志”选项，以便在重现问题后导出日志文件。

# Русский
## Не удаётся импортировать книги
Проверьте [формат книги](../README_RU.md), доступ к файлу и свободное место. Если на Android не открываются несколько исправных книг, обновите системный WebView.

## Как получить файлы логов
После **повторения проблемы** откройте Настройки → Дополнительные настройки → Расширенные → Логи. Кнопка в правом верхнем углу позволяет сохранить журнал на устройстве. Не публикуйте журнал целиком. Для сообщения о проблеме достаточно текста ошибки без личных данных.

Для некоторых проблем может потребоваться сначала отключить опцию "Очистка логов при запуске" в разделе "Расширенные", чтобы после повторения проблемы можно было экспортировать файл логов.
