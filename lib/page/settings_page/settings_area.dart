import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/advanced.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/page/settings_page/appearance.dart';
import 'package:anx_reader/page/settings_page/conversion.dart';
import 'package:anx_reader/page/settings_page/narrate.dart';
import 'package:anx_reader/page/settings_page/reading.dart';
import 'package:anx_reader/page/settings_page/storage.dart';
import 'package:anx_reader/page/settings_page/sync.dart';
import 'package:anx_reader/page/settings_page/translate.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:flutter/material.dart';
import 'package:iconsx_plus/iconsx_plus.dart';

/// Both the settings menu and search open these same pages. Subtitles can
/// include local values and are deliberately kept out of the search index.
enum SettingsArea {
  appearance(Icons.color_lens_outlined, AppearanceSetting()),
  reading(Icons.book_rounded, ReadingSettings()),
  sync(Icons.sync_outlined, SyncSetting()),
  conversion(Icons.picture_as_pdf_outlined, ConversionSettings()),
  narrate(EvaIcons.headphones, NarrateSettings()),
  translate(Icons.translate_outlined, TranslateSetting()),
  ai(Icons.auto_awesome, AISettings()),
  privacy(Icons.lock_outline, AiPrivacySettings()),
  voice(Icons.mic_none_rounded, VoiceSettings()),
  storage(Icons.storage_outlined, StorageSettings()),
  advanced(Icons.shield_outlined, AdvancedSetting());

  const SettingsArea(this.icon, this.page);
  final IconData icon;
  final Widget page;

  static Iterable<SettingsArea> get available => values.where(
    (area) => EnvVar.enableAIFeature || area != ai && area != voice,
  );

  String title(L10n l) => switch (this) {
    appearance => l.settingsAppearance,
    reading => l.settingsReading,
    sync => l.settingsSync,
    conversion => l.convertArea,
    narrate => l.settingsNarrate,
    translate => l.settingsTranslate,
    ai => l.settingsAi,
    privacy => l.privacyTitle,
    voice => l.voiceSettingsArea,
    storage => l.storage,
    advanced => l.settingsAdvanced,
  };

  List<String> subtitles(L10n l) => switch (this) {
    appearance => [
      l.settingsAppearanceTheme,
      l.settingsAppearanceDisplay,
      l.manageReaderFonts,
      l.settingsBookshelfCover,
    ],
    reading => [
      l.readingPageReading,
      l.manageReaderFonts,
      l.readingPageStyle,
      l.readingPageOther,
    ],
    sync => [
      VaultSession.device.account?.backend.label ?? 'WebDAV / S3 / Azure',
      l.localeName.startsWith('zh') ? '书库主密码' : l.syncVaultName,
      l.backupLocalName,
    ],
    conversion => ["转换服务", "上传提醒"],
    narrate => [l.settingsNarrateVoice, l.settingsNarrateVoiceModel],
    translate => [l.settingsTranslate],
    ai => [l.settingsAiServices, l.settingsAiPrompt],
    privacy => AiData.values.map(l.dataLabel).toList(),
    voice => [
      if (VoiceSettings.shortcutLabel case final String shortcut) ...[
        "悬浮麦克风",
        "快捷键 $shortcut",
      ] else ...[
        "豆包",
        "DeepSeek",
        "全局语音助手",
      ],
    ],
    storage => [l.storageInfo, l.storageDataFileDetails],
    advanced => [
      l.chapterSplitting,
      l.settingsAdvancedLog,
      l.duplicateFile,
      l.settingsAdvancedJavascript,
      l.settingsAdvancedNetwork,
    ],
  };
}
