import 'dart:convert';
import 'dart:core';

import 'package:anx_reader/constants/note_annotations.dart';
import 'package:anx_reader_ui/anx_ui.dart' show AnxIconStrokeTheme;
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/models/ai_provider.dart'
    show AiProvider, isCustomAiProfile;
import 'package:crypto/crypto.dart' show sha256;
import 'package:anx_reader/enums/bgimg_alignment.dart';
import 'package:anx_reader/enums/bgimg_type.dart';
import 'package:anx_reader/enums/convert_chinese_mode.dart';
import 'package:anx_reader/enums/excerpt_share_template.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/enums/reading_info.dart';
import 'package:anx_reader/enums/sort_field.dart';
import 'package:anx_reader/enums/sort_order.dart';
import 'package:anx_reader/enums/translation_mode.dart';
import 'package:anx_reader/enums/writing_mode.dart';
import 'package:anx_reader/enums/text_alignment.dart';
import 'package:anx_reader/enums/ai_panel_position.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/search_display_mode.dart';
import 'package:anx_reader/service/search/search_engine.dart';
import 'package:anx_reader/enums/bgimg_fit.dart';
import 'package:anx_reader/enums/code_highlight_theme.dart';

import 'package:flutter/material.dart';
import 'package:anx_reader/models/bgimg.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/models/chapter_split_presets.dart';
import 'package:anx_reader/models/chapter_split_rule.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/service/font.dart';
import 'package:anx_reader/models/book_notes_state.dart';
import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/models/reading_info.dart';
import 'package:anx_reader/models/reading_rules.dart';
import 'package:anx_reader/models/user_prompt.dart';
import 'package:anx_reader/widgets/statistic/dashboard_tiles/dashboard_tile_registry.dart';
import 'package:anx_reader/models/window_info.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/voice/shortcut.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/get_current_language_code.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'appearance_preferences.dart';
part 'voice_preferences.dart';
part 'ai_preferences.dart';
part 'backup_preferences.dart';

const String prefsBackupVersionKey = '__prefsBackupVersion';
const int prefsBackupSchemaVersion = 1;
const String _prefsBackupEntryTypeKey = 'type';
const String _prefsBackupEntryValueKey = 'value';

const _analysisReminderKey = 'readingAnalysisApprovedScope';
const _toolApprovalsKey = 'chatToolApprovals';
const _aiPrivacyKey = 'aiPrivacy';
const _ttsRoleModesKey = 'ttsRoleModes';
const _deviceOnlyPrefs = {
  'customStoragePath',
  'pendingStorageMigration',
  _ttsRoleModesKey,
  _aiPrivacyKey,
  _toolApprovalsKey,
  _analysisReminderKey,
};
const Set<String> _prefsImportSkipKeys = {
  ..._deviceOnlyPrefs,
  'iapPurchaseStatus',
  'iapLastCheckTime',
};

abstract class _PreferencesBase extends ChangeNotifier {
  late SharedPreferences prefs;
  Future<bool> _storeText(String key, String? text) async {
    try {
      if (await (text == null
          ? prefs.remove(key)
          : prefs.setString(key, text))) {
        notifyListeners();
        return true;
      }
    } catch (_) {}
    try {
      await prefs.reload();
    } catch (_) {}
    return false;
  }
}

class Prefs extends _PreferencesBase
    with
        _AppearancePreferences,
        _VoicePreferences,
        _AiPreferences,
        _BackupPreferences {
  static final Prefs _instance = Prefs._internal();

  factory Prefs() {
    return _instance;
  }

  Prefs._internal();
  Future<void>? _initializing;

  static const String _chapterSplitSelectedRuleKey =
      'chapterSplitSelectedRuleId';
  static const String _chapterSplitCustomRulesKey = 'chapterSplitCustomRules';
  static const String _statisticsDashboardTilesKey = 'statisticsDashboardTiles';

  Future<void> initPrefs() => _initializing ??= _initialize().whenComplete(() {
    _initializing = null;
  });
  Future<void> _initialize() async {
    prefs = await SharedPreferences.getInstance();
    _aiPrivacy = AiPrivacy.fromPreference(prefs.get(_aiPrivacyKey));
    saveBeginDate();
    notifyListeners();
  }

  void saveBeginDate() {
    String? beginDate = prefs.getString('beginDate');
    if (beginDate == null) {
      prefs.setString('beginDate', DateTime.now().toIso8601String());
    }
  }

  DateTime? get beginDate {
    String? beginDateStr = prefs.getString('beginDate');
    if (beginDateStr == null) return null;
    return DateTime.parse(beginDateStr);
  }

  // Sync protocol selection
  bool get askBeforeRemovingLocalBook =>
      prefs.getBool('askBeforeRemovingLocalBook') ?? true;

  Future<void> setAskBeforeRemovingLocalBook(bool value) async {
    await prefs.setBool('askBeforeRemovingLocalBook', value);
    notifyListeners();
  }

  void saveClearLogWhenStart(bool status) {
    prefs.setBool('clearLogWhenStart', status);
    notifyListeners();
  }

  bool get reduceVibrationFeedback {
    return prefs.getBool('reduceVibrationFeedback') ?? false;
  }

  set reduceVibrationFeedback(bool value) {
    prefs.setBool('reduceVibrationFeedback', value);
    notifyListeners();
  }

  bool get developerOptionsEnabled {
    return prefs.getBool("developerOptionsEnabled") ?? false;
  }

  set developerOptionsEnabled(bool value) {
    prefs.setBool("developerOptionsEnabled", value);
    notifyListeners();
  }

  // A personal reference for local charts. Changing it never edits history.
  int get readingGoalMinutes {
    final raw = prefs.get('readingGoalMinutes');
    return raw is int && raw >= 0 && raw <= 1440 ? raw : 0;
  }

  Future<bool> saveReadingGoal(int minutes) async {
    if (minutes < 0 || minutes > 1440) return false;
    try {
      if (await prefs.setInt('readingGoalMinutes', minutes)) {
        notifyListeners();
        return true;
      }
    } catch (_) {}
    try {
      await prefs.reload();
    } catch (_) {}
    return false;
  }

  List<StatisticsDashboardTileType> get statisticsDashboardTiles {
    final stored = prefs.getStringList(_statisticsDashboardTilesKey);
    if (stored == null || stored.isEmpty) {
      return List<StatisticsDashboardTileType>.from(
        defaultStatisticsDashboardTiles,
      );
    }
    final mapped = stored
        .map(_statisticsDashboardTileFromName)
        .whereType<StatisticsDashboardTileType>()
        .toList();
    if (mapped.isEmpty) {
      return List<StatisticsDashboardTileType>.from(
        defaultStatisticsDashboardTiles,
      );
    }
    return mapped;
  }

  set statisticsDashboardTiles(List<StatisticsDashboardTileType> tiles) {
    prefs.setStringList(
      _statisticsDashboardTilesKey,
      tiles.map((e) => e.name).toList(),
    );
    notifyListeners();
  }

  StatisticsDashboardTileType? _statisticsDashboardTileFromName(String name) {
    try {
      return StatisticsDashboardTileType.values.firstWhere(
        (element) => element.name == name,
      );
    } catch (_) {
      return null;
    }
  }

  bool get clearLogWhenStart {
    return prefs.getBool('clearLogWhenStart') ?? true;
  }

  bool get useOriginalCoverRatio {
    return prefs.getBool('useOriginalCoverRatio') ?? false;
  }

  set useOriginalCoverRatio(bool value) {
    prefs.setBool('useOriginalCoverRatio', value);
    notifyListeners();
  }

  void saveHideStatusBar(bool status) {
    prefs.setBool('hideStatusBar', status);
    notifyListeners();
  }

  bool get hideStatusBar {
    return prefs.getBool('hideStatusBar') ?? true;
  }

  set autoHideBottomBar(bool status) {
    prefs.setBool('autoHideBottomBar', status);
    notifyListeners();
  }

  bool get autoHideBottomBar {
    return prefs.getBool('autoHideBottomBar') ?? false;
  }

  set awakeTime(int minutes) {
    prefs.setInt('awakeTime', minutes);
    notifyListeners();
  }

  int get awakeTime {
    return prefs.getInt('awakeTime') ?? 5;
  }

  set lastShowUpdate(DateTime time) {
    prefs.setString('lastShowUpdate', time.toIso8601String());
    notifyListeners();
  }

  DateTime get lastShowUpdate {
    String? lastShowUpdateStr = prefs.getString('lastShowUpdate');
    if (lastShowUpdateStr == null) return DateTime(1970, 1, 1);
    return DateTime.parse(lastShowUpdateStr);
  }

  set pageTurningType(int type) {
    prefs.setInt('pageTurningType', type);
    notifyListeners();
  }

  int get pageTurningType {
    return prefs.getInt('pageTurningType') ?? 0;
  }

  set annotationType(String style) {
    prefs.setString('annotationType', style);
    notifyListeners();
  }

  String get annotationType {
    return prefs.getString('annotationType') ?? 'highlight';
  }

  set annotationColor(String color) {
    prefs.setString('annotationColor', normalizeAnnotationColor(color));
    notifyListeners();
  }

  String get annotationColor {
    final fallback = annotationColors.first;
    final stored = prefs.getString('annotationColor');
    if (stored == null || stored.trim().isEmpty) {
      return fallback;
    }
    return normalizeAnnotationColor(stored, fallback: fallback);
  }

  List<String> get annotationColors {
    final stored = prefs.getStringList('annotationColors');
    if (stored == null || stored.isEmpty) {
      return List<String>.from(notesColors);
    }
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in stored) {
      final normalized = normalizeAnnotationColor(raw, fallback: '');
      if (normalized.isNotEmpty && seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    return cleaned.isEmpty ? List<String>.from(notesColors) : cleaned;
  }

  set annotationColors(List<String> colors) {
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in colors) {
      final normalized = normalizeAnnotationColor(raw, fallback: '');
      if (normalized.isNotEmpty && seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    final nextColors =
        cleaned.isEmpty ? List<String>.from(notesColors) : cleaned;
    prefs.setStringList('annotationColors', nextColors);
    final current = prefs.getString('annotationColor');
    if (current == null ||
        !nextColors.contains(normalizeAnnotationColor(current, fallback: ''))) {
      prefs.setString('annotationColor', nextColors.first);
    }
    notifyListeners();
  }

  bool addAnnotationColor(String color) {
    final normalized = normalizeAnnotationColor(color, fallback: '');
    if (normalized.isEmpty) return false;
    final current = annotationColors;
    if (current.contains(normalized)) return false;
    annotationColors = [...current, normalized];
    return true;
  }

  bool removeAnnotationColor(String color) {
    final normalized = normalizeAnnotationColor(color, fallback: '');
    if (normalized.isEmpty) return false;
    final current = annotationColors;
    if (current.length <= 1 || !current.contains(normalized)) return false;
    annotationColors = current.where((item) => item != normalized).toList();
    return true;
  }

  void resetAnnotationColors() {
    annotationColors = List<String>.from(notesColors);
  }

  set translateService(TranslateService service) {
    prefs.setString('translateService', service.name);
    notifyListeners();
  }

  TranslateService get translateService {
    final saved = prefs.getString('translateService');
    final service = saved == null
        ? TranslateService.ai
        : getTranslateService(saved);
    return service == TranslateService.ai && !EnvVar.enableAIFeature
        ? TranslateService.bingWeb
        : service;
  }

  bool get translateWithContext =>
      prefs.getBool('translateWithContext') ?? false;

  set translateWithContext(bool enabled) {
    prefs.setBool('translateWithContext', enabled);
    notifyListeners();
  }

  set translateFrom(LangListEnum from) {
    prefs.setString('translateFrom', from.code);
    notifyListeners();
  }

  LangListEnum get translateFrom {
    return getLang(prefs.getString('translateFrom') ?? 'auto');
  }

  set translateTo(LangListEnum to) {
    prefs.setString('translateTo', to.code);
    notifyListeners();
  }

  LangListEnum get translateTo {
    final saved = prefs.getString('translateTo');
    if (saved != null && getLang(saved) != LangListEnum.auto) {
      return getLang(saved);
    }
    return _translationTarget;
  }

  LangListEnum get _translationTarget {
    final code = locale?.toLanguageTag() ?? getCurrentLanguageCode();
    if (code.startsWith('zh')) {
      return RegExp(r'(Hant|TW|HK|MO)').hasMatch(code)
          ? LangListEnum.traditionalChinese
          : LangListEnum.simplifiedChinese;
    }
    return getLang(code.split('-').first);
  }

  set autoTranslateSelection(bool status) {
    prefs.setBool('autoTranslateSelection', status);
    notifyListeners();
  }

  bool get autoTranslateSelection {
    return prefs.getBool('autoTranslateSelection') ?? false;
  }

  set autoMarkSelection(bool status) {
    prefs.setBool('autoMarkSelection', status);
    notifyListeners();
  }

  bool get autoMarkSelection {
    return prefs.getBool('autoMarkSelection') ?? false;
  }

  set fullTextTranslateService(TranslateService service) {
    prefs.setString('fullTextTranslateService', service.name);
    notifyListeners();
  }

  TranslateService get fullTextTranslateService {
    final serviceName =
        prefs.getString('fullTextTranslateService') ?? 'microsoftApi';
    if (serviceName == 'microsoft') {
      prefs.setString('fullTextTranslateService', 'microsoftApi');
      return TranslateService.microsoftApi;
    }
    return getTranslateService(serviceName);
  }

  set fullTextTranslateFrom(LangListEnum from) {
    prefs.setString('fullTextTranslateFrom', from.code);
    notifyListeners();
  }

  LangListEnum get fullTextTranslateFrom {
    return getLang(prefs.getString('fullTextTranslateFrom') ?? 'auto');
  }

  set fullTextTranslateTo(LangListEnum to) {
    prefs.setString('fullTextTranslateTo', to.code);
    notifyListeners();
  }

  LangListEnum get fullTextTranslateTo {
    final saved = prefs.getString('fullTextTranslateTo');
    return saved == null || getLang(saved) == LangListEnum.auto
        ? _translationTarget
        : getLang(saved);
  }

  // set convertChineseMode(ConvertChineseMode mode) {
  //   prefs.setString('convertChineseMode', mode.name);
  //   notifyListeners();
  // }

  // ConvertChineseMode get convertChineseMode {
  //   return getConvertChineseMode(
  //       prefs.getString('convertChineseMode') ?? 'none');
  // }

  set readingRules(ReadingRules rules) {
    prefs.setString('readingRules', rules.toJson().toString());
    notifyListeners();
  }

  ReadingRules get readingRules {
    String? rulesJson = prefs.getString('readingRules');
    if (rulesJson == null) {
      return ReadingRules(convertChineseMode: ConvertChineseMode.none);
    }
    return ReadingRules.fromJson(rulesJson);
  }

  List<ChapterSplitRule> get chapterSplitCustomRules {
    final raw = prefs.getString(_chapterSplitCustomRulesKey);
    if (raw == null || raw.isEmpty) {
      return const [];
    }

    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.map((entry) {
        if (entry is Map<String, dynamic>) {
          return ChapterSplitRule.fromMap(entry);
        }
        if (entry is Map) {
          return ChapterSplitRule.fromMap(Map<String, dynamic>.from(entry));
        }
        throw const FormatException('Invalid chapter split rule entry');
      }).toList();
    } catch (e) {
      AnxLog.warning('Prefs: Failed to decode custom chapter split rules. $e');

      return const [];
    }
  }

  set chapterSplitCustomRules(List<ChapterSplitRule> rules) {
    final encoded = jsonEncode(rules.map((rule) => rule.toMap()).toList());
    prefs.setString(_chapterSplitCustomRulesKey, encoded);
    notifyListeners();
  }

  List<ChapterSplitRule> get allChapterSplitRules {
    return [...builtinChapterSplitRules, ...chapterSplitCustomRules];
  }

  String? get _storedChapterSplitRuleId {
    return prefs.getString(_chapterSplitSelectedRuleKey);
  }

  set _storedChapterSplitRuleId(String? id) {
    if (id == null) {
      prefs.remove(_chapterSplitSelectedRuleKey);
    } else {
      prefs.setString(_chapterSplitSelectedRuleKey, id);
    }
    notifyListeners();
  }

  ChapterSplitRule get activeChapterSplitRule {
    final selectedId = _storedChapterSplitRuleId;

    if (selectedId != null) {
      final builtin = findBuiltinChapterSplitRuleById(selectedId);
      if (builtin != null) {
        try {
          builtin.buildRegExp();
          return builtin;
        } catch (_) {}
      }

      final custom = chapterSplitCustomRules
          .where((rule) => rule.id == selectedId)
          .toList();
      if (custom.isNotEmpty) {
        final rule = custom.first;
        try {
          rule.buildRegExp();
          return rule;
        } catch (_) {}
      }
    }

    return getDefaultChapterSplitRule();
  }

  void selectChapterSplitRule(String id) {
    _storedChapterSplitRuleId = id;
  }

  String? get chapterSplitSelectedRuleId => _storedChapterSplitRuleId;

  void saveCustomChapterSplitRule(ChapterSplitRule rule) {
    if (rule.isBuiltin) {
      return;
    }

    final rules = List<ChapterSplitRule>.from(chapterSplitCustomRules);
    final index = rules.indexWhere((existing) => existing.id == rule.id);

    if (index >= 0) {
      rules[index] = rule;
    } else {
      rules.add(rule);
    }

    chapterSplitCustomRules = rules;
  }

  void deleteCustomChapterSplitRule(String id) {
    final rules = chapterSplitCustomRules
        .where((rule) => rule.id != id)
        .toList(growable: false);

    chapterSplitCustomRules = rules;

    if (_storedChapterSplitRuleId == id) {
      _storedChapterSplitRuleId = kDefaultChapterSplitRuleId;
    }
  }

  set windowInfo(WindowInfo info) {
    prefs.setString('windowInfo', jsonEncode(info.toJson()));
    notifyListeners();
  }

  WindowInfo get windowInfo {
    String? windowInfoJson = prefs.getString('windowInfo');
    if (windowInfoJson == null) {
      return const WindowInfo(x: 0, y: 0, width: 0, height: 0);
    }
    return WindowInfo.fromJson(jsonDecode(windowInfoJson));
  }

  /// Custom storage path for Windows/macOS
  String? get customStoragePath => prefs.getString('customStoragePath');

  set customStoragePath(String? value) {
    if (value == null) {
      prefs.remove('customStoragePath');
    } else {
      prefs.setString('customStoragePath', value);
    }
    notifyListeners();
  }

  bool shouldShowHint(HintKey key) {
    return prefs.getBool('hint_${key.code}') ?? true;
  }

  void setShowHint(HintKey key, bool value) {
    prefs.setBool('hint_${key.code}', value);
    notifyListeners();
  }

  void resetHints() {
    for (final hint in HintKey.values) {
      prefs.remove('hint_${hint.code}');
    }
    notifyListeners();
  }

  set volumeKeyTurnPage(bool status) {
    prefs.setBool('volumeKeyTurnPage', status);
    notifyListeners();
  }

  bool get volumeKeyTurnPage {
    return prefs.getBool('volumeKeyTurnPage') ?? false;
  }

  set keyboardShortcutTurnPage(bool status) {
    prefs.setBool('keyboardShortcutTurnPage', status);
    notifyListeners();
  }

  bool get keyboardShortcutTurnPage {
    return prefs.getBool('keyboardShortcutTurnPage') ?? false;
  }

  set swapPageTurnArea(bool status) {
    prefs.setBool('swapPageTurnArea', status);
  }

  bool get swapPageTurnArea {
    return prefs.getBool('swapPageTurnArea') ?? false;
  }

  set showMenuOnHover(bool status) {
    prefs.setBool('showMenuOnHover', status);
    notifyListeners();
  }

  bool get showMenuOnHover {
    return prefs.getBool('showMenuOnHover') ?? true;
  }

  set showActionLabels(bool status) {
    prefs.setBool('showActionLabels', status);
    notifyListeners();
  }

  bool get showActionLabels {
    return prefs.getBool('showActionLabels') ?? true;
  }

  set pageTurnMode(String mode) {
    prefs.setString('pageTurnMode', mode);
    notifyListeners();
  }

  String get pageTurnMode {
    return prefs.getString('pageTurnMode') ?? 'simple';
  }

  set customPageTurnConfig(List<int> config) {
    prefs.setString('customPageTurnConfig', config.join(','));
    notifyListeners();
  }

  List<int> get customPageTurnConfig {
    String? configStr = prefs.getString('customPageTurnConfig');
    if (configStr == null) {
      // Default: left column = prev (1), middle column = menu (3), right column = next (2)
      // Index mapping: 0=none, 1=next, 2=prev, 3=menu
      // Grid layout: 0,1,2,3,4,5,6,7,8 (row by row)
      return [2, 3, 1, 2, 3, 1, 2, 3, 1]; // prev, menu, next for all rows
    }
    return configStr.split(',').map((e) => int.parse(e)).toList();
  }

  set bookCoverWidth(double width) {
    prefs.setDouble('bookCoverWidth', width);
    notifyListeners();
  }

  double get bookCoverWidth {
    return prefs.getDouble('bookCoverWidth') ?? 120;
  }

  set showBookTitleOnDefaultCover(bool status) {
    prefs.setBool('showBookTitleOnDefaultCover', status);
    notifyListeners();
  }

  bool get showBookTitleOnDefaultCover {
    return prefs.getBool('showBookTitleOnDefaultCover') ?? true;
  }

  set showAuthorOnDefaultCover(bool status) {
    prefs.setBool('showAuthorOnDefaultCover', status);
    notifyListeners();
  }

  bool get showAuthorOnDefaultCover {
    return prefs.getBool('showAuthorOnDefaultCover') ?? true;
  }

  set bottomNavigatorShowNote(bool status) {
    prefs.setBool('bottomNavigatorShowNote', status);
    notifyListeners();
  }

  bool get bottomNavigatorShowNote {
    return prefs.getBool('bottomNavigatorShowNote') ?? true;
  }

  set bottomNavigatorShowStatistics(bool status) {
    prefs.setBool('bottomNavigatorShowStatistics', status);
    notifyListeners();
  }

  bool get bottomNavigatorShowStatistics {
    return prefs.getBool('bottomNavigatorShowStatistics') ?? true;
  }

  bool get bottomNavigatorShowAI {
    return prefs.getBool('bottomNavigatorShowAI') ?? true;
  }

  set bottomNavigatorShowAI(bool status) {
    prefs.setBool('bottomNavigatorShowAI', status);
    notifyListeners();
  }

  bool get showTextUnderIconButton {
    return prefs.getBool('showTextUnderIconButton') ?? true;
  }

  set showTextUnderIconButton(bool show) {
    prefs.setBool('showTextUnderIconButton', show);
    notifyListeners();
  }

  int get lastServerPort {
    return prefs.getInt('lastServerPort') ?? 0;
  }

  set lastServerPort(int port) {
    prefs.setInt('lastServerPort', port);
    notifyListeners();
  }

  SortFieldEnum get sortField {
    return SortFieldEnum.values.firstWhere(
      (element) => element.name == prefs.getString('sortField'),
      orElse: () => SortFieldEnum.lastReadTime,
    );
  }

  set sortField(SortFieldEnum field) {
    prefs.setString('sortField', field.name);
    notifyListeners();
  }

  SortOrderEnum get sortOrder {
    return SortOrderEnum.values.firstWhere(
      (element) => element.name == prefs.getString('sortOrder'),
      orElse: () => SortOrderEnum.descending,
    );
  }

  set sortOrder(SortOrderEnum order) {
    prefs.setString('sortOrder', order.name);
    notifyListeners();
  }

  bool get notesExportMergeChapters {
    return prefs.getBool('notesExportMergeChapters') ?? true;
  }

  set notesExportMergeChapters(bool value) {
    prefs.setBool('notesExportMergeChapters', value);
    notifyListeners();
  }

  NotesSortField get notesViewSortFieldPref {
    final stored = prefs.getString('notesViewSortField');
    return NotesSortField.values.firstWhere(
      (field) => field.name == stored,
      orElse: () => NotesSortField.cfi,
    );
  }

  set notesViewSortFieldPref(NotesSortField field) {
    prefs.setString('notesViewSortField', field.name);
    notifyListeners();
  }

  SortDirection get notesViewSortDirectionPref {
    final stored = prefs.getString('notesViewSortDirection');
    return SortDirection.values.firstWhere(
      (dir) => dir.name == stored,
      orElse: () => SortDirection.asc,
    );
  }

  set notesViewSortDirectionPref(SortDirection direction) {
    prefs.setString('notesViewSortDirection', direction.name);
    notifyListeners();
  }

  NotesSortField get notesExportSortFieldPref {
    final stored = prefs.getString('notesExportSortField');
    return NotesSortField.values.firstWhere(
      (field) => field.name == stored,
      orElse: () => NotesSortField.cfi,
    );
  }

  set notesExportSortFieldPref(NotesSortField field) {
    prefs.setString('notesExportSortField', field.name);
    notifyListeners();
  }

  SortDirection get notesExportSortDirectionPref {
    final stored = prefs.getString('notesExportSortDirection');
    return SortDirection.values.firstWhere(
      (dir) => dir.name == stored,
      orElse: () => SortDirection.asc,
    );
  }

  set notesExportSortDirectionPref(SortDirection direction) {
    prefs.setString('notesExportSortDirection', direction.name);
    notifyListeners();
  }

  ExcerptShareTemplateEnum get excerptShareTemplate {
    return ExcerptShareTemplateEnum.values.firstWhere(
      (element) => element.name == prefs.getString('excerptShareTemplate'),
      orElse: () => ExcerptShareTemplateEnum.defaultTemplate,
    );
  }

  set excerptShareTemplate(ExcerptShareTemplateEnum template) {
    prefs.setString('excerptShareTemplate', template.name);
    notifyListeners();
  }

  int get excerptShareColorIndex {
    return prefs.getInt('excerptShareColorIndex') ?? 0;
  }

  set excerptShareColorIndex(int index) {
    prefs.setInt('excerptShareColorIndex', index);
    notifyListeners();
  }

  int get excerptShareBgimgIndex {
    return prefs.getInt('excerptShareBgimgIndex') ?? 1;
  }

  set excerptShareBgimgIndex(int index) {
    prefs.setInt('excerptShareBgimgIndex', index);
    notifyListeners();
  }

  void saveTranslateServiceConfig(
    TranslateService service,
    Map<String, dynamic> config,
  ) {
    prefs.setString(
      'translateServiceConfig_${service.name}',
      jsonEncode(config),
    );
    notifyListeners();
  }

  Map<String, dynamic>? getTranslateServiceConfig(TranslateService service) {
    String? configJson = prefs.getString(
      'translateServiceConfig_${service.name}',
    );
    if (configJson == null) {
      return null;
    }
    return jsonDecode(configJson) as Map<String, dynamic>;
  }

  set iapPurchaseStatus(bool isPurchased) {
    prefs.setBool('iapPurchaseStatus', isPurchased);
    // notifyListeners();
  }

  bool get iapPurchaseStatus {
    return prefs.getBool('iapPurchaseStatus') ?? false;
  }

  set iapLastCheckTime(DateTime checkTime) {
    prefs.setString('iapLastCheckTime', checkTime.toIso8601String());
    // notifyListeners();
  }

  DateTime get iapLastCheckTime {
    String? lastCheckTimeStr = prefs.getString('iapLastCheckTime');
    if (lastCheckTimeStr == null) {
      return DateTime(1970, 1, 1);
    }
    return DateTime.parse(lastCheckTimeStr);
  }

  WritingModeEnum get writingMode {
    return WritingModeEnum.fromCode(prefs.getString('writingMode') ?? 'auto');
  }

  set writingMode(WritingModeEnum mode) {
    prefs.setString('writingMode', mode.code);
    notifyListeners();
  }

  TranslationModeEnum get translationMode {
    return TranslationModeEnum.fromCode(
      prefs.getString('translationMode') ?? 'off',
    );
  }

  set translationMode(TranslationModeEnum mode) {
    prefs.setString('translationMode', mode.code);
    notifyListeners();
  }

  BgimgModel get bgimg {
    String? bgimgJson = prefs.getString('bgimg');
    if (bgimgJson == null) {
      return BgimgModel(
        type: BgimgType.none,
        path: 'none',
        alignment: BgimgAlignment.center,
      );
    }
    return BgimgModel.fromJson(jsonDecode(bgimgJson));
  }

  set bgimg(BgimgModel bgimg) {
    prefs.setString('bgimg', jsonEncode(bgimg.toJson()));
    notifyListeners();
  }

  bool get enableJsForEpub {
    return prefs.getBool('enableJsForEpub') ?? false;
  }

  set enableJsForEpub(bool enable) {
    prefs.setBool('enableJsForEpub', enable);
    notifyListeners();
  }

  /// When true, HttpClient/Dio accept certificates that fail default verification
  /// (needed on Android so user-installed / custom CAs work with Dart TLS).
  /// Default remains secure (false).
  bool get trustUserCertificates {
    return prefs.getBool('trustUserCertificates') ?? false;
  }

  set trustUserCertificates(bool enabled) {
    prefs.setBool('trustUserCertificates', enabled);
    notifyListeners();
  }

  bool get httpProxyEnabled {
    return prefs.getBool('httpProxyEnabled') ?? false;
  }

  set httpProxyEnabled(bool enabled) {
    prefs.setBool('httpProxyEnabled', enabled);
    notifyListeners();
  }

  String get httpProxyHost {
    return prefs.getString('httpProxyHost') ?? '';
  }

  set httpProxyHost(String host) {
    prefs.setString('httpProxyHost', host);
    notifyListeners();
  }

  int get httpProxyPort {
    return prefs.getInt('httpProxyPort') ?? 7890;
  }

  set httpProxyPort(int port) {
    prefs.setInt('httpProxyPort', port);
    notifyListeners();
  }

  String get httpProxyTestUrl {
    return prefs.getString('httpProxyTestUrl') ?? 'https://google.com';
  }

  set httpProxyTestUrl(String url) {
    prefs.setString('httpProxyTestUrl', url);
    notifyListeners();
  }

  String? get lastAppVersion {
    return prefs.getString('lastAppVersion');
  }

  set lastAppVersion(String? version) {
    if (version != null) {
      prefs.setString('lastAppVersion', version);
    } else {
      prefs.remove('lastAppVersion');
    }
    notifyListeners();
  }

  set customCSSEnabled(bool enabled) {
    prefs.setBool('customCSSEnabled', enabled);
    notifyListeners();
  }

  bool get customCSSEnabled {
    return prefs.getBool('customCSSEnabled') ?? false;
  }

  set customCSS(String css) {
    prefs.setString('customCSS', css);
    notifyListeners();
  }

  String get customCSS {
    return prefs.getString('customCSS') ?? '';
  }

  Map<String, TranslationModeEnum> get bookTranslationModes {
    String? modesJson = prefs.getString('bookTranslationModes');
    if (modesJson == null) return {};

    Map<String, dynamic> decoded = jsonDecode(modesJson);
    return decoded.map(
      (key, value) =>
          MapEntry(key, TranslationModeEnum.fromCode(value as String)),
    );
  }

  set bookTranslationModes(Map<String, TranslationModeEnum> modes) {
    Map<String, String> encoded = modes.map(
      (key, value) => MapEntry(key, value.code),
    );
    prefs.setString('bookTranslationModes', jsonEncode(encoded));
    notifyListeners();
  }

  TranslationModeEnum getBookTranslationMode(int bookId) {
    return bookTranslationModes[bookId.toString()] ?? TranslationModeEnum.off;
  }

  void setBookTranslationMode(int bookId, TranslationModeEnum mode) {
    Map<String, TranslationModeEnum> modes = bookTranslationModes;
    String bookIdStr = bookId.toString();

    if (mode == TranslationModeEnum.off) {
      modes.remove(bookIdStr); // 默认状态不保存，节省空间
    } else {
      modes[bookIdStr] = mode;
    }
    bookTranslationModes = modes;
  }

  bool get allowMixWithOtherAudio {
    return prefs.getBool('allowMixWithOtherAudio') ?? false;
  }

  set allowMixWithOtherAudio(bool allow) {
    prefs.setBool('allowMixWithOtherAudio', allow);
    notifyListeners();
  }

  TextAlignmentEnum get textAlignment {
    return TextAlignmentEnum.fromCode(
      prefs.getString('textAlignment') ?? 'auto',
    );
  }

  set textAlignment(TextAlignmentEnum alignment) {
    prefs.setString('textAlignment', alignment.code);
    notifyListeners();
  }

  BgimgFitEnum get bgimgFit {
    return BgimgFitEnum.fromCode(prefs.getString('bgimgFit') ?? 'cover');
  }

  set bgimgFit(BgimgFitEnum fit) {
    prefs.setString('bgimgFit', fit.code);
    notifyListeners();
  }

  // Search engine settings
  static const String _searchEnginesKey = 'searchEngines';
  static const String _selectedSearchEngineIdKey = 'selectedSearchEngineId';

  SearchDisplayMode get searchDisplayMode {
    return SearchDisplayMode.fromCode(
      prefs.getString('searchDisplayMode') ?? 'popup',
    );
  }

  set searchDisplayMode(SearchDisplayMode mode) {
    prefs.setString('searchDisplayMode', mode.code);
    notifyListeners();
  }

  String get selectedSearchEngineId {
    return prefs.getString(_selectedSearchEngineIdKey) ?? 'bing';
  }

  set selectedSearchEngineId(String id) {
    prefs.setString(_selectedSearchEngineIdKey, id);
    notifyListeners();
  }

  SearchEngine get selectedSearchEngine {
    final id = selectedSearchEngineId;
    return allSearchEngines.firstWhere(
      (e) => e.id == id,
      orElse: () => SearchEngine.builtinEngines.first,
    );
  }

  List<SearchEngine> get customSearchEngines {
    final raw = prefs.getString(_searchEnginesKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return SearchEngine.decodeList(raw);
    } catch (_) {
      return const [];
    }
  }

  set customSearchEngines(List<SearchEngine> engines) {
    prefs.setString(_searchEnginesKey, SearchEngine.encodeList(engines));
    notifyListeners();
  }

  List<SearchEngine> get allSearchEngines {
    return [...SearchEngine.builtinEngines, ...customSearchEngines];
  }

  void addCustomSearchEngine(SearchEngine engine) {
    final engines = List<SearchEngine>.from(customSearchEngines);
    engines.add(engine);
    customSearchEngines = engines;
  }

  void deleteCustomSearchEngine(String id) {
    final engines = customSearchEngines
        .where((e) => e.id != id)
        .toList(growable: false);
    customSearchEngines = engines;
    if (selectedSearchEngineId == id) {
      selectedSearchEngineId = SearchEngine.builtinEngines.first.id;
    }
  }
}

ReadingInfoEnum _decodeReadingInfoEnum(
  Object? value,
  ReadingInfoEnum fallback,
) {
  if (value is! String) return fallback;
  for (final item in ReadingInfoEnum.values) {
    if (item.name == value) {
      return item;
    }
  }
  return fallback;
}
