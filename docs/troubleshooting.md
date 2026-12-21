[English](#English)
[简体中文](#简体中文)
[Русский](#русский)

# English
## Upgrading on macOS

If local encryption is off, the bookshelf opens immediately. If it is on, unlock the library before reading. Declining the single Keychain request still lets you unlock with the library password and use offline backups. Restart to try system authorization again.

Reconnect to the same cloud location with the original library password. Recovery points using the current Keychain item are verified and linked on first use. Older test builds may use a separate Keychain item and history folder. Use the matching build to restore and export those backups before upgrading. Portable archives still accept their original passwords.

## Importing books
Check the [supported formats](../README.md), local file access and available storage. On Android, update the system WebView if several known-good books fail. For cloud-only books, verify the connection in [Sync](vault-storage.md).

## Narration stops after a section
Search for “Automatically play the next chapter” and enable it. Check the sleep timer. Try a short sample with the selected voice. For online speech, verify the service, key and quota. See [narration settings](ai-and-voice.md).

## How to Obtain Log Files
After **reproducing the issue**, go to Settings → More Settings → Advanced → Logs. Use the button in the top right to export a local copy. Keep the full log private. When reporting a problem, share only the relevant error message with sensitive details removed.

For some issues, you may need to first disable the "Clear logs on startup" option in the "Advanced" interface to export the log file after reproducing the issue.

# 简体中文
## Mac 启动时反复要求合并密钥

如果看到「合并本机密钥」或「继续合并」，请核对当前打开的应用版本。新版已移除该页面。开启本地书库加密后，启动时先解锁书库，拒绝钥匙串授权时可用主密码离线解锁。完全退出再打开可以重新授权，详见 [Mac 版升级](vault-storage.md#mac-版升级)。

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
