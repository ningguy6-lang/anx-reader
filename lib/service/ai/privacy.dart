import 'dart:convert';

import 'package:anx_reader/models/book.dart';
import 'package:crypto/crypto.dart';

/// Privacy follows the originating book even if the active reader changes.
/// Renaming a book keeps its rules. A reused database ID alone cannot
/// inherit a previous entry's whitelist. Never persist titles or paths.
String privacyBookKey(int id, DateTime created) =>
    sha256.convert(utf8.encode('$id/${created.toIso8601String()}')).toString();

extension BookPrivacy on Book {
  String get privacyKey => privacyBookKey(id, createTime);
}

enum AiData {
  bookText,
  notes,
  readingInfo,
  promptTemplate;

  // Prompt requirements are entered directly, independently of the library.
  static const library = [bookText, notes, readingInfo];
}

/// Optional uses can only narrow a category that the user already enabled.
enum AiExtra {
  context(AiData.bookText),
  chapters(AiData.bookText),
  narration(AiData.bookText),
  pdf(AiData.bookText),
  quotes(AiData.notes),
  counts(AiData.notes),
  activity(AiData.readingInfo),
  promptRequirements(AiData.promptTemplate);

  const AiExtra(this.data);
  final AiData data;
}

class AiPrivacyDenied implements Exception {
  const AiPrivacyDenied(this.data);
  final AiData data;

  @override
  String toString() => 'AI privacy settings prevent sharing ${data.name}';
}

enum AiBookChoice { standard, whitelist, blacklist }

/// Shortcuts for explicit choices. Never persist a preset as a blanket grant.
enum AiPrivacyPreset { off, selection, all }

enum AiListBlock { empty, wholeLibrary, noSharedBook }

/// A missing category switch, specific use or book-list condition.
/// No book identifiers are needed to explain a lock.
typedef AiToolBlock = ({AiData data, AiExtra? extra, AiListBlock? list});

class AiBookRule {
  const AiBookRule.basic()
    : onlyListed = false,
      whitelist = const {},
      blacklist = const {},
      uses = const {};

  AiBookRule({
    this.onlyListed = false,
    Set<String> whitelist = const {},
    Set<String> blacklist = const {},
    Set<AiExtra> uses = const {},
  }) : whitelist = Set.unmodifiable(whitelist.difference(blacklist)),
       blacklist = Set.unmodifiable(blacklist),
       uses = Set.unmodifiable(uses);

  final bool onlyListed;
  final Set<String> whitelist, blacklist;
  final Set<AiExtra> uses;

  static final _keyPattern = RegExp(r'^[0-9a-f]{64}$');

  bool get filtered => onlyListed || blacklist.isNotEmpty;
  bool get empty => onlyListed && whitelist.isEmpty;
  bool accepts(String? key) =>
      !filtered ||
      (key != null &&
          _keyPattern.hasMatch(key) &&
          !blacklist.contains(key) &&
          (!onlyListed || whitelist.contains(key)));

  AiBookChoice choice(String key) => blacklist.contains(key)
      ? AiBookChoice.blacklist
      : whitelist.contains(key)
      ? AiBookChoice.whitelist
      : AiBookChoice.standard;

  AiBookRule change({bool? onlyListed, Set<AiExtra>? uses}) => AiBookRule(
    onlyListed: onlyListed ?? this.onlyListed,
    uses: uses ?? this.uses,
    whitelist: whitelist,
    blacklist: blacklist,
  );

  AiBookRule assign(String key, AiBookChoice value) {
    final white = {...whitelist}..remove(key);
    final black = {...blacklist}..remove(key);
    if (value == AiBookChoice.whitelist) white.add(key);
    if (value == AiBookChoice.blacklist) black.add(key);
    return AiBookRule(
      onlyListed: onlyListed,
      whitelist: white,
      blacklist: black,
      uses: uses,
    );
  }

  /// Toggle inclusion in the current scope without changing the category
  /// or the default for other books. Explicit exceptions remain disjoint.
  AiBookRule withBookAllowed(String key, bool allowed) {
    if (!_keyPattern.hasMatch(key)) throw const FormatException();
    if (accepts(key) == allowed) return this;
    if (onlyListed) {
      return assign(
        key,
        allowed ? AiBookChoice.whitelist : AiBookChoice.standard,
      );
    }
    return assign(
      key,
      allowed ? AiBookChoice.standard : AiBookChoice.blacklist,
    );
  }

  Map<String, Object> toJson() => {
    'only': onlyListed,
    'allow': whitelist.toList()..sort(),
    'deny': blacklist.toList()..sort(),
    'uses': uses.map((e) => e.name).toList()..sort(),
  };

  factory AiBookRule.decode(AiData data, Map<String, dynamic> row) {
    if (row.length != 4) throw const FormatException();
    Set<String> keys(String field) {
      final ids = (row[field] as List).cast<String>().toSet();
      if (!ids.every(_keyPattern.hasMatch)) {
        throw const FormatException();
      }
      return ids;
    }

    final extras = (row['uses'] as List)
        .cast<String>()
        // The old checkbox covered fixed task descriptions only. It cannot
        // authorize sending free text entered in the requirements field.
        .where(
          (name) => data != AiData.promptTemplate || name != 'generatePrompt',
        )
        .map(AiExtra.values.byName)
        .toSet();
    if (extras.any((e) => e.data != data)) throw const FormatException();
    return AiBookRule(
      onlyListed: row['only'] as bool,
      whitelist: keys('allow'),
      blacklist: keys('deny'),
      uses: extras,
    );
  }
}

/// Each grant has its own lifetime. Turning it back on must not revive
/// a queued request or a tool result collected before a rule changed.
class AiPrivacy {
  const AiPrivacy.none() : _grants = const {}, _rules = const {};
  AiPrivacy._(this._grants, this._rules);
  final Map<AiData, Object> _grants;
  final Map<AiData, AiBookRule> _rules;

  factory AiPrivacy.fromPreference(Object? raw) {
    if (raw is! List) return const AiPrivacy.none();
    try {
      // The original format was a list of enabled category names.
      if (raw.length == 1 &&
          raw.first is String &&
          (raw.first as String).startsWith('{')) {
        final json = jsonDecode(raw.first) as Map<String, dynamic>;
        if (json['version'] != 2 || json.length != 3) {
          throw const FormatException();
        }
        final rules = json['rules'] as Map<String, dynamic>;
        // Earlier v2 records have the three book categories only. Keep their
        // rules intact, without inferring permission for template generation.
        final categories = rules.containsKey(AiData.promptTemplate.name)
            ? AiData.values
            : AiData.library;
        if (rules.length != categories.length) throw const FormatException();
        final privacy =
            AiPrivacy._({}, {
              for (final data in categories)
                data: AiBookRule.decode(
                  data,
                  rules[data.name] as Map<String, dynamic>,
                ),
            }).withAccess(
              (json['enabled'] as List).cast<String>().map(
                AiData.values.byName,
              ),
            );
        return privacy.allows(AiData.promptTemplate) &&
                !privacy.canGeneratePrompt
            ? privacy.withPromptGeneration(false)
            : privacy;
      }
      return const AiPrivacy.none().withAccess(
        raw.cast<String>().map(AiData.values.byName),
      );
    } catch (_) {
      return const AiPrivacy.none();
    }
  }

  List<String> toPreference() => [
    jsonEncode({
      'version': 2,
      'enabled': allowed.map((e) => e.name).toList(),
      'rules': {
        for (final data in AiData.values) data.name: rule(data).toJson(),
      },
    }),
  ];

  Set<AiData> get allowed => _grants.keys.toSet();
  AiBookRule rule(AiData data) => _rules[data] ?? const AiBookRule.basic();
  bool allows(AiData data) => _grants.containsKey(data);
  bool available(AiData data, [AiExtra? extra]) =>
      allows(data) &&
      !rule(data).empty &&
      (extra == null ||
          (extra.data == data && rule(data).uses.contains(extra)));
  bool permits(AiData data, String? key, [AiExtra? extra]) =>
      available(data, extra) && rule(data).accepts(key);

  bool get canGeneratePrompt =>
      permits(AiData.promptTemplate, null, AiExtra.promptRequirements);

  AiPrivacy withPromptGeneration(bool enable) {
    const data = AiData.promptTemplate;
    final next = allowed;
    enable ? next.add(data) : next.remove(data);
    return withRule(
      data,
      AiBookRule(uses: enable ? {AiExtra.promptRequirements} : {}),
    ).withAccess(next);
  }

  bool get allSwitchesOn =>
      canGeneratePrompt &&
      AiData.library.every(allows) &&
      AiExtra.values.every((use) => rule(use.data).uses.contains(use));

  /// A manual combination does not have to match any shortcut. Dormant
  /// optional uses are choices too, so "off" can still clear them.
  AiPrivacyPreset? get preset {
    if (allSwitchesOn) return AiPrivacyPreset.all;
    if (_rules.values.any((rule) => rule.uses.isNotEmpty)) return null;
    if (_grants.isEmpty) return AiPrivacyPreset.off;
    if (_grants.length == 1 && allows(AiData.bookText)) {
      return AiPrivacyPreset.selection;
    }
    return null;
  }

  /// A single transition retains each category's book filters. Starting
  /// from revoked access also invalidates jobs queued before the switch.
  AiPrivacy withPreset(AiPrivacyPreset value) => switch (value) {
    AiPrivacyPreset.off => withAllSwitches(false),
    AiPrivacyPreset.selection => withAllSwitches(
      false,
    ).withAccess(const [AiData.bookText]),
    AiPrivacyPreset.all => withAllSwitches(true),
  };

  /// Store the individual choices, never a wildcard for future permissions.
  /// Changing all switches must not remove any restrictions on books.
  AiPrivacy withAllSwitches(bool on) {
    var next = this;
    for (final data in AiData.values) {
      final current = rule(data);
      final uses = {if (on) ...AiExtra.values.where((e) => e.data == data)};
      if (current.uses.length != uses.length ||
          !current.uses.containsAll(uses)) {
        next = next.withRule(data, current.change(uses: uses));
      }
    }
    return next.withAccess(on ? AiData.values : const []);
  }

  AiPrivacy withAccess(Iterable<AiData> data) => AiPrivacy._({
    for (final item in data) item: _grants[item] ?? Object(),
  }, _rules);

  AiPrivacy withRule(AiData data, AiBookRule value) => AiPrivacy._(
    {..._grants, if (allows(data)) data: Object()},
    {..._rules, data: value},
  );

  void require(AiData data, {String? bookKey, AiExtra? extra}) {
    if (!permits(data, bookKey, extra)) throw AiPrivacyDenied(data);
  }

  bool stillAllows(AiData data, AiPrivacy original) =>
      allows(data) && identical(_grants[data], original._grants[data]);

  // A null use requires only the category. Keep the UI and dispatch checks
  // on the same declaration, including tools that need two categories.
  static const _info = {AiData.readingInfo: null};
  static const _activity = {AiData.readingInfo: AiExtra.activity};
  static const _currentChapter = {
    AiData.bookText: AiExtra.chapters,
    ..._activity,
  };
  static const toolRequirements = <String, Map<AiData, AiExtra?>>{
    'calculator': {},
    'current_time': {},
    'mindmap_draw': {},
    'notes_search': {AiData.notes: null},
    'bookshelf_lookup': _info,
    'bookshelf_organize': _info,
    'reading_history': _activity,
    'current_reading_metadata': _activity,
    'tags_list': _info,
    'books_tags_list': _info,
    'apply_book_tags': _info,
    'book_content_search': {AiData.bookText: AiExtra.chapters, ..._info},
    'current_book_toc': _currentChapter,
    'current_chapter_content': _currentChapter,
    'chapter_content_by_href': _currentChapter,
  };

  // Global tags and group changes can expose other books even if the
  // requested book is allowed. Never offer them for a partial library.
  static const _global = {'bookshelf_organize', 'apply_book_tags', 'tags_list'};
  Iterable<AiToolBlock> toolBlocks(String id) sync* {
    final required = toolRequirements[id];
    if (required == null) throw StateError('Unclassified AI tool');
    for (final data in required.keys) {
      final current = rule(data);
      final use = required[data];
      if (!allows(data)) {
        yield (data: data, extra: null, list: null);
      }
      if (use != null && (use.data != data || !current.uses.contains(use))) {
        yield (data: data, extra: use, list: null);
      }
      if (_global.contains(id) && current.filtered) {
        yield (data: data, extra: null, list: AiListBlock.wholeLibrary);
      } else if (current.empty) {
        yield (data: data, extra: null, list: AiListBlock.empty);
      }
    }
    // A chapter/search needs both grants for the same book. An explicit
    // allowlist can prove that the intersection is empty without a DB read.
    if (required.length > 1 && !required.keys.any((d) => rule(d).empty)) {
      final limited = required.keys
          .where((d) => rule(d).onlyListed)
          .firstOrNull;
      if (limited != null &&
          !rule(limited).whitelist
              .any((key) => required.keys.every((d) => rule(d).accepts(key)))) {
        yield (data: limited, extra: null, list: AiListBlock.noSharedBook);
      }
    }
  }

  AiData? blockedTool(String id) => toolBlocks(id).firstOrNull?.data;

  bool allowsTool(String id) =>
      toolRequirements.containsKey(id) && blockedTool(id) == null;

  // Optional fields contribute to the same revocation check as required ones.
  Iterable<AiData> toolScope(String id) sync* {
    final required = toolRequirements[id];
    if (required == null) throw StateError('Unclassified AI tool');
    yield* required.keys;
    if (id == 'notes_search') {
      if (available(AiData.notes, AiExtra.quotes) &&
          available(AiData.bookText)) {
        yield AiData.bookText;
      }
      if (available(AiData.readingInfo)) yield AiData.readingInfo;
    }
    if ((id == 'bookshelf_lookup' || id == 'current_reading_metadata') &&
        available(AiData.bookText, AiExtra.chapters)) {
      yield AiData.bookText;
    }
  }
}
